"""Aceleración CRC-32C por hardware y plan de ejecución CRC.

Detección (realizada una sola vez por `Runtime.discover()`):
- x86_64: instrucción `crc32` de SSE4.2 (intrínsecos `llvm.x86.sse42.crc32.*`)
  cuando `/proc/cpuinfo` declara `sse4_2` (`CapabilitySet.CRC32_HW`).
- ARM64: instrucción `crc32` (intrínsecos `llvm.aarch64.crc32*`) cuando
  `/proc/cpuinfo` declara `crc32` o en Apple Silicon (lo incluye por defecto).
- Otras plataformas: no hay instrucción CRC dedicada; se usa software.

Los intrínsecos solo se materializan si el objetivo de compilación contiene las
características necesarias (`+sse4.2`/`+crc32` en x86; selección por
`CompilationTarget`). Si no están, el código hardware se elimina en
compilación y el plan degrada a software.

Combinación multistream (n >= 4096): se reparten los datos en cuatro flujos
independientes de la instrucción `crc32` para romper la dependencia serial de
3 ciclos; las contribuciones se combinan con matrices GF(2) precomputadas
(`global_constant`), sin asignación dinámica ni operaciones no deterministas.
"""

from std.builtin.globals import global_constant
from std.collections import Array
from std.memory import ImmPointer
from std.sys.info import CompilationTarget
from std.sys.intrinsics import llvm_intrinsic

from contracts.capabilities import CapabilitySet
from contracts.errors import HalError, HalErrorKind
from tux_framework.crc.catalog import CrcAlgorithm, crc_find, crc_params
from tux_framework.crc.clmul import CLMUL_COMPILED, crc_compute_clmul, crc_compute_clmul_alg
from tux_framework.crc.engine import crc_compute, crc_compute_auto, crc_compute_table
from tux_framework.crc.engine import is_crc32c_reflected, reflected_init32, crc_validate_params
from tux_framework.crc.params import CrcParams
from tux_framework.crc.software import CRC32C_POLY_REFLECTED, crc32c_slicing8, load64_le

# Detección en tiempo de compilación de las instrucciones disponibles. En x86
# se exige AVX+SSE4.1 como garantía práctica de SSE4.2/CRC32; los builds genéricos
# (`--target-cpu=x86-64`) omiten la ruta hardware y evitan un fallo de selección
# de instrucción de LLVM.
comptime IS_X86 = CompilationTarget.is_x86()
comptime IS_ARM = CompilationTarget.is_arm()
comptime X86_CRC_COMPILED = (
    IS_X86 and CompilationTarget.has_sse4() and CompilationTarget.has_avx()
)
comptime HW_COMPILED = X86_CRC_COMPILED or IS_ARM

comptime CRC32C_MULTISTREAM_MIN: Int = 1024
comptime CRC32C_DUALSTREAM_MIN: Int = 512
comptime SHIFT_POWERS: Int = 64
comptime SHIFT_CHUNKS: Int = 16
comptime SHIFT_CHUNK_VALUES: Int = 4
comptime SHIFT_TABLE_ENTRIES: Int = (
    SHIFT_POWERS * SHIFT_CHUNKS * SHIFT_CHUNK_VALUES
)


enum CrcPath(Equatable, ImplicitlyCopyable, Writable):
    """Ruta de ejecución seleccionada para el cálculo CRC."""

    case bitwise
    case table
    case slicing8
    case hardware
    case clmul


@fieldwise_init
struct CrcPlan(Copyable, Movable, ImplicitlyCopyable):
    """Plan inmutable de ejecución CRC congelado a partir de capacidades."""

    var path: CrcPath

    @staticmethod
    def from_caps(caps: CapabilitySet) -> CrcPlan:
        """Elige hardware si la plataforma lo soporta; si no, software.

        - `hardware`: instrucción CRC32 dedicada (CRC-32C) y, en el mismo
          binario, folding CLMUL para el resto de variantes.
        - `clmul`: procesador con PCLMULQDQ (x86) o PMULL (ARM64) sin
          instrucción CRC32; acelera cualquier variante con polinomio impar.
        """
        comptime if HW_COMPILED:
            if caps.has(CapabilitySet.CRC32_HW):
                return CrcPlan(CrcPath.hardware)
        comptime if CLMUL_COMPILED:
            if (
                caps.has(CapabilitySet.PCLMUL)
                or caps.has(CapabilitySet.PMULL)
            ):
                return CrcPlan(CrcPath.clmul)
        return CrcPlan(CrcPath.slicing8)

    @staticmethod
    def software() -> CrcPlan:
        """Fuerza la ruta software optimizada (slicing-by-8 / tabla / bitwise)."""
        return CrcPlan(CrcPath.slicing8)

    @staticmethod
    def constant_time() -> CrcPlan:
        """Fuerza la ruta bitwise sin ramas dependientes del contenido."""
        return CrcPlan(CrcPath.bitwise)

    @staticmethod
    def hardware() -> CrcPlan:
        """Fuerza la ruta hardware (el llamador garantiza soporte real)."""
        return CrcPlan(CrcPath.hardware)

    @staticmethod
    def clmul() -> CrcPlan:
        """Fuerza el folding CLMUL (el llamador garantiza soporte real)."""
        return CrcPlan(CrcPath.clmul)

    def is_hardware(self) -> Bool:
        """Indica si el plan usa aceleración hardware/SIMD (CRC32 o CLMUL)."""
        return self.path == CrcPath.hardware or self.path == CrcPath.clmul


