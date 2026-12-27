"""Aceleración CRC genérica por CLMUL (PCLMULQDQ x86 / PMULL ARM).

Implementa folding polinómico de 16 bytes por iteración para cualquier ancho
de 1 a 64 bits y cualquier polinomio impar del catálogo (todos los CRC
estándar). El estado es un polinomio de 128 bits sin reducir; cada bloque se
pliega con dos multiplicaciones carry-less de 64x64 por las constantes
`x^128 mod P` y `x^192 mod P`, que el llamador obtiene en tiempo de compilación
o por `_fold_constants`.

Modelo: se trabaja en el dominio desplazado `W = reg * x^-w mod P`, donde la
recurrencia por bit es `W' = W*x + bit (mod P)` (sin el factor `x^w`). Al
final se multiplica por `x^w` (equivalente a `w` pasos de `mul_x`) y se aplica
`refout`/`xorout`. La reflexión de entrada (`refin`) se hace por byte con SWAR
de 64 bits sobre cada mitad del bloque.

Requisitos: `poly & 1 == 1` (todos los CRC del catálogo) para que `x` sea
invertible y `div_x` sea exacto. Sin asignación dinámica y sin ramas
dependientes del contenido de los datos; las únicas ramas dependen de
parámetros (`refin`, `refout`) y de la longitud.
"""

from std.bit import byte_swap
from std.memory import ImmPointer
from std.sys.info import CompilationTarget
from std.sys.intrinsics import llvm_intrinsic

from tux_framework.crc.catalog import CrcAlgorithm, crc_clmul_constants, crc_k64, crc_params, crc_winit
from tux_framework.crc.engine import crc_compute_auto, reflect_bits, reflect_byte
from tux_framework.crc.engine import is_crc32c_reflected, is_crc32_ieee_reflected
from tux_framework.crc.params import CrcParams, width_mask
from tux_framework.crc.software import load64_le

comptime IS_X86 = CompilationTarget.is_x86()
comptime IS_ARM = CompilationTarget.is_arm()
comptime X86_PCLMUL_COMPILED = (
    IS_X86 and CompilationTarget.has_sse4() and CompilationTarget.has_avx()
)
comptime ARM_PMULL_COMPILED = IS_ARM
comptime CLMUL_COMPILED = X86_PCLMUL_COMPILED or ARM_PMULL_COMPILED

# El folding CLMUL tiene un coste fijo (reducción del estado de 128 bits y
# cola); para tramas menores de un bloque se delega en software. Cuando el
# software dispone de slicing-by-8 (CRC-32/32C) el cruce es mayor.
comptime CLMUL_MIN_BYTES: Int = 16
comptime CLMUL_MIN_BYTES_WIDE: Int = 32
comptime CLMUL_MIN_BYTES_SLICING8: Int = 1024


@inline(.always)
def clmul_available_compiled() -> Bool:
    """Indica si el binario contiene la ruta CLMUL para este objetivo."""
    return CLMUL_COMPILED


@inline(.always)
def clmul_supported_params(params: CrcParams) -> Bool:
    """CLMUL soporta cualquier ancho 1..64 con polinomio impar."""
    return (
        params.width >= 1
        and params.width <= 64
        and (params.poly & UInt64(1)) != UInt64(0)
    )


@inline(.always)
def _mul_x(v: UInt64, poly: UInt64, mask: UInt64, width: Int) -> UInt64:
    """Multiplica por x módulo P sin ramas dependientes de datos."""
    var top = (v >> UInt64(width - 1)) & UInt64(1)
    return ((v << UInt64(1)) & mask) ^ (poly & (UInt64(0) - top))


@inline(.always)
def _reflect_bytes64(x: UInt64) -> UInt64:
    """Invierte los 8 bits de cada byte de un UInt64 (SWAR)."""
    var v = x
    v = (
        ((v & UInt64(0x5555555555555555)) << UInt64(1))
        | ((v >> UInt64(1)) & UInt64(0x5555555555555555))
    )
    v = (
        ((v & UInt64(0x3333333333333333)) << UInt64(2))
        | ((v >> UInt64(2)) & UInt64(0x3333333333333333))
    )
    v = (
        ((v & UInt64(0x0F0F0F0F0F0F0F0F)) << UInt64(4))
        | ((v >> UInt64(4)) & UInt64(0x0F0F0F0F0F0F0F0F))
    )
    return v


