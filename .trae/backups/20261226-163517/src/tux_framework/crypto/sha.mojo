"""SHA-2 (FIPS 180-4) y HMAC de alto rendimiento.

Implementa SHA-256, SHA-384 y SHA-512 con:
- Ruta software optimizada y portable: rondas sin ramas, agenda de mensaje
  circular de 16 palabras (mínimo uso de pila) y sin tablas dependientes de
  datos (tiempo constante frente al contenido).
- Ruta hardware x86 SHA-NI para SHA-256 cuando el binario la compila
  (``-Dsha_ni=true`` y ``--target-features=+sha``) y la CPU declara
  ``CapabilitySet.SHA_HW``; usa ``sha256rnds2/sha256msg1/sha256msg2`` con la
  secuencia de 64 rondas por bloque (latencia independiente del dato).
- HMAC-SHA256/HMAC-SHA512 (RFC 2104) reutilizando la misma ruta.

Diseño constante-tiempo: las únicas ramas dependen del tamaño de entrada
(público), nunca del contenido de clave o mensaje. Todas las estructuras son
fijas (`Array[T, N]`), sin asignación dinámica.
"""

from std.builtin.globals import global_constant
from std.collections import Array
from std.math import min
from std.memory import ImmPointer, MutPointer
from std.sys.intrinsics import llvm_intrinsic

from contracts.capabilities import CapabilitySet
from tux_framework.sys.hwcaps import SHA_NI_COMPILED

comptime SHA256_BLOCK_BYTES: Int = 64
comptime SHA256_DIGEST_BYTES: Int = 32
comptime SHA512_BLOCK_BYTES: Int = 128
comptime SHA512_DIGEST_BYTES: Int = 64
comptime SHA384_DIGEST_BYTES: Int = 48


# ---------------------------------------------------------------------------
# Tablas de constantes FIPS 180-4
# ---------------------------------------------------------------------------
def _sha256_k_table() -> Array[UInt32, 64]:
    var a = Array[UInt32, 64](fill=UInt32(0))
    a[0] = UInt32(0x428A2F98)
    a[1] = UInt32(0x71374491)
    a[2] = UInt32(0xB5C0FBCF)
    a[3] = UInt32(0xE9B5DBA5)
    a[4] = UInt32(0x3956C25B)
    a[5] = UInt32(0x59F111F1)
    a[6] = UInt32(0x923F82A4)
    a[7] = UInt32(0xAB1C5ED5)
    a[8] = UInt32(0xD807AA98)
    a[9] = UInt32(0x12835B01)
    a[10] = UInt32(0x243185BE)
    a[11] = UInt32(0x550C7DC3)
    a[12] = UInt32(0x72BE5D74)
    a[13] = UInt32(0x80DEB1FE)
    a[14] = UInt32(0x9BDC06A7)
    a[15] = UInt32(0xC19BF174)
    a[16] = UInt32(0xE49B69C1)
    a[17] = UInt32(0xEFBE4786)
    a[18] = UInt32(0xFC19DC6)
    a[19] = UInt32(0x240CA1CC)
    a[20] = UInt32(0x2DE92C6F)
    a[21] = UInt32(0x4A7484AA)
    a[22] = UInt32(0x5CB0A9DC)
    a[23] = UInt32(0x76F988DA)
    a[24] = UInt32(0x983E5152)
    a[25] = UInt32(0xA831C66D)
    a[26] = UInt32(0xB00327C8)
    a[27] = UInt32(0xBF597FC7)
    a[28] = UInt32(0xC6E00BF3)
    a[29] = UInt32(0xD5A79147)
    a[30] = UInt32(0x6CA6351)
    a[31] = UInt32(0x14292967)
    a[32] = UInt32(0x27B70A85)
    a[33] = UInt32(0x2E1B2138)
    a[34] = UInt32(0x4D2C6DFC)
    a[35] = UInt32(0x53380D13)
    a[36] = UInt32(0x650A7354)
    a[37] = UInt32(0x766A0ABB)
    a[38] = UInt32(0x81C2C92E)
    a[39] = UInt32(0x92722C85)
    a[40] = UInt32(0xA2BFE8A1)
    a[41] = UInt32(0xA81A664B)
    a[42] = UInt32(0xC24B8B70)
    a[43] = UInt32(0xC76C51A3)
    a[44] = UInt32(0xD192E819)
    a[45] = UInt32(0xD6990624)
    a[46] = UInt32(0xF40E3585)
    a[47] = UInt32(0x106AA070)
    a[48] = UInt32(0x19A4C116)
    a[49] = UInt32(0x1E376C08)
    a[50] = UInt32(0x2748774C)
    a[51] = UInt32(0x34B0BCB5)
    a[52] = UInt32(0x391C0CB3)
    a[53] = UInt32(0x4ED8AA4A)
    a[54] = UInt32(0x5B9CCA4F)
    a[55] = UInt32(0x682E6FF3)
    a[56] = UInt32(0x748F82EE)
    a[57] = UInt32(0x78A5636F)
    a[58] = UInt32(0x84C87814)
    a[59] = UInt32(0x8CC70208)
    a[60] = UInt32(0x90BEFFFA)
    a[61] = UInt32(0xA4506CEB)
    a[62] = UInt32(0xBEF9A3F7)
    a[63] = UInt32(0xC67178F2)
    return a^


