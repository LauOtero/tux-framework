"""Aceleración AES por hardware multiplataforma (x86, ARM64, RISC-V).

Cada backend se aísla con una compuerta de compilación (`comptime if`) para
que el binario contenga solo las instrucciones presentes en el objetivo:

- **x86_64**: AES-NI (`aesenc`/`aesenclast`/`aesdec`/`aesdeclast`/`aesimc`)
  cuando el objetivo incluye SSE4.1+AVX (todas las CPU con AVX/AVX2 disponen
  de AES-NI). Los intrínsecos `llvm.x86.aesni.*` se materializan solo si la
  característica está habilitada; los builds genéricos (`--target-cpu=x86-64`)
  eliminan la ruta y usan software.
- **ARM64**: extensiones criptográficas (`aese`/`aesd`/`aesmc`/`aesimc`)
  mediante `llvm.aarch64.crypto.*`. La selección en runtime la decide
  `CapabilitySet.AES_HW` a partir de `Features: aes` en `/proc/cpuinfo` (o
  siempre en Apple Silicon).
- **RISC-V 64**: Zkne/Zknd (`aes64es`/`aes64esm`/`aes64ds`/`aes64im`) con
  compuerta `CompilationTarget.has_riscv_extension["zkne"/"zknd"]()`.

La clave expandida (`AesKey.words`) se empaqueta en halos de 64 bits del mismo
modo en las tres arquitecturas: `lo = w0 | w1<<32`, `hi = w2 | w3<<32`.

Secuencias verificadas contra FIPS-197 y vectores NIST:
- x86: equivalente inversa directa con `aesimc` sobre claves de ronda medias.
- ARM: `aese` = SR(SB(x^k)), `aesmc` = MC; descifrado con `aesd(x,0) ^ k`
  (clave fuera del InvSB) e `aesimc` tras cada ronda.
- RISC-V: `aes64esm/es` de forma simétrica; descifrado con `aes64im` sobre el
  estado, `aes64ds` y claves de ronda en orden inverso.

Todas estas instrucciones tienen latencia independiente del dato (requisito
Zkt/AES-NI), por lo que no introducen canales laterales temporales.
"""

from std.collections import Array
from std.memory import ImmPointer, MutPointer
from std.sys.info import CompilationTarget
from std.sys.intrinsics import llvm_intrinsic

from tux_framework.crypto.params import AES_MAX_WORDS, AesKey
from tux_framework.sys.hwcaps import VAES_COMPILED

comptime IS_X86 = CompilationTarget.is_x86()
comptime IS_ARM = CompilationTarget.is_arm()
comptime IS_RISCV = CompilationTarget.is_riscv()

comptime X86_AES_COMPILED = (
    IS_X86 and CompilationTarget.has_sse4() and CompilationTarget.has_avx()
)
comptime ARM_AES_COMPILED = IS_ARM
comptime RISCV_AES_COMPILED = (
    IS_RISCV
    and CompilationTarget.has_riscv_extension["zkne"]()
    and CompilationTarget.has_riscv_extension["zknd"]()
)
comptime AES_HW_COMPILED = (
    X86_AES_COMPILED or ARM_AES_COMPILED or RISCV_AES_COMPILED
)


@inline(.always)
def aes_hw_compiled() -> Bool:
    """Indica si el binario contiene alguna ruta AES hardware."""
    return AES_HW_COMPILED


# ---------------------------------------------------------------------------
# Utilidades de carga/almacenamiento little-endian y empaquetado de claves
# ---------------------------------------------------------------------------
@inline(.always)
def _load64_le(src: ImmPointer[UInt8, _], i: Int) -> UInt64:
    var s = src.unsafe_load[width=8, alignment=1](i)
    return (
        UInt64(s[0])
        | (UInt64(s[1]) << UInt64(8))
        | (UInt64(s[2]) << UInt64(16))
        | (UInt64(s[3]) << UInt64(24))
        | (UInt64(s[4]) << UInt64(32))
        | (UInt64(s[5]) << UInt64(40))
        | (UInt64(s[6]) << UInt64(48))
        | (UInt64(s[7]) << UInt64(56))
    )