@inline(.always)
def _pmull64(a: UInt64, b: UInt64) -> SIMD[DType.uint64, 2]:
    """Multiplicación carry-less 64x64 -> 128 bits con PMULL (ARM64)."""
    comptime if ARM_PMULL_COMPILED:
        var raw = llvm_intrinsic[
            "llvm.aarch64.neon.pmull64", SIMD[DType.uint8, 16], UInt64, UInt64
        ](a, b)
        return SIMD[DType.uint64, 2].from_bytes(raw.as_bytes())
    else:
        return SIMD[DType.uint64, 2](UInt64(0), UInt64(0))


@inline(.always)
def _clmul_pair(
    state: SIMD[DType.uint64, 2],
    constants: SIMD[DType.uint64, 2],
) -> SIMD[DType.uint64, 2]:
    """Calcula (state.lo * C0) ^ (state.hi * C1) en 128 bits."""
    comptime if X86_PCLMUL_COMPILED:
        var p0 = llvm_intrinsic[
            "llvm.x86.pclmulqdq",
            SIMD[DType.uint64, 2],
            SIMD[DType.uint64, 2],
            SIMD[DType.uint64, 2],
            UInt8,
        ](state, constants, UInt8(0))
        var p1 = llvm_intrinsic[
            "llvm.x86.pclmulqdq",
            SIMD[DType.uint64, 2],
            SIMD[DType.uint64, 2],
            SIMD[DType.uint64, 2],
            UInt8,
        ](state, constants, UInt8(0x11))
        return p0 ^ p1
    elif ARM_PMULL_COMPILED:
        return _pmull64(state[0], constants[0]) ^ _pmull64(
            state[1], constants[1]
        )
    else:
        return SIMD[DType.uint64, 2](UInt64(0), UInt64(0))


@inline(.always)
def _clmul64(a: UInt64, b: UInt64) -> SIMD[DType.uint64, 2]:
    """Producto carry-less 64x64 -> 128 bits con un solo intrínseco."""
    comptime if X86_PCLMUL_COMPILED:
        var va = SIMD[DType.uint64, 2](a, UInt64(0))
        var vb = SIMD[DType.uint64, 2](b, UInt64(0))
        return llvm_intrinsic[
            "llvm.x86.pclmulqdq",
            SIMD[DType.uint64, 2],
            SIMD[DType.uint64, 2],
            SIMD[DType.uint64, 2],
            UInt8,
        ](va, vb, UInt8(0))
    elif ARM_PMULL_COMPILED:
        return _pmull64(a, b)
    else:
        return SIMD[DType.uint64, 2](UInt64(0), UInt64(0))


@inline(.always)
def _fold_hi64(
    v: SIMD[DType.uint64, 2], k64: UInt64
) -> SIMD[DType.uint64, 2]:
    """Pliega la mitad alta de 64 bits con K64 = x^64 mod P."""
    var p = _clmul64(v[1], k64)
    return SIMD[DType.uint64, 2](p[0] ^ v[0], p[1])


def _fold_constants(poly: UInt64, width: Int) -> SIMD[DType.uint64, 2]:
    """Precomputa las constantes de folding [x^128 mod P, x^192 mod P]."""
    var mask = width_mask(width)
    var c0 = UInt64(1)
    for _ in range(128):
        c0 = _mul_x(c0, poly, mask, width)
    var c1 = c0
    for _ in range(64):
        c1 = _mul_x(c1, poly, mask, width)
    return SIMD[DType.uint64, 2](c0, c1)


@inline(.always)
def _load_block_be(
    src: ImmPointer[UInt8, _],
    i: Int,
    refin: Bool,
) -> SIMD[DType.uint64, 2]:
    """Carga 16 bytes como polinomio big-endian en dos lanes de 64 bits.

    Lane 0 = 64 bits bajos (bytes i+8..i+15), lane 1 = 64 bits altos
    (bytes i..i+7). Con `refin`, invierte los bits de cada byte.
    """
    var hi = byte_swap(load64_le(src, i))
    var lo = byte_swap(load64_le(src, i + 8))
    if refin:
        hi = _reflect_bytes64(hi)
        lo = _reflect_bytes64(lo)
    return SIMD[DType.uint64, 2](lo, hi)


@inline(.always)
def _should_use_clmul(params: CrcParams, n: Int) -> Bool:
    """Decide si el folding CLMUL compensa el coste fijo para `n` bytes."""
    var min_bytes = CLMUL_MIN_BYTES
    if params.width > 32:
        min_bytes = CLMUL_MIN_BYTES_WIDE
    if n < min_bytes:
        return False
    if (
        is_crc32c_reflected(params) or is_crc32_ieee_reflected(params)
    ) and n < CLMUL_MIN_BYTES_SLICING8:
        return False
    return True