@inline(.always)
def _crc32c_hw_step8(crc: UInt32, word: UInt64) -> UInt32:
    """Actualiza el acumulador CRC-32C con 8 bytes."""
    comptime if X86_CRC_COMPILED:
        var r = llvm_intrinsic[
            "llvm.x86.sse42.crc32.64.64", UInt64, has_side_effect=False
        ](UInt64(crc), word)
        return UInt32(r & UInt64(0xFFFFFFFF))
    elif IS_ARM:
        return llvm_intrinsic[
            "llvm.aarch64.crc32x", UInt32, has_side_effect=False
        ](crc, word)
    else:
        return crc


@inline(.always)
def _crc32c_hw_step1(crc: UInt32, byte_in: UInt8) -> UInt32:
    """Actualiza el acumulador CRC-32C con un byte."""
    comptime if X86_CRC_COMPILED:
        return llvm_intrinsic[
            "llvm.x86.sse42.crc32.32.8", UInt32, has_side_effect=False
        ](crc, byte_in)
    elif IS_ARM:
        return llvm_intrinsic[
            "llvm.aarch64.crc32b", UInt32, has_side_effect=False
        ](crc, UInt32(byte_in))
    else:
        return crc


def _build_shift_table() -> Array[UInt32, SHIFT_TABLE_ENTRIES]:
    """Precomputa las matrices GF(2) de desplazamiento por bytes de CRC-32C.

    Para cada potencia `p` se almacenan 16 tablas de 4 valores (chunks de 2
    bits) que resuelven la matriz A^(2^p) con 16 accesos y sin ramas ni
    desplazamientos variables: A(crc) = (crc >> 8) ^ T0[crc & 0xFF].
    """
    var tab = Array[UInt32, SHIFT_TABLE_ENTRIES](fill=UInt32(0))
    var byte_table = Array[UInt32, 256](fill=UInt32(0))
    for j in range(256):
        var c = UInt32(j)
        for _ in range(8):
            if (c & UInt32(1)) != 0:
                c = (c >> UInt32(1)) ^ CRC32C_POLY_REFLECTED
            else:
                c = c >> UInt32(1)
        byte_table[j] = c
    var cols = Array[UInt32, 32](fill=UInt32(0))
    for i in range(32):
        var x = UInt32(1) << UInt32(i)
        var t0 = byte_table[Int(x & UInt32(0xFF))]
        cols[i] = (x >> UInt32(8)) ^ t0
    for power in range(SHIFT_POWERS):
        var base = power * (SHIFT_CHUNKS * SHIFT_CHUNK_VALUES)
        for j in range(SHIFT_CHUNKS):
            var c0 = cols[2 * j]
            var c1 = cols[2 * j + 1]
            tab[base + j * SHIFT_CHUNK_VALUES] = UInt32(0)
            tab[base + j * SHIFT_CHUNK_VALUES + 1] = c0
            tab[base + j * SHIFT_CHUNK_VALUES + 2] = c1
            tab[base + j * SHIFT_CHUNK_VALUES + 3] = c0 ^ c1
        if power + 1 < SHIFT_POWERS:
            var next = Array[UInt32, 32](fill=UInt32(0))
            for i in range(32):
                var col = cols[i]
                var res = UInt32(0)
                for b in range(32):
                    var mask = UInt32(0) - ((col >> UInt32(b)) & UInt32(1))
                    res = res ^ (cols[b] & mask)
                next[i] = res
            cols = next^
    return tab^


comptime CRC32C_SHIFT_TABLE: Array[UInt32, SHIFT_TABLE_ENTRIES] = (
    _build_shift_table()
)