@inline(.always)
def _store64_le(dst: MutPointer[UInt8, _], i: Int, v: UInt64):
    comptime for k in range(8):
        dst.unsafe_store(i + k, UInt8((v >> UInt64(8 * k)) & UInt64(0xFF)))


@inline(.always)
def _rk_lo(key: AesKey, r: Int) -> UInt64:
    return UInt64(key.words[4 * r]) | (
        UInt64(key.words[4 * r + 1]) << UInt64(32)
    )


@inline(.always)
def _rk_hi(key: AesKey, r: Int) -> UInt64:
    return UInt64(key.words[4 * r + 2]) | (
        UInt64(key.words[4 * r + 3]) << UInt64(32)
    )


# ---------------------------------------------------------------------------
# x86_64 AES-NI
# ---------------------------------------------------------------------------
@inline(.always)
def _x86_aesenc(
    s: SIMD[DType.uint64, 2], k: SIMD[DType.uint64, 2]
) -> SIMD[DType.uint64, 2]:
    comptime if X86_AES_COMPILED:
        return llvm_intrinsic[
            "llvm.x86.aesni.aesenc",
            SIMD[DType.uint64, 2],
            SIMD[DType.uint64, 2],
            SIMD[DType.uint64, 2],
        ](s, k)
    else:
        return s


@inline(.always)
def _x86_aesenclast(
    s: SIMD[DType.uint64, 2], k: SIMD[DType.uint64, 2]
) -> SIMD[DType.uint64, 2]:
    comptime if X86_AES_COMPILED:
        return llvm_intrinsic[
            "llvm.x86.aesni.aesenclast",
            SIMD[DType.uint64, 2],
            SIMD[DType.uint64, 2],
            SIMD[DType.uint64, 2],
        ](s, k)
    else:
        return s


@inline(.always)
def _x86_aesdec(
    s: SIMD[DType.uint64, 2], k: SIMD[DType.uint64, 2]
) -> SIMD[DType.uint64, 2]:
    comptime if X86_AES_COMPILED:
        return llvm_intrinsic[
            "llvm.x86.aesni.aesdec",
            SIMD[DType.uint64, 2],
            SIMD[DType.uint64, 2],
            SIMD[DType.uint64, 2],
        ](s, k)
    else:
        return s


@inline(.always)
def _x86_aesdeclast(
    s: SIMD[DType.uint64, 2], k: SIMD[DType.uint64, 2]
) -> SIMD[DType.uint64, 2]:
    comptime if X86_AES_COMPILED:
        return llvm_intrinsic[
            "llvm.x86.aesni.aesdeclast",
            SIMD[DType.uint64, 2],
            SIMD[DType.uint64, 2],
            SIMD[DType.uint64, 2],
        ](s, k)
    else:
        return s


@inline(.always)
def _x86_aesimc(s: SIMD[DType.uint64, 2]) -> SIMD[DType.uint64, 2]:
    comptime if X86_AES_COMPILED:
        return llvm_intrinsic[
            "llvm.x86.aesni.aesimc",
            SIMD[DType.uint64, 2],
            SIMD[DType.uint64, 2],
        ](s)
    else:
        return s


@inline(.always)
def _x86_rk(key: AesKey, r: Int) -> SIMD[DType.uint64, 2]:
    return SIMD[DType.uint64, 2](_rk_lo(key, r), _rk_hi(key, r))


@inline(.always)
def _x86_encrypt_block(
    key: AesKey,
    src: ImmPointer[UInt8, _],
    dst: MutPointer[UInt8, _],
    bi: Int,
):
    var s = SIMD[DType.uint64, 2](_load64_le(src, bi), _load64_le(src, bi + 8))
    s = s ^ _x86_rk(key, 0)
    for r in range(1, key.rounds):
        s = _x86_aesenc(s, _x86_rk(key, r))
    s = _x86_aesenclast(s, _x86_rk(key, key.rounds))
    _store64_le(dst, bi, s[0])
    _store64_le(dst, bi + 8, s[1])