def _winit_shifted(params: CrcParams) -> UInt64:
    """Estado inicial W0 = init * x^-w mod P mediante división por x."""
    var width = params.width
    var mask = width_mask(width)
    var poly = params.poly & mask
    var w_state = params.init & mask
    var highbit = UInt64(1) << UInt64(width - 1)
    for _ in range(width):
        var odd = w_state & UInt64(1)
        var omask = UInt64(0) - odd
        w_state = (
            ((w_state ^ (poly & omask)) >> UInt64(1))
            | (highbit & omask)
        )
    return w_state


def _clmul_finish(
    params: CrcParams,
    acc: SIMD[DType.uint64, 2],
    i: Int,
    src: ImmPointer[UInt8, _],
    n: Int,
    k64: UInt64,
    fold_reduce: Bool,
) -> UInt64:
    """Reduce el estado de 128 bits, procesa la cola y aplica refout/xorout."""
    var width = params.width
    var mask = width_mask(width)
    var poly = params.poly & mask

    # Reducir el polinomio acc (128 bits) módulo P mediante la recurrencia W.
    # Para anchos <= 48 se pliega la mitad alta con K64 (1 clmul por pliegue)
    # hasta que el grado sea < 64 y se recorre solo los bits resultantes.
    var w_acc = UInt64(0)
    var reduced = False
    if fold_reduce and width <= 48:
        var folds: Int
        if width <= 33:
            folds = 2
        elif width <= 43:
            folds = 3
        else:
            folds = 4
        var t = acc
        for _ in range(folds):
            t = _fold_hi64(t, k64)
        # SAFETY: tras los pliegues el grado es < 64, todo en t[0].
        var tv = t[0]
        for b in range(64):
            var bit = (tv >> UInt64(63 - b)) & UInt64(1)
            w_acc = _mul_x(w_acc, poly, mask, width) ^ bit
        reduced = True
    if not reduced:
        var hi = acc[1]
        var lo = acc[0]
        for b in range(64):
            var bit = (hi >> UInt64(63 - b)) & UInt64(1)
            w_acc = _mul_x(w_acc, poly, mask, width) ^ bit
        for b in range(64):
            var bit = (lo >> UInt64(63 - b)) & UInt64(1)
            w_acc = _mul_x(w_acc, poly, mask, width) ^ bit

    # Cola de bytes (< 16).
    var idx = i
    if params.refin:
        while idx < n:
            var byte_in = reflect_byte(src.unsafe_load(idx))
            for k in range(8):
                var bit = (UInt64(byte_in) >> UInt64(7 - k)) & UInt64(1)
                w_acc = _mul_x(w_acc, poly, mask, width) ^ bit
            idx += 1
    else:
        while idx < n:
            var byte_in = src.unsafe_load(idx)
            for k in range(8):
                var bit = (UInt64(byte_in) >> UInt64(7 - k)) & UInt64(1)
                w_acc = _mul_x(w_acc, poly, mask, width) ^ bit
            idx += 1

    # Deshacer el dominio desplazado: reg = W * x^w mod P.
    for _ in range(width):
        w_acc = _mul_x(w_acc, poly, mask, width)
    if params.refout:
        w_acc = reflect_bits(w_acc, width)
    return (w_acc ^ (params.xorout & mask)) & mask


def _crc_compute_clmul_core(
    params: CrcParams,
    constants: SIMD[DType.uint64, 2],
    w_init: UInt64,
    src: ImmPointer[UInt8, _],
    n: Int,
) -> UInt64:
    """Folding CLMUL de una cadena con constantes ya resueltas."""
    var acc = SIMD[DType.uint64, 2](w_init, UInt64(0))
    var i = 0
    # SAFETY: el bucle solo lee bloques completos de 16 bytes cuando i+16 <= n.
    if params.refin:
        while i + 16 <= n:
            var block = _load_block_be(src, i, True)
            acc = block ^ _clmul_pair(acc, constants)
            i += 16
    else:
        while i + 16 <= n:
            var block = _load_block_be(src, i, False)
            acc = block ^ _clmul_pair(acc, constants)
            i += 16
    return _clmul_finish(params, acc, i, src, n, UInt64(0), False)