@inline(.always)
def _shift_apply(
    table: Array[UInt32, SHIFT_TABLE_ENTRIES],
    power: Int,
    x: UInt32,
) -> UInt32:
    """Aplica la matriz A^(2^power) con 16 selecciones de 2 bits."""
    var base = power * (SHIFT_CHUNKS * SHIFT_CHUNK_VALUES)
    var r0 = UInt32(0)
    var r1 = UInt32(0)
    comptime for j in range(8):
        r0 = r0 ^ table.unsafe_get(
            base + j * 4 + Int((x >> UInt32(2 * j)) & UInt32(3))
        )
        r1 = r1 ^ table.unsafe_get(
            base + (j + 8) * 4
            + Int((x >> UInt32(16 + 2 * j)) & UInt32(3))
        )
    return r0 ^ r1


def _crc32c_shift(crc: UInt32, nbytes: UInt64) -> UInt32:
    """Desplaza el estado CRC-32C `nbytes` bytes ceros mediante matrices GF(2)."""
    ref mat = global_constant[CRC32C_SHIFT_TABLE]()
    var x = crc
    var n = nbytes
    var power = 0
    while n != UInt64(0) and power < SHIFT_POWERS:
        if (n & UInt64(1)) != UInt64(0):
            x = _shift_apply(mat, power, x)
        n = n >> UInt64(1)
        power += 1
    return x


@inline(.always)
def _crc32c_hw_single(
    src: ImmPointer[UInt8, _],
    n: Int,
    init_state: UInt32,
) -> UInt32:
    """Flujo único con la instrucción CRC-32C (8 bytes por iteración)."""
    var crc = init_state
    var i = 0
    # SAFETY: solo se lee [i, i+8) si i + 8 <= n.
    while i + 8 <= n:
        crc = _crc32c_hw_step8(crc, load64_le(src, i))
        i += 8
    # SAFETY: i <= n; el bucle lee src[i] solo con i < n.
    while i < n:
        crc = _crc32c_hw_step1(crc, src.unsafe_load(i))
        i += 1
    return crc