@inline(.always)
def _x86_decrypt_block(
    key: AesKey,
    src: ImmPointer[UInt8, _],
    dst: MutPointer[UInt8, _],
    bi: Int,
):
    var s = SIMD[DType.uint64, 2](_load64_le(src, bi), _load64_le(src, bi + 8))
    s = s ^ _x86_rk(key, key.rounds)
    for m in range(key.rounds - 1):
        var r = key.rounds - 1 - m
        s = _x86_aesdec(s, _x86_aesimc(_x86_rk(key, r)))
    s = _x86_aesdeclast(s, _x86_rk(key, 0))
    _store64_le(dst, bi, s[0])
    _store64_le(dst, bi + 8, s[1])


# ---------------------------------------------------------------------------
# x86_64 VAES (AES vectorial de 256 bits: dos bloques por instrucción)
# ---------------------------------------------------------------------------
@inline(.always)
def _load_u64x2(
    src: ImmPointer[UInt8, _], bi: Int
) -> SIMD[DType.uint64, 2]:
    return SIMD[DType.uint64, 2](_load64_le(src, bi), _load64_le(src, bi + 8))


@inline(.always)
def _store_u64x2(dst: MutPointer[UInt8, _], bi: Int, v: SIMD[DType.uint64, 2]):
    _store64_le(dst, bi, v[0])
    _store64_le(dst, bi + 8, v[1])


@inline(.always)
def _load_u64x4(
    src: ImmPointer[UInt8, _], bi: Int
) -> SIMD[DType.uint64, 4]:
    return SIMD[DType.uint64, 4](
        _load64_le(src, bi),
        _load64_le(src, bi + 8),
        _load64_le(src, bi + 16),
        _load64_le(src, bi + 24),
    )


@inline(.always)
def _store_u64x4(dst: MutPointer[UInt8, _], bi: Int, v: SIMD[DType.uint64, 4]):
    _store64_le(dst, bi, v[0])
    _store64_le(dst, bi + 8, v[1])
    _store64_le(dst, bi + 16, v[2])
    _store64_le(dst, bi + 24, v[3])


@inline(.always)
def _x86_rk_256(key: AesKey, r: Int) -> SIMD[DType.uint64, 4]:
    """Clave de ronda duplicada en los dos carriles de 128 bits."""
    var lo = _rk_lo(key, r)
    var hi = _rk_hi(key, r)
    return SIMD[DType.uint64, 4](lo, hi, lo, hi)


@inline(.always)
def _x86_rk_256_invmc(key: AesKey, r: Int) -> SIMD[DType.uint64, 4]:
    """Clave de ronda con InvMixColumns aplicado (para VAESDEC)."""
    var im = _x86_aesimc(_x86_rk(key, r))
    return SIMD[DType.uint64, 4](im[0], im[1], im[0], im[1])


@inline(.always)
def _x86_aesenc_256(
    s: SIMD[DType.uint64, 4], k: SIMD[DType.uint64, 4]
) -> SIMD[DType.uint64, 4]:
    comptime if VAES_COMPILED:
        return llvm_intrinsic[
            "llvm.x86.aesni.aesenc.256",
            SIMD[DType.uint64, 4],
            SIMD[DType.uint64, 4],
            SIMD[DType.uint64, 4],
        ](s, k)
    else:
        return s


@inline(.always)
def _x86_aesenclast_256(
    s: SIMD[DType.uint64, 4], k: SIMD[DType.uint64, 4]
) -> SIMD[DType.uint64, 4]:
    comptime if VAES_COMPILED:
        return llvm_intrinsic[
            "llvm.x86.aesni.aesenclast.256",
            SIMD[DType.uint64, 4],
            SIMD[DType.uint64, 4],
            SIMD[DType.uint64, 4],
        ](s, k)
    else:
        return s


@inline(.always)
def _x86_aesdec_256(
    s: SIMD[DType.uint64, 4], k: SIMD[DType.uint64, 4]
) -> SIMD[DType.uint64, 4]:
    comptime if VAES_COMPILED:
        return llvm_intrinsic[
            "llvm.x86.aesni.aesdec.256",
            SIMD[DType.uint64, 4],
            SIMD[DType.uint64, 4],
            SIMD[DType.uint64, 4],
        ](s, k)
    else:
        return s