def _sha512_k_table() -> Array[UInt64, 80]:
    var a = Array[UInt64, 80](fill=UInt64(0))
    a[0] = UInt64(0x428A2F98D728AE22)
    a[1] = UInt64(0x7137449123EF65CD)
    a[2] = UInt64(0xB5C0FBCFEC4D3B2F)
    a[3] = UInt64(0xE9B5DBA58189DBBC)
    a[4] = UInt64(0x3956C25BF348B538)
    a[5] = UInt64(0x59F111F1B605D019)
    a[6] = UInt64(0x923F82A4AF194F9B)
    a[7] = UInt64(0xAB1C5ED5DA6D8118)
    a[8] = UInt64(0xD807AA98A3030242)
    a[9] = UInt64(0x12835B0145706FBE)
    a[10] = UInt64(0x243185BE4EE4B28C)
    a[11] = UInt64(0x550C7DC3D5FFB4E2)
    a[12] = UInt64(0x72BE5D74F27B896F)
    a[13] = UInt64(0x80DEB1FE3B1696B1)
    a[14] = UInt64(0x9BDC06A725C71235)
    a[15] = UInt64(0xC19BF174CF692694)
    a[16] = UInt64(0xE49B69C19EF14AD2)
    a[17] = UInt64(0xEFBE4786384F25E3)
    a[18] = UInt64(0xFC19DC68B8CD5B5)
    a[19] = UInt64(0x240CA1CC77AC9C65)
    a[20] = UInt64(0x2DE92C6F592B0275)
    a[21] = UInt64(0x4A7484AA6EA6E483)
    a[22] = UInt64(0x5CB0A9DCBD41FBD4)
    a[23] = UInt64(0x76F988DA831153B5)
    a[24] = UInt64(0x983E5152EE66DFAB)
    a[25] = UInt64(0xA831C66D2DB43210)
    a[26] = UInt64(0xB00327C898FB213F)
    a[27] = UInt64(0xBF597FC7BEEF0EE4)
    a[28] = UInt64(0xC6E00BF33DA88FC2)
    a[29] = UInt64(0xD5A79147930AA725)
    a[30] = UInt64(0x6CA6351E003826F)
    a[31] = UInt64(0x142929670A0E6E70)
    a[32] = UInt64(0x27B70A8546D22FFC)
    a[33] = UInt64(0x2E1B21385C26C926)
    a[34] = UInt64(0x4D2C6DFC5AC42AED)
    a[35] = UInt64(0x53380D139D95B3DF)
    a[36] = UInt64(0x650A73548BAF63DE)
    a[37] = UInt64(0x766A0ABB3C77B2A8)
    a[38] = UInt64(0x81C2C92E47EDAEE6)
    a[39] = UInt64(0x92722C851482353B)
    a[40] = UInt64(0xA2BFE8A14CF10364)
    a[41] = UInt64(0xA81A664BBC423001)
    a[42] = UInt64(0xC24B8B70D0F89791)
    a[43] = UInt64(0xC76C51A30654BE30)
    a[44] = UInt64(0xD192E819D6EF5218)
    a[45] = UInt64(0xD69906245565A910)
    a[46] = UInt64(0xF40E35855771202A)
    a[47] = UInt64(0x106AA07032BBD1B8)
    a[48] = UInt64(0x19A4C116B8D2D0C8)
    a[49] = UInt64(0x1E376C085141AB53)
    a[50] = UInt64(0x2748774CDF8EEB99)
    a[51] = UInt64(0x34B0BCB5E19B48A8)
    a[52] = UInt64(0x391C0CB3C5C95A63)
    a[53] = UInt64(0x4ED8AA4AE3418ACB)
    a[54] = UInt64(0x5B9CCA4F7763E373)
    a[55] = UInt64(0x682E6FF3D6B2B8A3)
    a[56] = UInt64(0x748F82EE5DEFB2FC)
    a[57] = UInt64(0x78A5636F43172F60)
    a[58] = UInt64(0x84C87814A1F0AB72)
    a[59] = UInt64(0x8CC702081A6439EC)
    a[60] = UInt64(0x90BEFFFA23631E28)
    a[61] = UInt64(0xA4506CEBDE82BDE9)
    a[62] = UInt64(0xBEF9A3F7B2C67915)
    a[63] = UInt64(0xC67178F2E372532B)
    a[64] = UInt64(0xCA273ECEEA26619C)
    a[65] = UInt64(0xD186B8C721C0C207)
    a[66] = UInt64(0xEADA7DD6CDE0EB1E)
    a[67] = UInt64(0xF57D4F7FEE6ED178)
    a[68] = UInt64(0x6F067AA72176FBA)
    a[69] = UInt64(0xA637DC5A2C898A6)
    a[70] = UInt64(0x113F9804BEF90DAE)
    a[71] = UInt64(0x1B710B35131C471B)
    a[72] = UInt64(0x28DB77F523047D84)
    a[73] = UInt64(0x32CAAB7B40C72493)
    a[74] = UInt64(0x3C9EBE0A15C9BEBC)
    a[75] = UInt64(0x431D67C49C100D4C)
    a[76] = UInt64(0x4CC5D4BECB3E42B6)
    a[77] = UInt64(0x597F299CFC657E2A)
    a[78] = UInt64(0x5FCB6FAB3AD6FAEC)
    a[79] = UInt64(0x6C44198C4A475817)
    return a^


comptime SHA256_K: Array[UInt32, 64] = _sha256_k_table()
comptime SHA512_K: Array[UInt64, 80] = _sha512_k_table()


# ---------------------------------------------------------------------------
# Plan de ejecución SHA
# ---------------------------------------------------------------------------
enum ShaPath(Equatable, ImplicitlyCopyable, Writable):
    case software
    case sha_ni