def _crc_compute_clmul_alg_core(
    params: CrcParams,
    consts: SIMD[DType.uint64, 8],
    w_init: UInt64,
    k64: UInt64,
    src: ImmPointer[UInt8, _],
    n: Int,
) -> UInt64:
    """Folding CLMUL de 4 cadenas independientes para ocultar la latencia.

    Cada cadena procesa un bloque de cada grupo de 64 bytes con las constantes
    de avance `F^4`; al final se combinan con `F^3`, `F^2` y `F`. La cadena 3
    absorbe el estado inicial para que su peso final sea 1.
    """
    var fold1 = SIMD[DType.uint64, 2](consts[0], consts[1])
    var fold2 = SIMD[DType.uint64, 2](consts[2], consts[3])
    var fold3 = SIMD[DType.uint64, 2](consts[4], consts[5])
    var fold4 = SIMD[DType.uint64, 2](consts[6], consts[7])

    var acc = SIMD[DType.uint64, 2](w_init, UInt64(0))
    var i = 0
    if n >= 64:
        var zero = SIMD[DType.uint64, 2](UInt64(0), UInt64(0))
        var a0 = zero
        var a1 = zero
        var a2 = zero
        var a3 = acc
        # SAFETY: i + 64 <= n garantiza lecturas en [i, i+64).
        if params.refin:
            while i + 64 <= n:
                a0 = _load_block_be(src, i, True) ^ _clmul_pair(a0, fold4)
                a1 = _load_block_be(src, i + 16, True) ^ _clmul_pair(a1, fold4)
                a2 = _load_block_be(src, i + 32, True) ^ _clmul_pair(a2, fold4)
                a3 = _load_block_be(src, i + 48, True) ^ _clmul_pair(a3, fold4)
                i += 64
        else:
            while i + 64 <= n:
                a0 = _load_block_be(src, i, False) ^ _clmul_pair(a0, fold4)
                a1 = _load_block_be(src, i + 16, False) ^ _clmul_pair(a1, fold4)
                a2 = _load_block_be(src, i + 32, False) ^ _clmul_pair(a2, fold4)
                a3 = _load_block_be(src, i + 48, False) ^ _clmul_pair(a3, fold4)
                i += 64
        acc = (
            _clmul_pair(a0, fold3)
            ^ _clmul_pair(a1, fold2)
            ^ _clmul_pair(a2, fold1)
            ^ a3
        )

    # Bloques completos restantes (o toda la entrada si n < 64).
    if params.refin:
        while i + 16 <= n:
            acc = _load_block_be(src, i, True) ^ _clmul_pair(acc, fold1)
            i += 16
    else:
        while i + 16 <= n:
            acc = _load_block_be(src, i, False) ^ _clmul_pair(acc, fold1)
            i += 16
    return _clmul_finish(params, acc, i, src, n, k64, True)


def crc_compute_clmul(
    params: CrcParams,
    src: ImmPointer[UInt8, _],
    n: Int,
) -> UInt64:
    """Calcula el CRC con folding CLMUL de 16 bytes por iteración.

    Devuelve el resultado canónico (incluyendo `refout` y `xorout`). Si el
    ancho/params no son compatibles, el binario no compila CLMUL o la entrada
    no amortiza el coste fijo, delega en `crc_compute_auto`.
    """
    if not clmul_supported_params(params):
        return crc_compute_auto(params, src, n)
    comptime if not CLMUL_COMPILED:
        return crc_compute_auto(params, src, n)
    if not _should_use_clmul(params, n):
        return crc_compute_auto(params, src, n)
    var mask = width_mask(params.width)
    var constants = _fold_constants(params.poly & mask, params.width)
    return _crc_compute_clmul_core(
        params, constants, _winit_shifted(params), src, n
    )


def crc_compute_clmul_alg(
    alg: CrcAlgorithm,
    src: ImmPointer[UInt8, _],
    n: Int,
) -> UInt64:
    """CLMUL para una variante del catálogo con constantes precomputadas.

    Evita recalcular las constantes de folding y el estado inicial desplazado
    en cada llamada usando `crc_clmul_constants` y `crc_winit`, y usa 4 cadenas
    independientes en entrada grande para alcanzar el límite de throughput.
    """
    var params = crc_params(alg)
    if not clmul_supported_params(params):
        return crc_compute_auto(params, src, n)
    comptime if not CLMUL_COMPILED:
        return crc_compute_auto(params, src, n)
    if not _should_use_clmul(params, n):
        return crc_compute_auto(params, src, n)
    return _crc_compute_clmul_alg_core(
        params, crc_clmul_constants(alg), crc_winit(alg), crc_k64(alg), src, n
    )