@inline(.always)
def _x86_aesdeclast_256(
    s: SIMD[DType.uint64, 4], k: SIMD[DType.uint64, 4]
) -> SIMD[DType.uint64, 4]:
    comptime if VAES_COMPILED:
        return llvm_intrinsic[
            "llvm.x86.aesni.aesdeclast.256",
            SIMD[DType.uint64, 4],
            SIMD[DType.uint64, 4],
            SIMD[DType.uint64, 4],
        ](s, k)
    else:
        return s


@inline(.always)
def _x86_encrypt_two_blocks(
    key: AesKey,
    src: ImmPointer[UInt8, _],
    dst: MutPointer[UInt8, _],
    bi: Int,
):
    """Cifra dos bloques contiguos con VAES de 256 bits."""
    comptime if VAES_COMPILED:
        var s = _load_u64x4(src, bi)
        s = s ^ _x86_rk_256(key, 0)
        for r in range(1, key.rounds):
            s = _x86_aesenc_256(s, _x86_rk_256(key, r))
        s = _x86_aesenclast_256(s, _x86_rk_256(key, key.rounds))
        _store_u64x4(dst, bi, s)
    else:
        _x86_encrypt_block(key, src, dst, bi)


@inline(.always)
def _x86_decrypt_two_blocks(
    key: AesKey,
    src: ImmPointer[UInt8, _],
    dst: MutPointer[UInt8, _],
    bi: Int,
):
    """Descifra dos bloques contiguos con VAES de 256 bits."""
    comptime if VAES_COMPILED:
        var s = _load_u64x4(src, bi)
        s = s ^ _x86_rk_256(key, key.rounds)
        for m in range(key.rounds - 1):
            var r = key.rounds - 1 - m
            s = _x86_aesdec_256(s, _x86_rk_256_invmc(key, r))
        s = _x86_aesdeclast_256(s, _x86_rk_256(key, 0))
        _store_u64x4(dst, bi, s)
    else:
        _x86_decrypt_block(key, src, dst, bi)


# ---------------------------------------------------------------------------
# x86_64 AES-NI/VAES multipropósito (varios bloques en vuelo)
# ---------------------------------------------------------------------------
@inline(.always)
def _x86_encrypt_four_blocks(
    key: AesKey,
    src: ImmPointer[UInt8, _],
    dst: MutPointer[UInt8, _],
    bi: Int,
):
    """Cifra cuatro bloques intercalados con AES-NI, reutilizando cada clave."""
    var s0 = _load_u64x2(src, bi)
    var s1 = _load_u64x2(src, bi + 16)
    var s2 = _load_u64x2(src, bi + 32)
    var s3 = _load_u64x2(src, bi + 48)
    var k0 = _x86_rk(key, 0)
    s0 = s0 ^ k0
    s1 = s1 ^ k0
    s2 = s2 ^ k0
    s3 = s3 ^ k0
    for r in range(1, key.rounds):
        var kr = _x86_rk(key, r)
        s0 = _x86_aesenc(s0, kr)
        s1 = _x86_aesenc(s1, kr)
        s2 = _x86_aesenc(s2, kr)
        s3 = _x86_aesenc(s3, kr)
    var kl = _x86_rk(key, key.rounds)
    s0 = _x86_aesenclast(s0, kl)
    s1 = _x86_aesenclast(s1, kl)
    s2 = _x86_aesenclast(s2, kl)
    s3 = _x86_aesenclast(s3, kl)
    _store_u64x2(dst, bi, s0)
    _store_u64x2(dst, bi + 16, s1)
    _store_u64x2(dst, bi + 32, s2)
    _store_u64x2(dst, bi + 48, s3)