@fieldwise_init
struct ShaPlan(Copyable, Movable, ImplicitlyCopyable):
    """Plan SHA congelado a partir de capacidades."""

    var path: ShaPath

    @staticmethod
    def from_caps(caps: CapabilitySet) -> ShaPlan:
        comptime if SHA_NI_COMPILED:
            if caps.has(CapabilitySet.SHA_HW):
                return ShaPlan(ShaPath.sha_ni)
        return ShaPlan(ShaPath.software)

    @staticmethod
    def software() -> ShaPlan:
        return ShaPlan(ShaPath.software)

    @staticmethod
    def hardware() -> ShaPlan:
        comptime if SHA_NI_COMPILED:
            return ShaPlan(ShaPath.sha_ni)
        return ShaPlan(ShaPath.software)

    @inline(.always)
    def is_hardware(self) -> Bool:
        return self.path == ShaPath.sha_ni


@inline(.always)
def sha_ni_compiled() -> Bool:
    return SHA_NI_COMPILED


# ---------------------------------------------------------------------------
# Carga/almacenamiento y rotaciones
# ---------------------------------------------------------------------------
@inline(.always)
def _load32_be(src: ImmPointer[UInt8, _], i: Int) -> UInt32:
    return (
        (UInt32(src.unsafe_load(i)) << UInt32(24))
        | (UInt32(src.unsafe_load(i + 1)) << UInt32(16))
        | (UInt32(src.unsafe_load(i + 2)) << UInt32(8))
        | UInt32(src.unsafe_load(i + 3))
    )


@inline(.always)
def _load64_be(src: ImmPointer[UInt8, _], i: Int) -> UInt64:
    return (
        (UInt64(src.unsafe_load(i)) << UInt64(56))
        | (UInt64(src.unsafe_load(i + 1)) << UInt64(48))
        | (UInt64(src.unsafe_load(i + 2)) << UInt64(40))
        | (UInt64(src.unsafe_load(i + 3)) << UInt64(32))
        | (UInt64(src.unsafe_load(i + 4)) << UInt64(24))
        | (UInt64(src.unsafe_load(i + 5)) << UInt64(16))
        | (UInt64(src.unsafe_load(i + 6)) << UInt64(8))
        | UInt64(src.unsafe_load(i + 7))
    )


@inline(.always)
def _store32_be(dst: MutPointer[UInt8, _], i: Int, v: UInt32):
    dst.unsafe_store(i, UInt8((v >> UInt32(24)) & UInt32(0xFF)))
    dst.unsafe_store(i + 1, UInt8((v >> UInt32(16)) & UInt32(0xFF)))
    dst.unsafe_store(i + 2, UInt8((v >> UInt32(8)) & UInt32(0xFF)))
    dst.unsafe_store(i + 3, UInt8(v & UInt32(0xFF)))


@inline(.always)
def _store64_be(dst: MutPointer[UInt8, _], i: Int, v: UInt64):
    comptime for k in range(8):
        dst.unsafe_store(
            i + k,
            UInt8((v >> UInt64(8 * (7 - k))) & UInt64(0xFF)),
        )


@inline(.always)
def _rotr32(x: UInt32, n: UInt32) -> UInt32:
    return (x >> n) | (x << (UInt32(32) - n))


@inline(.always)
def _rotr64(x: UInt64, n: UInt64) -> UInt64:
    return (x >> n) | (x << (UInt64(64) - n))


@inline(.always)
def _s0_256(x: UInt32) -> UInt32:
    return _rotr32(x, UInt32(7)) ^ _rotr32(x, UInt32(18)) ^ (x >> UInt32(3))


@inline(.always)
def _s1_256(x: UInt32) -> UInt32:
    return _rotr32(x, UInt32(17)) ^ _rotr32(x, UInt32(19)) ^ (x >> UInt32(10))


@inline(.always)
def _big_s0_256(x: UInt32) -> UInt32:
    return _rotr32(x, UInt32(2)) ^ _rotr32(x, UInt32(13)) ^ _rotr32(x, UInt32(22))


@inline(.always)
def _big_s1_256(x: UInt32) -> UInt32:
    return _rotr32(x, UInt32(6)) ^ _rotr32(x, UInt32(11)) ^ _rotr32(x, UInt32(25))


@inline(.always)
def _s0_512(x: UInt64) -> UInt64:
    return _rotr64(x, UInt64(1)) ^ _rotr64(x, UInt64(8)) ^ (x >> UInt64(7))


@inline(.always)
def _s1_512(x: UInt64) -> UInt64:
    return _rotr64(x, UInt64(19)) ^ _rotr64(x, UInt64(61)) ^ (x >> UInt64(6))


@inline(.always)
def _big_s0_512(x: UInt64) -> UInt64:
    return _rotr64(x, UInt64(28)) ^ _rotr64(x, UInt64(34)) ^ _rotr64(x, UInt64(39))


@inline(.always)
def _big_s1_512(x: UInt64) -> UInt64:
    return _rotr64(x, UInt64(14)) ^ _rotr64(x, UInt64(18)) ^ _rotr64(x, UInt64(41))


@inline(.always)
def _ch32(x: UInt32, y: UInt32, z: UInt32) -> UInt32:
    return (x & y) ^ ((x ^ UInt32(0xFFFFFFFF)) & z)


@inline(.always)
def _maj32(x: UInt32, y: UInt32, z: UInt32) -> UInt32:
    return (x & y) ^ (x & z) ^ (y & z)


@inline(.always)
def _ch64(x: UInt64, y: UInt64, z: UInt64) -> UInt64:
    return (x & y) ^ ((x ^ UInt64(0xFFFFFFFFFFFFFFFF)) & z)


@inline(.always)
def _maj64(x: UInt64, y: UInt64, z: UInt64) -> UInt64:
    return (x & y) ^ (x & z) ^ (y & z)


# ---------------------------------------------------------------------------
# SHA-256 software
# ---------------------------------------------------------------------------
@fieldwise_init
struct _St256(Copyable, Movable, ImplicitlyCopyable):
    var a: UInt32
    var b: UInt32
    var c: UInt32
    var d: UInt32
    var e: UInt32
    var f: UInt32
    var g: UInt32
    var h: UInt32