def _crc32c_hw_dual(
    src: ImmPointer[UInt8, _],
    n: Int,
    init_state: UInt32,
) -> UInt32:
    """Dos flujos CRC-32C en paralelo para tamaños medios."""
    var chunk = (n // 16) * 8
    guard chunk >= 32 else:
        return _crc32c_hw_single(src, n, init_state)

    # SAFETY: 2*chunk <= n; cada flujo lee en [0, chunk) o [chunk, n).
    var p0 = src
    var p1 = src.unsafe_offset(chunk)
    var c0 = init_state
    var c1 = UInt32(0)
    var i = 0
    while i < chunk:
        c0 = _crc32c_hw_step8(c0, load64_le(p0, i))
        c1 = _crc32c_hw_step8(c1, load64_le(p1, i))
        i += 8
    var len1 = n - chunk
    while i + 8 <= len1:
        c1 = _crc32c_hw_step8(c1, load64_le(p1, i))
        i += 8
    while i < len1:
        c1 = _crc32c_hw_step1(c1, p1.unsafe_load(i))
        i += 1
    return _crc32c_shift(c0, UInt64(n - chunk)) ^ c1


def _crc32c_hw_multi(
    src: ImmPointer[UInt8, _],
    n: Int,
    init_state: UInt32,
) -> UInt32:
    """Cuatro flujos CRC-32C en paralelo combinados con GF(2)."""
    var chunk = (n // 32) * 8
    guard chunk >= 64 else:
        return _crc32c_hw_single(src, n, init_state)

    # SAFETY: chunk >= 0 y 4*chunk <= n, por lo que cada flujo permanece dentro
    # de [0, n). El último flujo absorbe el resto de la entrada.
    var p0 = src
    var p1 = src.unsafe_offset(chunk)
    var p2 = src.unsafe_offset(chunk * 2)
    var p3 = src.unsafe_offset(chunk * 3)

    var c0 = init_state
    var c1 = UInt32(0)
    var c2 = UInt32(0)
    var c3 = UInt32(0)
    var i = 0
    while i < chunk:
        c0 = _crc32c_hw_step8(c0, load64_le(p0, i))
        c1 = _crc32c_hw_step8(c1, load64_le(p1, i))
        c2 = _crc32c_hw_step8(c2, load64_le(p2, i))
        c3 = _crc32c_hw_step8(c3, load64_le(p3, i))
        i += 8

    var len3 = n - 3 * chunk
    while i + 8 <= len3:
        c3 = _crc32c_hw_step8(c3, load64_le(p3, i))
        i += 8
    while i < len3:
        c3 = _crc32c_hw_step1(c3, p3.unsafe_load(i))
        i += 1

    var total = _crc32c_shift(c0, UInt64(n - chunk))
    total = total ^ _crc32c_shift(c1, UInt64(n - 2 * chunk))
    total = total ^ _crc32c_shift(c2, UInt64(n - 3 * chunk))
    total = total ^ c3
    return total


@inline(.always)
def crc32c_hardware(
    src: ImmPointer[UInt8, _],
    n: Int,
    init: UInt32 = 0xFFFFFFFF,
    xorout: UInt32 = 0xFFFFFFFF,
) -> UInt32:
    """CRC-32C con instrucción hardware; sin hardware compilado usa slicing-by-8.

    `init` es el estado reflejado inicial (semántica SSE4.2/ARM CRC32, igual
    que `cpu_simd.crc32c`). El llamador debe garantizar que la CPU soporta la
    extensión si usa esta función directamente; para selección automática,
    utilice `CrcPlan.from_caps(...)` y `crc_compute_plan(...)`.
    """
    if n <= 0:
        return init ^ xorout
    comptime if HW_COMPILED:
        var raw: UInt32
        if n >= CRC32C_MULTISTREAM_MIN:
            raw = _crc32c_hw_multi(src, n, init)
        elif n >= CRC32C_DUALSTREAM_MIN:
            raw = _crc32c_hw_dual(src, n, init)
        else:
            raw = _crc32c_hw_single(src, n, init)
        return raw ^ xorout
    else:
        return crc32c_slicing8(src, n, init, xorout)


@inline(.always)
def crc_compute_plan(
    plan: CrcPlan,
    params: CrcParams,
    src: ImmPointer[UInt8, _],
    n: Int,
) -> UInt64:
    """Calcula el CRC siguiendo el plan de ejecución congelado."""
    var width = params.width
    guard width >= 1 and width <= 64 else:
        return UInt64(0)

    if plan.path == CrcPath.bitwise:
        return crc_compute(params, src, n)

    if plan.path == CrcPath.hardware:
        if is_crc32c_reflected(params):
            comptime if HW_COMPILED:
                var mask = UInt64(0xFFFFFFFF)
                var init_refl = reflected_init32(params.init & mask)
                var xorout = UInt32(params.xorout & mask)
                return UInt64(crc32c_hardware(src, n, init_refl, xorout))
            else:
                return crc_compute_auto(params, src, n)
        # Cualquier otra variante del mismo binario usa folding CLMUL.
        return crc_compute_clmul(params, src, n)

    if plan.path == CrcPath.clmul:
        return crc_compute_clmul(params, src, n)

    if plan.path == CrcPath.table:
        return crc_compute_table(params, src, n)

    return crc_compute_auto(params, src, n)


def crc_compute_plan_checked(
    plan: CrcPlan,
    params: CrcParams,
    src: ImmPointer[UInt8, _],
    n: Int,
) raises HalError -> UInt64:
    """Versión validada de `crc_compute_plan` para fronteras de API."""
    crc_validate_params(params)
    if n < 0:
        raise HalError(
            kind=HalErrorKind.invalid_argument,
            detail="n negativo en crc_compute_plan",
            device=-1,
        )
    return crc_compute_plan(plan, params, src, n)


def crc_compute_alg_plan(
    plan: CrcPlan,
    alg: CrcAlgorithm,
    src: ImmPointer[UInt8, _],
    n: Int,
) -> UInt64:
    """Calcula el CRC de una variante del catálogo con el plan indicado.

    Usa las constantes de folding CLMUL precomputadas por variante para
    eliminar el coste de cálculo en cada llamada.
    """
    var params = crc_params(alg)
    if plan.path == CrcPath.bitwise:
        return crc_compute(params, src, n)
    if plan.path == CrcPath.table:
        return crc_compute_table(params, src, n)
    if plan.path == CrcPath.hardware:
        if is_crc32c_reflected(params):
            return crc_compute_plan(plan, params, src, n)
        return crc_compute_clmul_alg(alg, src, n)
    if plan.path == CrcPath.clmul:
        return crc_compute_clmul_alg(alg, src, n)
    return crc_compute_plan(plan, params, src, n)


def crc_compute_named_plan(
    plan: CrcPlan,
    name: String,
    src: ImmPointer[UInt8, _],
    n: Int,
) raises HalError -> UInt64:
    """Resuelve la variante por nombre/alias y calcula su CRC con el plan."""
    return crc_compute_alg_plan(plan, crc_find(name), src, n)


def crc_hardware_available(caps: CapabilitySet) -> Bool:
    """Indica si el plan resultante para `caps` usará hardware."""
    return CrcPlan.from_caps(caps).is_hardware()