@inline(.always)
def _x86_decrypt_four_blocks(
    key: AesKey,
    src: ImmPointer[UInt8, _],
    dst: MutPointer[UInt8, _],
    bi: Int,
):
    """Descifra cuatro bloques intercalados con AES-NI (claves inversas)."""
    var s0 = _load_u64x2(src, bi)
    var s1 = _load_u64x2(src, bi + 16)
    var s2 = _load_u64x2(src, bi + 32)
    var s3 = _load_u64x2(src, bi + 48)
    var k0 = _x86_rk(key, key.rounds)
    s0 = s0 ^ k0
    s1 = s1 ^ k0
    s2 = s2 ^ k0
    s3 = s3 ^ k0
    for m in range(key.rounds - 1):
        var r = key.rounds - 1 - m
        var ki = _x86_aesimc(_x86_rk(key, r))
        s0 = _x86_aesdec(s0, ki)
        s1 = _x86_aesdec(s1, ki)
        s2 = _x86_aesdec(s2, ki)
        s3 = _x86_aesdec(s3, ki)
    var kf = _x86_rk(key, 0)
    s0 = _x86_aesdeclast(s0, kf)
    s1 = _x86_aesdeclast(s1, kf)
    s2 = _x86_aesdeclast(s2, kf)
    s3 = _x86_aesdeclast(s3, kf)
    _store_u64x2(dst, bi, s0)
    _store_u64x2(dst, bi + 16, s1)
    _store_u64x2(dst, bi + 32, s2)
    _store_u64x2(dst, bi + 48, s3)


@inline(.always)
def _x86_encrypt_eight_blocks(
    key: AesKey,
    src: ImmPointer[UInt8, _],
    dst: MutPointer[UInt8, _],
    bi: Int,
):
    """Cifra ocho bloques con cuatro cadenas VAES de 256 bits."""
    comptime if VAES_COMPILED:
        var s0 = _load_u64x4(src, bi)
        var s1 = _load_u64x4(src, bi + 32)
        var s2 = _load_u64x4(src, bi + 64)
        var s3 = _load_u64x4(src, bi + 96)
        var k0 = _x86_rk_256(key, 0)
        s0 = s0 ^ k0
        s1 = s1 ^ k0
        s2 = s2 ^ k0
        s3 = s3 ^ k0
        for r in range(1, key.rounds):
            var kr = _x86_rk_256(key, r)
            s0 = _x86_aesenc_256(s0, kr)
            s1 = _x86_aesenc_256(s1, kr)
            s2 = _x86_aesenc_256(s2, kr)
            s3 = _x86_aesenc_256(s3, kr)
        var kl = _x86_rk_256(key, key.rounds)
        s0 = _x86_aesenclast_256(s0, kl)
        s1 = _x86_aesenclast_256(s1, kl)
        s2 = _x86_aesenclast_256(s2, kl)
        s3 = _x86_aesenclast_256(s3, kl)
        _store_u64x4(dst, bi, s0)
        _store_u64x4(dst, bi + 32, s1)
        _store_u64x4(dst, bi + 64, s2)
        _store_u64x4(dst, bi + 96, s3)


@inline(.always)
def _x86_decrypt_eight_blocks(
    key: AesKey,
    src: ImmPointer[UInt8, _],
    dst: MutPointer[UInt8, _],
    bi: Int,
):
    """Descifra ocho bloques con cuatro cadenas VAES de 256 bits."""
    comptime if VAES_COMPILED:
        var s0 = _load_u64x4(src, bi)
        var s1 = _load_u64x4(src, bi + 32)
        var s2 = _load_u64x4(src, bi + 64)
        var s3 = _load_u64x4(src, bi + 96)
        var k0 = _x86_rk_256(key, key.rounds)
        s0 = s0 ^ k0
        s1 = s1 ^ k0
        s2 = s2 ^ k0
        s3 = s3 ^ k0
        for m in range(key.rounds - 1):
            var r = key.rounds - 1 - m
            var ki = _x86_rk_256_invmc(key, r)
            s0 = _x86_aesdec_256(s0, ki)
            s1 = _x86_aesdec_256(s1, ki)
            s2 = _x86_aesdec_256(s2, ki)
            s3 = _x86_aesdec_256(s3, ki)
        var kf = _x86_rk_256(key, 0)
        s0 = _x86_aesdeclast_256(s0, kf)
        s1 = _x86_aesdeclast_256(s1, kf)
        s2 = _x86_aesdeclast_256(s2, kf)
        s3 = _x86_aesdeclast_256(s3, kf)
        _store_u64x4(dst, bi, s0)
        _store_u64x4(dst, bi + 32, s1)
        _store_u64x4(dst, bi + 64, s2)
        _store_u64x4(dst, bi + 96, s3)