@inline(.always)
def _sha256_round(st: _St256, k: UInt32, wv: UInt32) -> _St256:
    var t1 = (
        st.h + _big_s1_256(st.e) + _ch32(st.e, st.f, st.g) + k + wv
    )
    var t2 = _big_s0_256(st.a) + _maj32(st.a, st.b, st.c)
    return _St256(
        a=t1 + t2,
        b=st.a,
        c=st.b,
        d=st.c,
        e=st.d + t1,
        f=st.e,
        g=st.f,
        h=st.g,
    )


def _sha256_compress_soft(
    mut state: Array[UInt32, 8],
    data: ImmPointer[UInt8, _],
    offset: Int,
    nblocks: Int,
):
    ref ktab = global_constant[SHA256_K]()
    var blk = offset
    for _ in range(nblocks):
        var w = Array[UInt32, 16](fill=UInt32(0))
        for i in range(16):
            w[i] = _load32_be(data, blk + 4 * i)
        var st = _St256(
            a=state[0],
            b=state[1],
            c=state[2],
            d=state[3],
            e=state[4],
            f=state[5],
            g=state[6],
            h=state[7],
        )
        for i in range(16):
            st = _sha256_round(st, ktab[i], w[i])
        for i in range(16, 64):
            var j = i & 15
            w[j] = (
                w[j]
                + _s0_256(w[(j + 1) & 15])
                + w[(j + 9) & 15]
                + _s1_256(w[(j + 14) & 15])
            )
            st = _sha256_round(st, ktab[i], w[j])
        state[0] = state[0] + st.a
        state[1] = state[1] + st.b
        state[2] = state[2] + st.c
        state[3] = state[3] + st.d
        state[4] = state[4] + st.e
        state[5] = state[5] + st.f
        state[6] = state[6] + st.g
        state[7] = state[7] + st.h
        blk += 64


# ---------------------------------------------------------------------------
# SHA-256 hardware SHA-NI (x86)
# ---------------------------------------------------------------------------
@inline(.always)
def _shuf0e(v: SIMD[DType.uint32, 4]) -> SIMD[DType.uint32, 4]:
    return SIMD[DType.uint32, 4](v[2], v[3], v[0], v[0])


@inline(.always)
def _shuf_b1(v: SIMD[DType.uint32, 4]) -> SIMD[DType.uint32, 4]:
    return SIMD[DType.uint32, 4](v[1], v[0], v[3], v[2])


@inline(.always)
def _shuf_1b(v: SIMD[DType.uint32, 4]) -> SIMD[DType.uint32, 4]:
    return SIMD[DType.uint32, 4](v[3], v[2], v[1], v[0])


@inline(.always)
def _alignr4(
    a: SIMD[DType.uint32, 4], b: SIMD[DType.uint32, 4]
) -> SIMD[DType.uint32, 4]:
    return SIMD[DType.uint32, 4](b[1], b[2], b[3], a[0])


@inline(.always)
def _alignr8(
    a: SIMD[DType.uint32, 4], b: SIMD[DType.uint32, 4]
) -> SIMD[DType.uint32, 4]:
    return SIMD[DType.uint32, 4](b[2], b[3], a[0], a[1])


@inline(.always)
def _blend_f0(
    a: SIMD[DType.uint32, 4], b: SIMD[DType.uint32, 4]
) -> SIMD[DType.uint32, 4]:
    return SIMD[DType.uint32, 4](a[0], a[1], b[2], b[3])


@inline(.always)
def _sha256rnds2(
    a: SIMD[DType.uint32, 4],
    b: SIMD[DType.uint32, 4],
    k: SIMD[DType.uint32, 4],
) -> SIMD[DType.uint32, 4]:
    comptime if SHA_NI_COMPILED:
        return llvm_intrinsic[
            "llvm.x86.sha256rnds2",
            SIMD[DType.uint32, 4],
            SIMD[DType.uint32, 4],
            SIMD[DType.uint32, 4],
            SIMD[DType.uint32, 4],
        ](a, b, k)
    else:
        return a


@inline(.always)
def _sha256msg1(
    a: SIMD[DType.uint32, 4], b: SIMD[DType.uint32, 4]
) -> SIMD[DType.uint32, 4]:
    comptime if SHA_NI_COMPILED:
        return llvm_intrinsic[
            "llvm.x86.sha256msg1",
            SIMD[DType.uint32, 4],
            SIMD[DType.uint32, 4],
            SIMD[DType.uint32, 4],
        ](a, b)
    else:
        return a


@inline(.always)
def _sha256msg2(
    a: SIMD[DType.uint32, 4], b: SIMD[DType.uint32, 4]
) -> SIMD[DType.uint32, 4]:
    comptime if SHA_NI_COMPILED:
        return llvm_intrinsic[
            "llvm.x86.sha256msg2",
            SIMD[DType.uint32, 4],
            SIMD[DType.uint32, 4],
            SIMD[DType.uint32, 4],
        ](a, b)
    else:
        return a


@inline(.always)
def _vec_add32(
    a: SIMD[DType.uint32, 4], b: SIMD[DType.uint32, 4]
) -> SIMD[DType.uint32, 4]:
    return a + b


