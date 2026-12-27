"""Álgebra GF(2⁸) compartida entre los componentes Mojo y MAX.

Polinomio irreducible `x^8 + x^4 + x^3 + x + 1` (0x11D, estándar AES/RS) y
tablas exponencial/logarítmica en `.rodata` materializadas en compilación
(`global_constant`), sin inicialización en runtime.
"""

from std.builtin.globals import global_constant
from std.collections import Array
from std.memory import ImmPointer, MutPointer
from std.sys.info import CompilationTarget
from std.sys.intrinsics import llvm_intrinsic

comptime GF_POLY: Int = 0x11D
"""Polinomio irreducible de GF(2⁸) (0x11D)."""

comptime GF_ORDER: Int = 255
comptime GF_EXP_LEN: Int = 512


def _build_gf_exp() -> Array[UInt8, GF_EXP_LEN]:
    """Tabla de exponentes `α^i` duplicada (índices hasta 510 sin módulo)."""
    var table = Array[UInt8, GF_EXP_LEN](fill=UInt8(0))
    var x = 1
    for i in range(GF_ORDER):
        table[i] = UInt8(x)
        x = x << 1
        if (x & 0x100) != 0:
            x = x ^ GF_POLY
    for i in range(GF_ORDER, GF_EXP_LEN):
        table[i] = table[i - GF_ORDER]
    return table^


def _build_gf_log() -> Array[UInt8, 256]:
    """Tabla de logaritmos discretos `log[α^i] = i` (`log[0]` no se usa)."""
    var table = Array[UInt8, 256](fill=UInt8(0))
    var x = 1
    for i in range(GF_ORDER):
        table[x] = UInt8(i)
        x = x << 1
        if (x & 0x100) != 0:
            x = x ^ GF_POLY
    return table^


comptime GF_EXP: Array[UInt8, GF_EXP_LEN] = _build_gf_exp()
comptime GF_LOG: Array[UInt8, 256] = _build_gf_log()


@inline(.always)
def gf8_exp(index: Int) -> UInt8:
    """`α^index` en GF(2⁸) para `index in [0, 510]`."""
    ref table = global_constant[GF_EXP]()
    return table[index]


@inline(.always)
def gf8_log(value: UInt8) -> UInt8:
    """Logaritmo discreto de `value` en GF(2⁸) (`value != 0`)."""
    ref table = global_constant[GF_LOG]()
    return table[Int(value)]


@inline(.always)
def gf8_mul(a: UInt8, b: UInt8) -> UInt8:
    """Multiplicación en GF(2⁸) por tablas."""
    if a == 0 or b == 0:
        return UInt8(0)
    ref exp = global_constant[GF_EXP]()
    ref log = global_constant[GF_LOG]()
    return exp[Int(log[Int(a)]) + Int(log[Int(b)])]


@inline(.always)
def gf8_inv(a: UInt8) -> UInt8:
    """Inverso multiplicativo en GF(2⁸); `gf8_inv(0) == 0`."""
    if a == 0:
        return UInt8(0)
    ref exp = global_constant[GF_EXP]()
    ref log = global_constant[GF_LOG]()
    return exp[GF_ORDER - Int(log[Int(a)])]


comptime _X86_AVX2: Bool = (
    CompilationTarget.is_x86() and CompilationTarget.has_avx2()
)


@inline(.always)
def _pshufb32(
    table: SIMD[DType.uint8, 32], indices: SIMD[DType.uint8, 32]
) -> SIMD[DType.uint8, 32]:
    """`pshufb` AVX2: sustituye cada byte de `indices` por `table[idx & 15]`."""
    comptime if _X86_AVX2:
        return llvm_intrinsic[
            "llvm.x86.avx2.pshuf.b",
            SIMD[DType.uint8, 32],
            SIMD[DType.uint8, 32],
            SIMD[DType.uint8, 32],
        ](table, indices)
    else:
        return SIMD[DType.uint8, 32](0)


@inline(.always)
def _build_nibble_vectors(
    c: UInt8,
) -> Tuple[SIMD[DType.uint8, 32], SIMD[DType.uint8, 32]]:
    """Construye las tablas de lookup de nibble bajo/alto para `c`."""
    var lo = SIMD[DType.uint8, 32](0)
    var hi = SIMD[DType.uint8, 32](0)
    for j in range(16):
        lo[j] = gf8_mul(c, UInt8(j))
        hi[j] = gf8_mul(c, UInt8(j * 16))
        lo[16 + j] = lo[j]
        hi[16 + j] = hi[j]
    return (lo, hi)


def gf8_muladd_vec(
    c: UInt8, src: ImmPointer[UInt8, _], dst: MutPointer[UInt8, _], n: Int
):
    """Acumula `dst[i] ^= c * src[i]` con kernel vectorial (AVX2 si existe).

    En x86_64 con AVX2 usa la descomposición en nibbles + `vpshufb` (32 B por
    iteración, sin ramas dependientes del contenido). En el resto de casos
    ejecuta la ruta escalar por tablas, bit-exacta con la vectorial.
    """
    if c == 0 or n <= 0:
        return
    if c == 1:
        comptime if _X86_AVX2:
            var i = 0
            while i + 32 <= n:
                var sv = src.unsafe_load[width=32, alignment=1](i)
                var dv = dst.unsafe_load[width=32, alignment=1](i)
                dst.unsafe_store[width=32, alignment=1](i, dv ^ sv)
                i += 32
            while i < n:
                dst.unsafe_store(i, dst.unsafe_load(i) ^ src.unsafe_load(i))
                i += 1
            return
        else:
            for i in range(n):
                dst.unsafe_store(i, dst.unsafe_load(i) ^ src.unsafe_load(i))
            return

    comptime if _X86_AVX2:
        var (lo_tbl, hi_tbl) = _build_nibble_vectors(c)
        var mask0f = SIMD[DType.uint8, 32](0x0F)
        var i = 0
        while i + 32 <= n:
            var v = src.unsafe_load[width=32, alignment=1](i)
            var dv = dst.unsafe_load[width=32, alignment=1](i)
            var lo = _pshufb32(lo_tbl, v & mask0f)
            var hi = _pshufb32(hi_tbl, v >> UInt8(4))
            dst.unsafe_store[width=32, alignment=1](i, dv ^ lo ^ hi)
            i += 32
        while i < n:
            dst.unsafe_store(
                i, dst.unsafe_load(i) ^ gf8_mul(c, src.unsafe_load(i))
            )
            i += 1
    else:
        ref exp = global_constant[GF_EXP]()
        ref log = global_constant[GF_LOG]()
        var log_c = Int(log[Int(c)])
        for i in range(n):
            var b = src.unsafe_load(i)
            if b != 0:
                var p = exp[log_c + Int(log[Int(b)])]
                dst.unsafe_store(i, dst.unsafe_load(i) ^ p)


def gf8_muladd(
    c: UInt8, src: ImmPointer[UInt8, _], dst: MutPointer[UInt8, _], n: Int
):
    """Acumula `dst[i] ^= c * src[i]` para `i in [0, n)` (ruta vectorial)."""
    gf8_muladd_vec(c, src, dst, n)