# ---------------------------------------------------------------------------
# ARM64 Cryptography Extensions
# ---------------------------------------------------------------------------
@inline(.always)
def _to_u8x16(v: SIMD[DType.uint64, 2]) -> SIMD[DType.uint8, 16]:
    return SIMD[DType.uint8, 16].from_bytes(v.as_bytes())


@inline(.always)
def _to_u64x2(v: SIMD[DType.uint8, 16]) -> SIMD[DType.uint64, 2]:
    return SIMD[DType.uint64, 2].from_bytes(v.as_bytes())


@inline(.always)
def _arm_aese(
    s: SIMD[DType.uint8, 16], k: SIMD[DType.uint8, 16]
) -> SIMD[DType.uint8, 16]:
    comptime if ARM_AES_COMPILED:
        return llvm_intrinsic[
            "llvm.aarch64.crypto.aese",
            SIMD[DType.uint8, 16],
            SIMD[DType.uint8, 16],
            SIMD[DType.uint8, 16],
        ](s, k)
    else:
        return s


@inline(.always)
def _arm_aesd(
    s: SIMD[DType.uint8, 16], k: SIMD[DType.uint8, 16]
) -> SIMD[DType.uint8, 16]:
    comptime if ARM_AES_COMPILED:
        return llvm_intrinsic[
            "llvm.aarch64.crypto.aesd",
            SIMD[DType.uint8, 16],
            SIMD[DType.uint8, 16],
            SIMD[DType.uint8, 16],
        ](s, k)
    else:
        return s


@inline(.always)
def _arm_aesmc(s: SIMD[DType.uint8, 16]) -> SIMD[DType.uint8, 16]:
    comptime if ARM_AES_COMPILED:
        return llvm_intrinsic[
            "llvm.aarch64.crypto.aesmc",
            SIMD[DType.uint8, 16],
            SIMD[DType.uint8, 16],
        ](s)
    else:
        return s


@inline(.always)
def _arm_aesimc(s: SIMD[DType.uint8, 16]) -> SIMD[DType.uint8, 16]:
    comptime if ARM_AES_COMPILED:
        return llvm_intrinsic[
            "llvm.aarch64.crypto.aesimc",
            SIMD[DType.uint8, 16],
            SIMD[DType.uint8, 16],
        ](s)
    else:
        return s


@inline(.always)
def _arm_rk(key: AesKey, r: Int) -> SIMD[DType.uint8, 16]:
    return _to_u8x16(_x86_rk(key, r))


def _arm_encrypt_block(
    key: AesKey,
    src: ImmPointer[UInt8, _],
    dst: MutPointer[UInt8, _],
    bi: Int,
):
    var s = _to_u8x16(
        SIMD[DType.uint64, 2](_load64_le(src, bi), _load64_le(src, bi + 8))
    )
    for r in range(key.rounds - 1):
        s = _arm_aesmc(_arm_aese(s, _arm_rk(key, r)))
    s = _arm_aese(s, _arm_rk(key, key.rounds - 1))
    s = s ^ _arm_rk(key, key.rounds)
    var v = _to_u64x2(s)
    _store64_le(dst, bi, v[0])
    _store64_le(dst, bi + 8, v[1])


def _arm_decrypt_block(
    key: AesKey,
    src: ImmPointer[UInt8, _],
    dst: MutPointer[UInt8, _],
    bi: Int,
):
    var zero = SIMD[DType.uint8, 16](0)
    var s = _to_u8x16(
        SIMD[DType.uint64, 2](_load64_le(src, bi), _load64_le(src, bi + 8))
    )
    s = s ^ _arm_rk(key, key.rounds)
    s = _arm_aesimc(_arm_aesd(s, zero) ^ _arm_rk(key, key.rounds - 1))
    for m in range(key.rounds - 2):
        var r = key.rounds - 2 - m
        s = _arm_aesimc(_arm_aesd(s, zero) ^ _arm_rk(key, r))
    s = _arm_aesd(s, zero) ^ _arm_rk(key, 0)
    var v = _to_u64x2(s)
    _store64_le(dst, bi, v[0])
    _store64_le(dst, bi + 8, v[1])