@inline(.always)
def _load_be_vec4(
    data: ImmPointer[UInt8, _], offset: Int
) -> SIMD[DType.uint32, 4]:
    comptime if SHA_NI_COMPILED:
        # Carga 128 bits y permuta bytes con PSHUFB de 128 bits (SSSE3). Se
        # evita que LLVM combine variables en YMM de 256 bits: mezclar AVX-256
        # con las instrucciones SHA-NI (solo SSE) provoca penalizaciones de
        # transición de estado y degrada el rendimiento en >10x.
        var raw = data.unsafe_load[width=16, alignment=1](offset)
        var mask = SIMD[DType.uint8, 16](
            3, 2, 1, 0, 7, 6, 5, 4, 11, 10, 9, 8, 15, 14, 13, 12
        )
        var swapped = llvm_intrinsic[
            "llvm.x86.ssse3.pshuf.b.128",
            SIMD[DType.uint8, 16],
            SIMD[DType.uint8, 16],
            SIMD[DType.uint8, 16],
        ](raw, mask)
        return SIMD[DType.uint32, 4].from_bytes(swapped.as_bytes())
    else:
        return SIMD[DType.uint32, 4](
            _load32_be(data, offset),
            _load32_be(data, offset + 4),
            _load32_be(data, offset + 8),
            _load32_be(data, offset + 12),
        )


@inline(.always)
def _kvec256(ktab: Array[UInt32, 64], i: Int) -> SIMD[DType.uint32, 4]:
    return SIMD[DType.uint32, 4](
        ktab[i], ktab[i + 1], ktab[i + 2], ktab[i + 3]
    )


def _sha256_compress_hw(
    mut state: Array[UInt32, 8],
    data: ImmPointer[UInt8, _],
    offset: Int,
    nblocks: Int,
):
    """Compresión SHA-256 con SHA-NI (secuencia de la especificación Intel)."""
    comptime if SHA_NI_COMPILED:
        ref ktab = global_constant[SHA256_K]()
        var s_init0 = SIMD[DType.uint32, 4](
            state[0], state[1], state[2], state[3]
        )
        var s_init1 = SIMD[DType.uint32, 4](
            state[4], state[5], state[6], state[7]
        )
        var tmp = _shuf_b1(s_init0)
        var st1 = _shuf_1b(s_init1)
        var st0 = _alignr8(tmp, st1)
        st1 = _blend_f0(st1, tmp)

        var base = offset
        for _ in range(nblocks):
            var abef_save = st0
            var cdgh_save = st1
            var msg0 = _load_be_vec4(data, base)
            var msg1 = _load_be_vec4(data, base + 16)
            var msg2 = _load_be_vec4(data, base + 32)
            var msg3 = _load_be_vec4(data, base + 48)

            # Rondas 0-3
            var msg = _vec_add32(msg0, _kvec256(ktab, 0))
            st1 = _sha256rnds2(st1, st0, msg)
            msg = _shuf0e(msg)
            st0 = _sha256rnds2(st0, st1, msg)
            # Rondas 4-7
            msg = _vec_add32(msg1, _kvec256(ktab, 4))
            st1 = _sha256rnds2(st1, st0, msg)
            msg = _shuf0e(msg)
            st0 = _sha256rnds2(st0, st1, msg)
            msg0 = _sha256msg1(msg0, msg1)
            # Rondas 8-11
            msg = _vec_add32(msg2, _kvec256(ktab, 8))
            st1 = _sha256rnds2(st1, st0, msg)
            msg = _shuf0e(msg)
            st0 = _sha256rnds2(st0, st1, msg)
            msg1 = _sha256msg1(msg1, msg2)
            # Rondas 12-15
            msg = _vec_add32(msg3, _kvec256(ktab, 12))
            st1 = _sha256rnds2(st1, st0, msg)
            tmp = _alignr4(msg3, msg2)
            msg0 = _vec_add32(msg0, tmp)
            msg0 = _sha256msg2(msg0, msg3)
            msg = _shuf0e(msg)
            st0 = _sha256rnds2(st0, st1, msg)
            msg2 = _sha256msg1(msg2, msg3)
            # Rondas 16-19
            msg = _vec_add32(msg0, _kvec256(ktab, 16))
            st1 = _sha256rnds2(st1, st0, msg)
            tmp = _alignr4(msg0, msg3)
            msg1 = _vec_add32(msg1, tmp)
            msg1 = _sha256msg2(msg1, msg0)
            msg = _shuf0e(msg)
            st0 = _sha256rnds2(st0, st1, msg)
            msg3 = _sha256msg1(msg3, msg0)
            # Rondas 20-23
            msg = _vec_add32(msg1, _kvec256(ktab, 20))
            st1 = _sha256rnds2(st1, st0, msg)
            tmp = _alignr4(msg1, msg0)
            msg2 = _vec_add32(msg2, tmp)
            msg2 = _sha256msg2(msg2, msg1)
            msg = _shuf0e(msg)
            st0 = _sha256rnds2(st0, st1, msg)
            msg0 = _sha256msg1(msg0, msg1)
            # Rondas 24-27
            msg = _vec_add32(msg2, _kvec256(ktab, 24))
            st1 = _sha256rnds2(st1, st0, msg)
            tmp = _alignr4(msg2, msg1)
            msg3 = _vec_add32(msg3, tmp)
            msg3 = _sha256msg2(msg3, msg2)
            msg = _shuf0e(msg)
            st0 = _sha256rnds2(st0, st1, msg)
            msg1 = _sha256msg1(msg1, msg2)
            # Rondas 28-31
            msg = _vec_add32(msg3, _kvec256(ktab, 28))
            st1 = _sha256rnds2(st1, st0, msg)
            tmp = _alignr4(msg3, msg2)
            msg0 = _vec_add32(msg0, tmp)
            msg0 = _sha256msg2(msg0, msg3)
            msg = _shuf0e(msg)
            st0 = _sha256rnds2(st0, st1, msg)
            msg2 = _sha256msg1(msg2, msg3)
            # Rondas 32-35
            msg = _vec_add32(msg0, _kvec256(ktab, 32))
            st1 = _sha256rnds2(st1, st0, msg)
            tmp = _alignr4(msg0, msg3)
            msg1 = _vec_add32(msg1, tmp)
            msg1 = _sha256msg2(msg1, msg0)
            msg = _shuf0e(msg)
            st0 = _sha256rnds2(st0, st1, msg)
            msg3 = _sha256msg1(msg3, msg0)
            # Rondas 36-39
            msg = _vec_add32(msg1, _kvec256(ktab, 36))
            st1 = _sha256rnds2(st1, st0, msg)
            tmp = _alignr4(msg1, msg0)
            msg2 = _vec_add32(msg2, tmp)
            msg2 = _sha256msg2(msg2, msg1)
            msg = _shuf0e(msg)
            st0 = _sha256rnds2(st0, st1, msg)
            msg0 = _sha256msg1(msg0, msg1)
            # Rondas 40-43
            msg = _vec_add32(msg2, _kvec256(ktab, 40))
            st1 = _sha256rnds2(st1, st0, msg)
            tmp = _alignr4(msg2, msg1)
            msg3 = _vec_add32(msg3, tmp)
            msg3 = _sha256msg2(msg3, msg2)
            msg = _shuf0e(msg)
            st0 = _sha256rnds2(st0, st1, msg)
            msg1 = _sha256msg1(msg1, msg2)
            # Rondas 44-47
            msg = _vec_add32(msg3, _kvec256(ktab, 44))
            st1 = _sha256rnds2(st1, st0, msg)
            tmp = _alignr4(msg3, msg2)
            msg0 = _vec_add32(msg0, tmp)
            msg0 = _sha256msg2(msg0, msg3)
            msg = _shuf0e(msg)
            st0 = _sha256rnds2(st0, st1, msg)
            msg2 = _sha256msg1(msg2, msg3)
            # Rondas 48-51
            msg = _vec_add32(msg0, _kvec256(ktab, 48))
            st1 = _sha256rnds2(st1, st0, msg)
            tmp = _alignr4(msg0, msg3)
            msg1 = _vec_add32(msg1, tmp)
            msg1 = _sha256msg2(msg1, msg0)
            msg = _shuf0e(msg)
            st0 = _sha256rnds2(st0, st1, msg)
            msg3 = _sha256msg1(msg3, msg0)
            # Rondas 52-55
            msg = _vec_add32(msg1, _kvec256(ktab, 52))
            st1 = _sha256rnds2(st1, st0, msg)
            tmp = _alignr4(msg1, msg0)
            msg2 = _vec_add32(msg2, tmp)
            msg2 = _sha256msg2(msg2, msg1)
            msg = _shuf0e(msg)
            st0 = _sha256rnds2(st0, st1, msg)
            # Rondas 56-59
            msg = _vec_add32(msg2, _kvec256(ktab, 56))
            st1 = _sha256rnds2(st1, st0, msg)
            tmp = _alignr4(msg2, msg1)
            msg3 = _vec_add32(msg3, tmp)
            msg3 = _sha256msg2(msg3, msg2)
            msg = _shuf0e(msg)
            st0 = _sha256rnds2(st0, st1, msg)
            # Rondas 60-63
            msg = _vec_add32(msg3, _kvec256(ktab, 60))
            st1 = _sha256rnds2(st1, st0, msg)
            msg = _shuf0e(msg)
            st0 = _sha256rnds2(st0, st1, msg)

            st0 = _vec_add32(st0, abef_save)
            st1 = _vec_add32(st1, cdgh_save)
            base += 64

        tmp = _shuf_1b(st0)
        st1 = _shuf_b1(st1)
        st0 = _blend_f0(tmp, st1)
        st1 = _alignr8(st1, tmp)
        for i in range(4):
            state[i] = st0[i]
            state[4 + i] = st1[i]
    else:
        _sha256_compress_soft(state, data, offset, nblocks)


def _sha256_compress(
    plan: ShaPlan,
    mut state: Array[UInt32, 8],
    data: ImmPointer[UInt8, _],
    offset: Int,
    nblocks: Int,
):
    if plan.path == ShaPath.sha_ni:
        comptime if SHA_NI_COMPILED:
            _sha256_compress_hw(state, data, offset, nblocks)
            return
    _sha256_compress_soft(state, data, offset, nblocks)


# ---------------------------------------------------------------------------
# SHA-512 / SHA-384 software
# ---------------------------------------------------------------------------
@fieldwise_init
struct _St512(Copyable, Movable, ImplicitlyCopyable):
    var a: UInt64
    var b: UInt64
    var c: UInt64
    var d: UInt64
    var e: UInt64
    var f: UInt64
    var g: UInt64
    var h: UInt64


@inline(.always)
def _sha512_round(st: _St512, k: UInt64, wv: UInt64) -> _St512:
    var t1 = (
        st.h + _big_s1_512(st.e) + _ch64(st.e, st.f, st.g) + k + wv
    )
    var t2 = _big_s0_512(st.a) + _maj64(st.a, st.b, st.c)
    return _St512(
        a=t1 + t2,
        b=st.a,
        c=st.b,
        d=st.c,
        e=st.d + t1,
        f=st.e,
        g=st.f,
        h=st.g,
    )