# ---------------------------------------------------------------------------
# RISC-V 64 Zkne/Zknd
# ---------------------------------------------------------------------------
@inline(.always)
def _rv_aes64es(rs1: UInt64, rs2: UInt64) -> UInt64:
    comptime if RISCV_AES_COMPILED:
        return llvm_intrinsic["llvm.riscv.aes64es", UInt64, UInt64, UInt64](
            rs1, rs2
        )
    else:
        return rs1


@inline(.always)
def _rv_aes64esm(rs1: UInt64, rs2: UInt64) -> UInt64:
    comptime if RISCV_AES_COMPILED:
        return llvm_intrinsic["llvm.riscv.aes64esm", UInt64, UInt64, UInt64](
            rs1, rs2
        )
    else:
        return rs1


@inline(.always)
def _rv_aes64ds(rs1: UInt64, rs2: UInt64) -> UInt64:
    comptime if RISCV_AES_COMPILED:
        return llvm_intrinsic["llvm.riscv.aes64ds", UInt64, UInt64, UInt64](
            rs1, rs2
        )
    else:
        return rs1


@inline(.always)
def _rv_aes64im(rs1: UInt64) -> UInt64:
    comptime if RISCV_AES_COMPILED:
        return llvm_intrinsic["llvm.riscv.aes64im", UInt64, UInt64](rs1)
    else:
        return rs1


def _rv_encrypt_block(
    key: AesKey,
    src: ImmPointer[UInt8, _],
    dst: MutPointer[UInt8, _],
    bi: Int,
):
    var s0 = _load64_le(src, bi)
    var s1 = _load64_le(src, bi + 8)
    s0 = s0 ^ _rk_lo(key, 0)
    s1 = s1 ^ _rk_hi(key, 0)
    for r in range(1, key.rounds):
        var t0 = _rv_aes64esm(s0, s1)
        var t1 = _rv_aes64esm(s1, s0)
        s0 = t0 ^ _rk_lo(key, r)
        s1 = t1 ^ _rk_hi(key, r)
    var t0 = _rv_aes64es(s0, s1)
    var t1 = _rv_aes64es(s1, s0)
    s0 = t0 ^ _rk_lo(key, key.rounds)
    s1 = t1 ^ _rk_hi(key, key.rounds)
    _store64_le(dst, bi, s0)
    _store64_le(dst, bi + 8, s1)


def _rv_decrypt_block(
    key: AesKey,
    src: ImmPointer[UInt8, _],
    dst: MutPointer[UInt8, _],
    bi: Int,
):
    var s0 = _load64_le(src, bi)
    var s1 = _load64_le(src, bi + 8)
    s0 = s0 ^ _rk_lo(key, key.rounds)
    s1 = s1 ^ _rk_hi(key, key.rounds)
    var t0 = _rv_aes64ds(s0, s1)
    var t1 = _rv_aes64ds(s1, s0)
    s0 = t0
    s1 = t1
    for m in range(key.rounds - 1):
        var r = key.rounds - 1 - m
        s0 = s0 ^ _rk_lo(key, r)
        s1 = s1 ^ _rk_hi(key, r)
        s0 = _rv_aes64im(s0)
        s1 = _rv_aes64im(s1)
        var u0 = _rv_aes64ds(s0, s1)
        var u1 = _rv_aes64ds(s1, s0)
        s0 = u0
        s1 = u1
    s0 = s0 ^ _rk_lo(key, 0)
    s1 = s1 ^ _rk_hi(key, 0)
    _store64_le(dst, bi, s0)
    _store64_le(dst, bi + 8, s1)


# ---------------------------------------------------------------------------
# Punto de entrada unificado (despacho en compilación)
# ---------------------------------------------------------------------------
@inline(.always)
def aes_encrypt_block_hw(
    key: AesKey,
    src: ImmPointer[UInt8, _],
    dst: MutPointer[UInt8, _],
    block_index: Int = 0,
):
    """Cifra un bloque por la ruta hardware disponible en el objetivo."""
    comptime if X86_AES_COMPILED:
        _x86_encrypt_block(key, src, dst, block_index)
    elif ARM_AES_COMPILED:
        _arm_encrypt_block(key, src, dst, block_index)
    elif RISCV_AES_COMPILED:
        _rv_encrypt_block(key, src, dst, block_index)
    else:
        pass