def _sha512_compress_soft(
    mut state: Array[UInt64, 8],
    data: ImmPointer[UInt8, _],
    offset: Int,
    nblocks: Int,
):
    ref ktab = global_constant[SHA512_K]()
    var blk = offset
    for _ in range(nblocks):
        var w = Array[UInt64, 16](fill=UInt64(0))
        for i in range(16):
            w[i] = _load64_be(data, blk + 8 * i)
        var st = _St512(
            a=state[0],
            b=state[1],
            c=state[2],
            d=state[3],
            e=state[4],
            f=state[5],
            g=state[6],
            h=state[7],
        )
        for i in range(16):
            st = _sha512_round(st, ktab[i], w[i])
        for i in range(16, 80):
            var j = i & 15
            w[j] = (
                w[j]
                + _s0_512(w[(j + 1) & 15])
                + w[(j + 9) & 15]
                + _s1_512(w[(j + 14) & 15])
            )
            st = _sha512_round(st, ktab[i], w[j])
        state[0] = state[0] + st.a
        state[1] = state[1] + st.b
        state[2] = state[2] + st.c
        state[3] = state[3] + st.d
        state[4] = state[4] + st.e
        state[5] = state[5] + st.f
        state[6] = state[6] + st.g
        state[7] = state[7] + st.h
        blk += 128


# ---------------------------------------------------------------------------
# Contextos de streaming y funciones one-shot
# ---------------------------------------------------------------------------
@fieldwise_init
struct Sha256(Copyable, Movable):
    """Hash SHA-256 incremental (FIPS 180-4)."""

    var state: Array[UInt32, 8]
    var buf: Array[UInt8, 64]
    var buf_len: Int
    var total: UInt64

    @staticmethod
    def init() -> Sha256:
        var st = Array[UInt32, 8](fill=UInt32(0))
        st[0] = UInt32(0x6A09E667)
        st[1] = UInt32(0xBB67AE85)
        st[2] = UInt32(0x3C6EF372)
        st[3] = UInt32(0xA54FF53A)
        st[4] = UInt32(0x510E527F)
        st[5] = UInt32(0x9B05688C)
        st[6] = UInt32(0x1F83D9AB)
        st[7] = UInt32(0x5BE0CD19)
        return Sha256(
            state=st^,
            buf=Array[UInt8, 64](fill=UInt8(0)),
            buf_len=0,
            total=UInt64(0),
        )

    def update(
        mut self,
        plan: ShaPlan,
        src: ImmPointer[UInt8, _],
        n: Int,
    ):
        guard n > 0 else:
            return
        self.total = self.total + UInt64(n)
        var i = 0
        if self.buf_len > 0:
            var take = min(64 - self.buf_len, n)
            for k in range(take):
                self.buf[self.buf_len + k] = src.unsafe_load(i + k)
            self.buf_len += take
            i += take
            if self.buf_len == 64:
                _sha256_compress(
                    plan, self.state, self.buf.unsafe_ptr(), 0, 1
                )
                self.buf_len = 0
        var nblocks = (n - i) // 64
        if nblocks > 0:
            _sha256_compress(plan, self.state, src, i, nblocks)
            i += nblocks * 64
        while i < n:
            self.buf[self.buf_len] = src.unsafe_load(i)
            self.buf_len += 1
            i += 1

    def finish(mut self, plan: ShaPlan, dst: MutPointer[UInt8, _]):
        self.buf[self.buf_len] = UInt8(0x80)
        self.buf_len += 1
        if self.buf_len > 56:
            for k in range(self.buf_len, 64):
                self.buf[k] = UInt8(0)
            _sha256_compress(plan, self.state, self.buf.unsafe_ptr(), 0, 1)
            self.buf_len = 0
        for k in range(self.buf_len, 56):
            self.buf[k] = UInt8(0)
        var bits = self.total << UInt64(3)
        for k in range(8):
            self.buf[56 + k] = UInt8(
                (bits >> UInt64(8 * (7 - k))) & UInt64(0xFF)
            )
        _sha256_compress(plan, self.state, self.buf.unsafe_ptr(), 0, 1)
        for i in range(8):
            _store32_be(dst, 4 * i, self.state[i])


def sha256(
    plan: ShaPlan,
    src: ImmPointer[UInt8, _],
    n: Int,
    dst: MutPointer[UInt8, _],
):
    """Calcula SHA-256 de `n` bytes y escribe 32 bytes en `dst`."""
    var ctx = Sha256.init()
    ctx.update(plan, src, n)
    ctx.finish(plan, dst)


@fieldwise_init
struct Sha512(Copyable, Movable):
    """Hash SHA-512 o SHA-384 incremental (FIPS 180-4)."""

    var state: Array[UInt64, 8]
    var buf: Array[UInt8, 128]
    var buf_len: Int
    var total: UInt64
    var out_bytes: Int

    @staticmethod
    def init() -> Sha512:
        var st = Array[UInt64, 8](fill=UInt64(0))
        st[0] = UInt64(0x6A09E667F3BCC908)
        st[1] = UInt64(0xBB67AE8584CAA73B)
        st[2] = UInt64(0x3C6EF372FE94F82B)
        st[3] = UInt64(0xA54FF53A5F1D36F1)
        st[4] = UInt64(0x510E527FADE682D1)
        st[5] = UInt64(0x9B05688C2B3E6C1F)
        st[6] = UInt64(0x1F83D9ABFB41BD6B)
        st[7] = UInt64(0x5BE0CD19137E2179)
        return Sha512(
            state=st^,
            buf=Array[UInt8, 128](fill=UInt8(0)),
            buf_len=0,
            total=UInt64(0),
            out_bytes=64,
        )

    @staticmethod
    def init_384() -> Sha512:
        var st = Array[UInt64, 8](fill=UInt64(0))
        st[0] = UInt64(0xCBBB9D5DC1059ED8)
        st[1] = UInt64(0x629A292A367CD507)
        st[2] = UInt64(0x9159015A3070DD17)
        st[3] = UInt64(0x152FECD8F70E5939)
        st[4] = UInt64(0x67332667FFC00B31)
        st[5] = UInt64(0x8EB44A8768581511)
        st[6] = UInt64(0xDB0C2E0D64F98FA7)
        st[7] = UInt64(0x47B5481DBEFA4FA4)
        return Sha512(
            state=st^,
            buf=Array[UInt8, 128](fill=UInt8(0)),
            buf_len=0,
            total=UInt64(0),
            out_bytes=48,
        )

    def update(
        mut self,
        src: ImmPointer[UInt8, _],
        n: Int,
    ):
        guard n > 0 else:
            return
        self.total = self.total + UInt64(n)
        var i = 0
        if self.buf_len > 0:
            var take = min(128 - self.buf_len, n)
            for k in range(take):
                self.buf[self.buf_len + k] = src.unsafe_load(i + k)
            self.buf_len += take
            i += take
            if self.buf_len == 128:
                _sha512_compress_soft(
                    self.state, self.buf.unsafe_ptr(), 0, 1
                )
                self.buf_len = 0
        var nblocks = (n - i) // 128
        if nblocks > 0:
            _sha512_compress_soft(self.state, src, i, nblocks)
            i += nblocks * 128
        while i < n:
            self.buf[self.buf_len] = src.unsafe_load(i)
            self.buf_len += 1
            i += 1

    def finish(mut self, dst: MutPointer[UInt8, _]):
        self.buf[self.buf_len] = UInt8(0x80)
        self.buf_len += 1
        if self.buf_len > 112:
            for k in range(self.buf_len, 128):
                self.buf[k] = UInt8(0)
            _sha512_compress_soft(self.state, self.buf.unsafe_ptr(), 0, 1)
            self.buf_len = 0
        for k in range(self.buf_len, 112):
            self.buf[k] = UInt8(0)
        # Longitud de 128 bits en bits: parte alta = total >> 61, baja = total << 3.
        var hi = self.total >> UInt64(61)
        var lo = self.total << UInt64(3)
        for k in range(8):
            self.buf[112 + k] = UInt8(
                (hi >> UInt64(8 * (7 - k))) & UInt64(0xFF)
            )
            self.buf[120 + k] = UInt8(
                (lo >> UInt64(8 * (7 - k))) & UInt64(0xFF)
            )
        _sha512_compress_soft(self.state, self.buf.unsafe_ptr(), 0, 1)
        var words = self.out_bytes // 8
        for i in range(words):
            _store64_be(dst, 8 * i, self.state[i])


def sha512(
    src: ImmPointer[UInt8, _],
    n: Int,
    dst: MutPointer[UInt8, _],
):
    """Calcula SHA-512 de `n` bytes y escribe 64 bytes en `dst`."""
    var ctx = Sha512.init()
    ctx.update(src, n)
    ctx.finish(dst)


def sha384(
    src: ImmPointer[UInt8, _],
    n: Int,
    dst: MutPointer[UInt8, _],
):
    """Calcula SHA-384 de `n` bytes y escribe 48 bytes en `dst`."""
    var ctx = Sha512.init_384()
    ctx.update(src, n)
    ctx.finish(dst)


# ---------------------------------------------------------------------------
# HMAC (RFC 2104)
# ---------------------------------------------------------------------------
def hmac_sha256(
    plan: ShaPlan,
    key: ImmPointer[UInt8, _],
    key_len: Int,
    msg: ImmPointer[UInt8, _],
    msg_len: Int,
    dst: MutPointer[UInt8, _],
):
    """HMAC-SHA256; escribe 32 bytes en `dst`."""
    var block = Array[UInt8, 64](fill=UInt8(0))
    if key_len > 64:
        var kh = Array[UInt8, 32](fill=UInt8(0))
        sha256(plan, key, key_len, kh.unsafe_ptr())
        for i in range(32):
            block[i] = kh[i]
    else:
        for i in range(key_len):
            block[i] = key.unsafe_load(i)
    var ipad = Array[UInt8, 64](fill=UInt8(0))
    var opad = Array[UInt8, 64](fill=UInt8(0))
    for i in range(64):
        ipad[i] = block[i] ^ UInt8(0x36)
        opad[i] = block[i] ^ UInt8(0x5C)
    var inner = Sha256.init()
    inner.update(plan, ipad.unsafe_ptr(), 64)
    inner.update(plan, msg, msg_len)
    var ih = Array[UInt8, 32](fill=UInt8(0))
    inner.finish(plan, ih.unsafe_ptr())
    var outer = Sha256.init()
    outer.update(plan, opad.unsafe_ptr(), 64)
    outer.update(plan, ih.unsafe_ptr(), 32)
    outer.finish(plan, dst)


def hmac_sha512(
    key: ImmPointer[UInt8, _],
    key_len: Int,
    msg: ImmPointer[UInt8, _],
    msg_len: Int,
    dst: MutPointer[UInt8, _],
):
    """HMAC-SHA512; escribe 64 bytes en `dst`."""
    var block = Array[UInt8, 128](fill=UInt8(0))
    if key_len > 128:
        var kh = Array[UInt8, 64](fill=UInt8(0))
        sha512(key, key_len, kh.unsafe_ptr())
        for i in range(64):
            block[i] = kh[i]
    else:
        for i in range(key_len):
            block[i] = key.unsafe_load(i)
    var ipad = Array[UInt8, 128](fill=UInt8(0))
    var opad = Array[UInt8, 128](fill=UInt8(0))
    for i in range(128):
        ipad[i] = block[i] ^ UInt8(0x36)
        opad[i] = block[i] ^ UInt8(0x5C)
    var inner = Sha512.init()
    inner.update(ipad.unsafe_ptr(), 128)
    inner.update(msg, msg_len)
    var ih = Array[UInt8, 64](fill=UInt8(0))
    inner.finish(ih.unsafe_ptr())
    var outer = Sha512.init()
    outer.update(opad.unsafe_ptr(), 128)
    outer.update(ih.unsafe_ptr(), 64)
    outer.finish(dst)