@inline(.always)
def aes_decrypt_block_hw(
    key: AesKey,
    src: ImmPointer[UInt8, _],
    dst: MutPointer[UInt8, _],
    block_index: Int = 0,
):
    """Descifra un bloque por la ruta hardware disponible en el objetivo."""
    comptime if X86_AES_COMPILED:
        _x86_decrypt_block(key, src, dst, block_index)
    elif ARM_AES_COMPILED:
        _arm_decrypt_block(key, src, dst, block_index)
    elif RISCV_AES_COMPILED:
        _rv_decrypt_block(key, src, dst, block_index)
    else:
        pass


@inline(.always)
def aes_encrypt_two_blocks_hw(
    key: AesKey,
    src: ImmPointer[UInt8, _],
    dst: MutPointer[UInt8, _],
    block_index: Int = 0,
):
    """Cifra dos bloques contiguos: VAES 256 si está compilado; si no, 2x1."""
    comptime if X86_AES_COMPILED and VAES_COMPILED:
        _x86_encrypt_two_blocks(key, src, dst, block_index)
    else:
        aes_encrypt_block_hw(key, src, dst, block_index)
        aes_encrypt_block_hw(key, src, dst, block_index + 16)


@inline(.always)
def aes_decrypt_two_blocks_hw(
    key: AesKey,
    src: ImmPointer[UInt8, _],
    dst: MutPointer[UInt8, _],
    block_index: Int = 0,
):
    """Descifra dos bloques contiguos: VAES 256 si está compilado; si no, 2x1."""
    comptime if X86_AES_COMPILED and VAES_COMPILED:
        _x86_decrypt_two_blocks(key, src, dst, block_index)
    else:
        aes_decrypt_block_hw(key, src, dst, block_index)
        aes_decrypt_block_hw(key, src, dst, block_index + 16)


@inline(.always)
def aes_encrypt_four_blocks_hw(
    key: AesKey,
    src: ImmPointer[UInt8, _],
    dst: MutPointer[UInt8, _],
    block_index: Int = 0,
):
    """Cifra cuatro bloques contiguos (AES-NI intercalado en x86)."""
    comptime if X86_AES_COMPILED:
        _x86_encrypt_four_blocks(key, src, dst, block_index)
    else:
        for b in range(4):
            aes_encrypt_block_hw(key, src, dst, block_index + 16 * b)


@inline(.always)
def aes_decrypt_four_blocks_hw(
    key: AesKey,
    src: ImmPointer[UInt8, _],
    dst: MutPointer[UInt8, _],
    block_index: Int = 0,
):
    """Descifra cuatro bloques contiguos (AES-NI intercalado en x86)."""
    comptime if X86_AES_COMPILED:
        _x86_decrypt_four_blocks(key, src, dst, block_index)
    else:
        for b in range(4):
            aes_decrypt_block_hw(key, src, dst, block_index + 16 * b)


@inline(.always)
def aes_encrypt_eight_blocks_hw(
    key: AesKey,
    src: ImmPointer[UInt8, _],
    dst: MutPointer[UInt8, _],
    block_index: Int = 0,
):
    """Cifra ocho bloques: VAES 256 si está compilado; si no, 8x1."""
    comptime if X86_AES_COMPILED and VAES_COMPILED:
        _x86_encrypt_eight_blocks(key, src, dst, block_index)
    else:
        for b in range(8):
            aes_encrypt_block_hw(key, src, dst, block_index + 16 * b)


@inline(.always)
def aes_decrypt_eight_blocks_hw(
    key: AesKey,
    src: ImmPointer[UInt8, _],
    dst: MutPointer[UInt8, _],
    block_index: Int = 0,
):
    """Descifra ocho bloques: VAES 256 si está compilado; si no, 8x1."""
    comptime if X86_AES_COMPILED and VAES_COMPILED:
        _x86_decrypt_eight_blocks(key, src, dst, block_index)
    else:
        for b in range(8):
            aes_decrypt_block_hw(key, src, dst, block_index + 16 * b)
