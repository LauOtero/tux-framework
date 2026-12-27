"""Motor criptográfico unificado: plan, despacho de bloque y modos AES.

`CryptoPlan.from_caps()` congela una única vez (en `Runtime.discover()`) la
ruta de ejecución: hardware nativo si el binario lo contiene y la CPU declara
`CapabilitySet.AES_HW`; en caso contrario, la ruta software de tiempo
constante. Esta doble compuerta (compilación + runtime) mantiene compatibilidad
binaria entre generaciones de procesadores: un mismo binario puede usar
AES-NI/ARM Crypto/Zkne en CPUs modernas y degradar a software en CPUs antiguas.

Modos implementados:
- ECB, CBC y CTR conforme a NIST SP 800-38A (sin relleno; la longitud debe
  ser múltiplo de 16 en ECB/CBC).
- GCM (cifrado autenticado) conforme a NIST SP 800-38D con GHASH acelerado
  por CLMUL/PMULL y comparación de etiqueta en tiempo constante.

No se realiza asignación dinámica: todos los estados intermedios son
`Array[UInt8, 16]` locales.
"""

from std.collections import Array
from std.memory import ImmPointer, MutPointer

from contracts.capabilities import CapabilitySet
from contracts.errors import HalError, HalErrorKind
from tux_framework.crypto.aes_hw import AES_HW_COMPILED
from tux_framework.crypto.aes_hw import (
    aes_decrypt_block_hw,
    aes_decrypt_eight_blocks_hw,
    aes_decrypt_four_blocks_hw,
    aes_decrypt_two_blocks_hw,
    aes_encrypt_block_hw,
    aes_encrypt_eight_blocks_hw,
    aes_encrypt_four_blocks_hw,
    aes_encrypt_two_blocks_hw,
)
from tux_framework.crypto.aes_hw import ARM_AES_COMPILED, RISCV_AES_COMPILED
from tux_framework.crypto.aes_hw import X86_AES_COMPILED
from tux_framework.sys.hwcaps import VAES_COMPILED
from tux_framework.crypto.aes_soft import aes_decrypt_block_soft
from tux_framework.crypto.aes_soft import aes_encrypt_block_soft
from tux_framework.crypto.aes_soft import aes_expand_key_array, aes_sbox_byte
from tux_framework.crypto.ghash import CLMUL_HW_COMPILED, GHash
from tux_framework.crypto.params import (
    AES_BLOCK_BYTES,
    AesKey,
    CipherAlg,
    GCM_TAG_BYTES,
)


enum CryptoPath(Equatable, ImplicitlyCopyable, Writable):
    """Ruta de ejecución elegida para AES."""

    case software
    case hardware


enum CryptoBackend(Equatable, ImplicitlyCopyable, Writable):
    """Backend concreto de la ruta hardware (diagnóstico)."""

    case soft
    case x86_aesni
    case x86_vaes
    case arm_crypto
    case riscv_zkne


@fieldwise_init
struct CryptoPlan(Copyable, ImplicitlyCopyable, Movable):
    """Plan criptográfico inmutable congelado a partir de capacidades."""

    var path: CryptoPath
    var backend: CryptoBackend
    var ghash_clmul: Bool

    @staticmethod
    def from_caps(caps: CapabilitySet) -> CryptoPlan:
        comptime if X86_AES_COMPILED:
            if caps.has(CapabilitySet.AES_HW):
                var gclmul = caps.has(CapabilitySet.PCLMUL)
                comptime if VAES_COMPILED:
                    if caps.has(CapabilitySet.VAES):
                        return CryptoPlan(
                            CryptoPath.hardware,
                            CryptoBackend.x86_vaes,
                            gclmul,
                        )
                return CryptoPlan(
                    CryptoPath.hardware,
                    CryptoBackend.x86_aesni,
                    gclmul,
                )
        comptime if ARM_AES_COMPILED:
            if caps.has(CapabilitySet.AES_HW):
                return CryptoPlan(
                    CryptoPath.hardware,
                    CryptoBackend.arm_crypto,
                    caps.has(CapabilitySet.PMULL),
                )
        comptime if RISCV_AES_COMPILED:
            if caps.has(CapabilitySet.AES_HW):
                return CryptoPlan(
                    CryptoPath.hardware, CryptoBackend.riscv_zkne, False
                )
        var gclmul = False
        comptime if CLMUL_HW_COMPILED:
            gclmul = caps.has(CapabilitySet.PCLMUL) or caps.has(
                CapabilitySet.PMULL
            )
        return CryptoPlan(CryptoPath.software, CryptoBackend.soft, gclmul)

    @staticmethod
    def software() -> CryptoPlan:
        """Fuerza la ruta software de tiempo constante."""
        return CryptoPlan(CryptoPath.software, CryptoBackend.soft, False)

    @staticmethod
    def hardware() -> CryptoPlan:
        """Fuerza la ruta hardware (el llamador garantiza soporte real)."""
        comptime if X86_AES_COMPILED:
            comptime if VAES_COMPILED:
                return CryptoPlan(
                    CryptoPath.hardware, CryptoBackend.x86_vaes, True
                )
            return CryptoPlan(
                CryptoPath.hardware, CryptoBackend.x86_aesni, True
            )
        comptime if ARM_AES_COMPILED:
            return CryptoPlan(
                CryptoPath.hardware, CryptoBackend.arm_crypto, True
            )
        comptime if RISCV_AES_COMPILED:
            return CryptoPlan(
                CryptoPath.hardware, CryptoBackend.riscv_zkne, False
            )
        return CryptoPlan(CryptoPath.software, CryptoBackend.soft, False)

    @inline(.always)
    def is_hardware(self) -> Bool:
        return self.path == CryptoPath.hardware


@inline(.always)
def aes_hardware_compiled() -> Bool:
    """Indica si el binario incluye alguna ruta AES hardware."""
    return AES_HW_COMPILED


@inline(.always)
def aes_encrypt_block(
    plan: CryptoPlan,
    key: AesKey,
    src: ImmPointer[UInt8, _],
    dst: MutPointer[UInt8, _],
    block_index: Int = 0,
):
    """Cifra un bloque según el plan."""
    if plan.path == CryptoPath.hardware:
        aes_encrypt_block_hw(key, src, dst, block_index)
    else:
        aes_encrypt_block_soft(key, src, dst, block_index)


@inline(.always)
def aes_decrypt_block(
    plan: CryptoPlan,
    key: AesKey,
    src: ImmPointer[UInt8, _],
    dst: MutPointer[UInt8, _],
    block_index: Int = 0,
):
    """Descifra un bloque según el plan."""
    if plan.path == CryptoPath.hardware:
        aes_decrypt_block_hw(key, src, dst, block_index)
    else:
        aes_decrypt_block_soft(key, src, dst, block_index)


@inline(.always)
def aes_encrypt_two_blocks(
    plan: CryptoPlan,
    key: AesKey,
    src: ImmPointer[UInt8, _],
    dst: MutPointer[UInt8, _],
    block_index: Int = 0,
):
    """Cifra dos bloques contiguos; usa VAES solo si la CPU lo soporta."""
    if plan.backend == CryptoBackend.x86_vaes:
        aes_encrypt_two_blocks_hw(key, src, dst, block_index)
    else:
        aes_encrypt_block(plan, key, src, dst, block_index)
        aes_encrypt_block(plan, key, src, dst, block_index + 16)


@inline(.always)
def aes_decrypt_two_blocks(
    plan: CryptoPlan,
    key: AesKey,
    src: ImmPointer[UInt8, _],
    dst: MutPointer[UInt8, _],
    block_index: Int = 0,
):
    """Descifra dos bloques contiguos; usa VAES solo si la CPU lo soporta."""
    if plan.backend == CryptoBackend.x86_vaes:
        aes_decrypt_two_blocks_hw(key, src, dst, block_index)
    else:
        aes_decrypt_block(plan, key, src, dst, block_index)
        aes_decrypt_block(plan, key, src, dst, block_index + 16)


@inline(.always)
def aes_encrypt_four_blocks(
    plan: CryptoPlan,
    key: AesKey,
    src: ImmPointer[UInt8, _],
    dst: MutPointer[UInt8, _],
    block_index: Int = 0,
):
    """Cifra cuatro bloques contiguos (AES-NI intercalado o software)."""
    if plan.path == CryptoPath.hardware:
        aes_encrypt_four_blocks_hw(key, src, dst, block_index)
    else:
        for b in range(4):
            aes_encrypt_block_soft(key, src, dst, block_index + 16 * b)


@inline(.always)
def aes_decrypt_four_blocks(
    plan: CryptoPlan,
    key: AesKey,
    src: ImmPointer[UInt8, _],
    dst: MutPointer[UInt8, _],
    block_index: Int = 0,
):
    """Descifra cuatro bloques contiguos (AES-NI intercalado o software)."""
    if plan.path == CryptoPath.hardware:
        aes_decrypt_four_blocks_hw(key, src, dst, block_index)
    else:
        for b in range(4):
            aes_decrypt_block_soft(key, src, dst, block_index + 16 * b)


@inline(.always)
def aes_encrypt_eight_blocks(
    plan: CryptoPlan,
    key: AesKey,
    src: ImmPointer[UInt8, _],
    dst: MutPointer[UInt8, _],
    block_index: Int = 0,
):
    """Cifra ocho bloques (VAES si disponible; si no, 2x4 AES-NI/software)."""
    if plan.backend == CryptoBackend.x86_vaes:
        aes_encrypt_eight_blocks_hw(key, src, dst, block_index)
    elif plan.path == CryptoPath.hardware:
        aes_encrypt_four_blocks_hw(key, src, dst, block_index)
        aes_encrypt_four_blocks_hw(key, src, dst, block_index + 64)
    else:
        for b in range(8):
            aes_encrypt_block_soft(key, src, dst, block_index + 16 * b)


@inline(.always)
def aes_decrypt_eight_blocks(
    plan: CryptoPlan,
    key: AesKey,
    src: ImmPointer[UInt8, _],
    dst: MutPointer[UInt8, _],
    block_index: Int = 0,
):
    """Descifra ocho bloques (VAES si disponible; si no, 2x4 AES-NI/software)."""
    if plan.backend == CryptoBackend.x86_vaes:
        aes_decrypt_eight_blocks_hw(key, src, dst, block_index)
    elif plan.path == CryptoPath.hardware:
        aes_decrypt_four_blocks_hw(key, src, dst, block_index)
        aes_decrypt_four_blocks_hw(key, src, dst, block_index + 64)
    else:
        for b in range(8):
            aes_decrypt_block_soft(key, src, dst, block_index + 16 * b)


# ---------------------------------------------------------------------------
# Utilidades de contadores y comparación en tiempo constante
# ---------------------------------------------------------------------------
@inline(.always)
def _inc_ctr128(mut ctr: Array[UInt8, 16]):
    """Incrementa un contador de 128 bits en big-endian (CTR SP 800-38A).

    Opera por palabras de 64 bits sin ramas ni salida temprana: tiempo fijo
    independiente del valor del contador.
    """
    var hi = (
        (UInt64(ctr[0]) << UInt64(56))
        | (UInt64(ctr[1]) << UInt64(48))
        | (UInt64(ctr[2]) << UInt64(40))
        | (UInt64(ctr[3]) << UInt64(32))
        | (UInt64(ctr[4]) << UInt64(24))
        | (UInt64(ctr[5]) << UInt64(16))
        | (UInt64(ctr[6]) << UInt64(8))
        | UInt64(ctr[7])
    )
    var lo = (
        (UInt64(ctr[8]) << UInt64(56))
        | (UInt64(ctr[9]) << UInt64(48))
        | (UInt64(ctr[10]) << UInt64(40))
        | (UInt64(ctr[11]) << UInt64(32))
        | (UInt64(ctr[12]) << UInt64(24))
        | (UInt64(ctr[13]) << UInt64(16))
        | (UInt64(ctr[14]) << UInt64(8))
        | UInt64(ctr[15])
    )
    var nlo = lo + UInt64(1)
    var nhi = hi + UInt64(nlo < lo)
    ctr[0] = UInt8((nhi >> UInt64(56)) & UInt64(0xFF))
    ctr[1] = UInt8((nhi >> UInt64(48)) & UInt64(0xFF))
    ctr[2] = UInt8((nhi >> UInt64(40)) & UInt64(0xFF))
    ctr[3] = UInt8((nhi >> UInt64(32)) & UInt64(0xFF))
    ctr[4] = UInt8((nhi >> UInt64(24)) & UInt64(0xFF))
    ctr[5] = UInt8((nhi >> UInt64(16)) & UInt64(0xFF))
    ctr[6] = UInt8((nhi >> UInt64(8)) & UInt64(0xFF))
    ctr[7] = UInt8(nhi & UInt64(0xFF))
    ctr[8] = UInt8((nlo >> UInt64(56)) & UInt64(0xFF))
    ctr[9] = UInt8((nlo >> UInt64(48)) & UInt64(0xFF))
    ctr[10] = UInt8((nlo >> UInt64(40)) & UInt64(0xFF))
    ctr[11] = UInt8((nlo >> UInt64(32)) & UInt64(0xFF))
    ctr[12] = UInt8((nlo >> UInt64(24)) & UInt64(0xFF))
    ctr[13] = UInt8((nlo >> UInt64(16)) & UInt64(0xFF))
    ctr[14] = UInt8((nlo >> UInt64(8)) & UInt64(0xFF))
    ctr[15] = UInt8(nlo & UInt64(0xFF))


@inline(.always)
def _inc32(mut ctr: Array[UInt8, 16]):
    """Incrementa los 32 bits bajos en big-endian (GCTR de GCM, mód 2^32)."""
    var lo = (
        (UInt64(ctr[12]) << UInt64(24))
        | (UInt64(ctr[13]) << UInt64(16))
        | (UInt64(ctr[14]) << UInt64(8))
        | UInt64(ctr[15])
    )
    lo = (lo + UInt64(1)) & UInt64(0xFFFFFFFF)
    ctr[12] = UInt8((lo >> UInt64(24)) & UInt64(0xFF))
    ctr[13] = UInt8((lo >> UInt64(16)) & UInt64(0xFF))
    ctr[14] = UInt8((lo >> UInt64(8)) & UInt64(0xFF))
    ctr[15] = UInt8(lo & UInt64(0xFF))


@inline(.always)
def _ct_equal(a: ImmPointer[UInt8, _], b: Array[UInt8, 16], n: Int) -> Bool:
    """Comparación de `n` bytes sin cortocircuito (tiempo constante)."""
    var diff = UInt8(0)
    for k in range(n):
        diff = diff | (a.unsafe_load(k) ^ b[k])
    return diff == UInt8(0)


@inline(.always)
def _load_block16(src: ImmPointer[UInt8, _], i: Int) -> Array[UInt8, 16]:
    var st = Array[UInt8, 16](fill=UInt8(0))
    for k in range(16):
        st[k] = src.unsafe_load(i + k)
    return st^


@inline(.always)
def _store_block16(dst: MutPointer[UInt8, _], i: Int, st: Array[UInt8, 16]):
    for k in range(16):
        dst.unsafe_store(i + k, st[k])


# ---------------------------------------------------------------------------
# ECB
# ---------------------------------------------------------------------------
def aes_ecb_encrypt(
    plan: CryptoPlan,
    key: AesKey,
    src: ImmPointer[UInt8, _],
    dst: MutPointer[UInt8, _],
    n: Int,
) raises HalError:
    """Cifra en modo ECB; `n` debe ser múltiplo de 16."""
    guard n >= 0 else:
        raise HalError(
            HalErrorKind.invalid_argument, "n negativo en AES-ECB", -1
        )
    guard (n % AES_BLOCK_BYTES) == 0 else:
        raise HalError(
            HalErrorKind.invalid_argument,
            "longitud no múltiplo de 16 en AES-ECB",
            -1,
        )
    var i = 0
    if plan.backend == CryptoBackend.x86_vaes:
        while i + 128 <= n:
            aes_encrypt_eight_blocks(plan, key, src, dst, i)
            i += 128
    else:
        while i + 64 <= n:
            aes_encrypt_four_blocks(plan, key, src, dst, i)
            i += 64
    while i + 16 <= n:
        aes_encrypt_block(plan, key, src, dst, i)
        i += 16


def aes_ecb_decrypt(
    plan: CryptoPlan,
    key: AesKey,
    src: ImmPointer[UInt8, _],
    dst: MutPointer[UInt8, _],
    n: Int,
) raises HalError:
    """Descifra en modo ECB; `n` debe ser múltiplo de 16."""
    guard n >= 0 else:
        raise HalError(
            HalErrorKind.invalid_argument, "n negativo en AES-ECB", -1
        )
    guard (n % AES_BLOCK_BYTES) == 0 else:
        raise HalError(
            HalErrorKind.invalid_argument,
            "longitud no múltiplo de 16 en AES-ECB",
            -1,
        )
    var i = 0
    if plan.backend == CryptoBackend.x86_vaes:
        while i + 128 <= n:
            aes_decrypt_eight_blocks(plan, key, src, dst, i)
            i += 128
    else:
        while i + 64 <= n:
            aes_decrypt_four_blocks(plan, key, src, dst, i)
            i += 64
    while i + 16 <= n:
        aes_decrypt_block(plan, key, src, dst, i)
        i += 16


# ---------------------------------------------------------------------------
# CTR (SP 800-38A)
# ---------------------------------------------------------------------------
def aes_ctr(
    plan: CryptoPlan,
    key: AesKey,
    iv: ImmPointer[UInt8, _],
    src: ImmPointer[UInt8, _],
    dst: MutPointer[UInt8, _],
    n: Int,
) raises HalError:
    """Cifra o descifra en modo CTR; `iv` es el contador inicial (16 bytes)."""
    guard n >= 0 else:
        raise HalError(
            HalErrorKind.invalid_argument, "n negativo en AES-CTR", -1
        )
    var ctr = _load_block16(iv, 0)
    var ctrs = Array[UInt8, 128](fill=UInt8(0))
    var ks = Array[UInt8, 128](fill=UInt8(0))
    var i = 0
    # VAES: 8 bloques (cuatro cadenas de 2); resto: 4 bloques AES-NI/ARM/Zkne
    # para solapar la latencia de las rondas sin presionar los registros.
    if plan.backend == CryptoBackend.x86_vaes:
        while i + 128 <= n:
            for j in range(8):
                for k in range(16):
                    ctrs[16 * j + k] = ctr[k]
                _inc_ctr128(ctr)
            aes_encrypt_eight_blocks(
                plan, key, ctrs.unsafe_ptr(), ks.unsafe_ptr(), 0
            )
            for k in range(128):
                dst.unsafe_store(i + k, src.unsafe_load(i + k) ^ ks[k])
            i += 128
    else:
        while i + 64 <= n:
            for j in range(4):
                for k in range(16):
                    ctrs[16 * j + k] = ctr[k]
                _inc_ctr128(ctr)
            aes_encrypt_four_blocks(
                plan, key, ctrs.unsafe_ptr(), ks.unsafe_ptr(), 0
            )
            for k in range(64):
                dst.unsafe_store(i + k, src.unsafe_load(i + k) ^ ks[k])
            i += 64
    while i + 16 <= n:
        var cblk = Array[UInt8, 16](fill=UInt8(0))
        for k in range(16):
            cblk[k] = ctr[k]
        aes_encrypt_block(plan, key, cblk.unsafe_ptr(), ks.unsafe_ptr(), 0)
        for k in range(16):
            dst.unsafe_store(i + k, src.unsafe_load(i + k) ^ ks[k])
        _inc_ctr128(ctr)
        i += 16
    if i < n:
        var cblk = Array[UInt8, 16](fill=UInt8(0))
        for k in range(16):
            cblk[k] = ctr[k]
        aes_encrypt_block(plan, key, cblk.unsafe_ptr(), ks.unsafe_ptr(), 0)
        var r = n - i
        for k in range(r):
            dst.unsafe_store(i + k, src.unsafe_load(i + k) ^ ks[k])


# ---------------------------------------------------------------------------
# CBC (SP 800-38A)
# ---------------------------------------------------------------------------
def aes_cbc_encrypt(
    plan: CryptoPlan,
    key: AesKey,
    iv: ImmPointer[UInt8, _],
    src: ImmPointer[UInt8, _],
    dst: MutPointer[UInt8, _],
    n: Int,
) raises HalError:
    """Cifra en modo CBC; `n` debe ser múltiplo de 16."""
    guard n >= 0 else:
        raise HalError(
            HalErrorKind.invalid_argument, "n negativo en AES-CBC", -1
        )
    guard (n % AES_BLOCK_BYTES) == 0 else:
        raise HalError(
            HalErrorKind.invalid_argument,
            "longitud no múltiplo de 16 en AES-CBC",
            -1,
        )
    var prev = _load_block16(iv, 0)
    var tmp = Array[UInt8, 16](fill=UInt8(0))
    var out = Array[UInt8, 16](fill=UInt8(0))
    var i = 0
    while i < n:
        for k in range(16):
            tmp[k] = src.unsafe_load(i + k) ^ prev[k]
        aes_encrypt_block(plan, key, tmp.unsafe_ptr(), out.unsafe_ptr(), 0)
        _store_block16(dst, i, out)
        prev = out.copy()
        i += 16


def aes_cbc_decrypt(
    plan: CryptoPlan,
    key: AesKey,
    iv: ImmPointer[UInt8, _],
    src: ImmPointer[UInt8, _],
    dst: MutPointer[UInt8, _],
    n: Int,
) raises HalError:
    """Descifra en modo CBC; `n` debe ser múltiplo de 16."""
    guard n >= 0 else:
        raise HalError(
            HalErrorKind.invalid_argument, "n negativo en AES-CBC", -1
        )
    guard (n % AES_BLOCK_BYTES) == 0 else:
        raise HalError(
            HalErrorKind.invalid_argument,
            "longitud no múltiplo de 16 en AES-CBC",
            -1,
        )
    var prev = _load_block16(iv, 0)
    var cur = Array[UInt8, 16](fill=UInt8(0))
    var out = Array[UInt8, 16](fill=UInt8(0))
    var cur4 = Array[UInt8, 64](fill=UInt8(0))
    var out4 = Array[UInt8, 64](fill=UInt8(0))
    var i = 0
    # Los bloques CBC descifrados son independientes: cuatro por iteración.
    while i + 64 <= n:
        for k in range(64):
            cur4[k] = src.unsafe_load(i + k)
        aes_decrypt_four_blocks(plan, key, cur4.unsafe_ptr(), out4.unsafe_ptr(), 0)
        for k in range(16):
            dst.unsafe_store(i + k, out4[k] ^ prev[k])
        for b in range(1, 4):
            for k in range(16):
                dst.unsafe_store(
                    i + 16 * b + k, out4[16 * b + k] ^ cur4[16 * (b - 1) + k]
                )
        for k in range(16):
            prev[k] = cur4[48 + k]
        i += 64
    while i < n:
        for k in range(16):
            cur[k] = src.unsafe_load(i + k)
        aes_decrypt_block(plan, key, cur.unsafe_ptr(), out.unsafe_ptr(), 0)
        for k in range(16):
            dst.unsafe_store(i + k, out[k] ^ prev[k])
        prev = cur.copy()
        i += 16


# ---------------------------------------------------------------------------
# GCM (SP 800-38D)
# ---------------------------------------------------------------------------
def _gcm_subkey(plan: CryptoPlan, key: AesKey) -> Array[UInt8, 16]:
    """Calcula H = E_K(0^128)."""
    var zero = Array[UInt8, 16](fill=UInt8(0))
    var h = Array[UInt8, 16](fill=UInt8(0))
    aes_encrypt_block(plan, key, zero.unsafe_ptr(), h.unsafe_ptr(), 0)
    return h^


def _gcm_j0(
    plan: CryptoPlan,
    key: AesKey,
    iv: ImmPointer[UInt8, _],
    iv_len: Int,
    h_block: Array[UInt8, 16],
) -> Array[UInt8, 16]:
    """Deriva J0 según SP 800-38D §7.1."""
    if iv_len == 12:
        var j0 = Array[UInt8, 16](fill=UInt8(0))
        for k in range(12):
            j0[k] = iv.unsafe_load(k)
        j0[15] = UInt8(1)
        return j0^
    var gh = GHash.init(h_block, plan.ghash_clmul)
    gh.update_bytes(iv, iv_len)
    var lenblk = Array[UInt8, 16](fill=UInt8(0))
    var ibits = UInt64(iv_len) * UInt64(8)
    for k in range(8):
        lenblk[8 + k] = UInt8((ibits >> UInt64(8 * (7 - k))) & UInt64(0xFF))
    gh.update_block(lenblk)
    return gh.result()


def _gcm_tag(
    plan: CryptoPlan,
    key: AesKey,
    h_block: Array[UInt8, 16],
    j0: Array[UInt8, 16],
    aad: ImmPointer[UInt8, _],
    aad_len: Int,
    ct: ImmPointer[UInt8, _],
    ct_len: Int,
) -> Array[UInt8, 16]:
    """Calcula la etiqueta completa de 16 bytes."""
    var gh = GHash.init(h_block, plan.ghash_clmul)
    if aad_len > 0:
        gh.update_bytes(aad, aad_len)
    if ct_len > 0:
        gh.update_bytes(ct, ct_len)
    gh.update_lengths(aad_len, ct_len)
    var s = gh.result()
    var ej0 = Array[UInt8, 16](fill=UInt8(0))
    aes_encrypt_block(plan, key, j0.unsafe_ptr(), ej0.unsafe_ptr(), 0)
    var tag = Array[UInt8, 16](fill=UInt8(0))
    for k in range(16):
        tag[k] = s[k] ^ ej0[k]
    return tag^


def _gcm_gctr_xor(
    plan: CryptoPlan,
    key: AesKey,
    j0: Array[UInt8, 16],
    src: ImmPointer[UInt8, _],
    dst: MutPointer[UInt8, _],
    n: Int,
):
    """GCTR de GCM (inc32 por bloque) con 8 bloques VAES o 4 AES-NI en vuelo."""
    var ctr = j0.copy()
    var ctrs = Array[UInt8, 128](fill=UInt8(0))
    var ks = Array[UInt8, 128](fill=UInt8(0))
    var i = 0
    if plan.backend == CryptoBackend.x86_vaes:
        while i + 128 <= n:
            for j in range(8):
                _inc32(ctr)
                for k in range(16):
                    ctrs[16 * j + k] = ctr[k]
            aes_encrypt_eight_blocks(
                plan, key, ctrs.unsafe_ptr(), ks.unsafe_ptr(), 0
            )
            for k in range(128):
                dst.unsafe_store(i + k, src.unsafe_load(i + k) ^ ks[k])
            i += 128
    else:
        while i + 64 <= n:
            for j in range(4):
                _inc32(ctr)
                for k in range(16):
                    ctrs[16 * j + k] = ctr[k]
            aes_encrypt_four_blocks(
                plan, key, ctrs.unsafe_ptr(), ks.unsafe_ptr(), 0
            )
            for k in range(64):
                dst.unsafe_store(i + k, src.unsafe_load(i + k) ^ ks[k])
            i += 64
    while i + 16 <= n:
        _inc32(ctr)
        var cblk = Array[UInt8, 16](fill=UInt8(0))
        for k in range(16):
            cblk[k] = ctr[k]
        aes_encrypt_block(plan, key, cblk.unsafe_ptr(), ks.unsafe_ptr(), 0)
        for k in range(16):
            dst.unsafe_store(i + k, src.unsafe_load(i + k) ^ ks[k])
        i += 16
    if i < n:
        _inc32(ctr)
        var cblk = Array[UInt8, 16](fill=UInt8(0))
        for k in range(16):
            cblk[k] = ctr[k]
        aes_encrypt_block(plan, key, cblk.unsafe_ptr(), ks.unsafe_ptr(), 0)
        var r = n - i
        for k in range(r):
            dst.unsafe_store(i + k, src.unsafe_load(i + k) ^ ks[k])


def aes_gcm_encrypt(
    plan: CryptoPlan,
    key: AesKey,
    iv: ImmPointer[UInt8, _],
    iv_len: Int,
    aad: ImmPointer[UInt8, _],
    aad_len: Int,
    src: ImmPointer[UInt8, _],
    n: Int,
    dst: MutPointer[UInt8, _],
    tag: MutPointer[UInt8, _],
    tag_len: Int = GCM_TAG_BYTES,
) raises HalError:
    """Cifra y autentica con AES-GCM; escribe `tag_len` bytes de etiqueta."""
    guard n >= 0 and aad_len >= 0 and iv_len >= 1 else:
        raise HalError(
            HalErrorKind.invalid_argument,
            "parámetros inválidos en AES-GCM",
            -1,
        )
    guard tag_len >= 4 and tag_len <= 16 else:
        raise HalError(
            HalErrorKind.invalid_argument,
            "longitud de etiqueta GCM inválida (4..16)",
            -1,
        )
    var h = _gcm_subkey(plan, key)
    var j0 = _gcm_j0(plan, key, iv, iv_len, h)
    _gcm_gctr_xor(plan, key, j0, src, dst, n)
    var tag_full = _gcm_tag(plan, key, h, j0, aad, aad_len, dst, n)
    for k in range(tag_len):
        tag.unsafe_store(k, tag_full[k])


def aes_gcm_decrypt(
    plan: CryptoPlan,
    key: AesKey,
    iv: ImmPointer[UInt8, _],
    iv_len: Int,
    aad: ImmPointer[UInt8, _],
    aad_len: Int,
    src: ImmPointer[UInt8, _],
    n: Int,
    dst: MutPointer[UInt8, _],
    tag: ImmPointer[UInt8, _],
    tag_len: Int = GCM_TAG_BYTES,
) raises HalError -> Bool:
    """Verifica la etiqueta GCM y descifra; devuelve `False` si no es válida.

    La verificación se realiza antes de escribir `dst`, de modo que no se
    libera texto plano no autenticado si la etiqueta no coincide.
    """
    guard n >= 0 and aad_len >= 0 and iv_len >= 1 else:
        raise HalError(
            HalErrorKind.invalid_argument,
            "parámetros inválidos en AES-GCM",
            -1,
        )
    guard tag_len >= 4 and tag_len <= 16 else:
        raise HalError(
            HalErrorKind.invalid_argument,
            "longitud de etiqueta GCM inválida (4..16)",
            -1,
        )
    var h = _gcm_subkey(plan, key)
    var j0 = _gcm_j0(plan, key, iv, iv_len, h)
    var tag_full = _gcm_tag(plan, key, h, j0, aad, aad_len, src, n)
    guard _ct_equal(tag, tag_full, tag_len) else:
        return False
    _gcm_gctr_xor(plan, key, j0, src, dst, n)
    return True


# ---------------------------------------------------------------------------
# Autoprueba de integridad (estilo POST/KAT de FIPS 140-3)
# ---------------------------------------------------------------------------
def crypto_self_test() raises HalError -> Bool:
    """Ejecuta KAT internos (S-box, AES-128 FIPS-197 y AES-GCM SP 800-38D).

    Pensada para invocarse al arranque de la aplicación que use criptografía,
    de modo que un fallo de hardware/integración degrade a un error tipado
    `HalError(kat_failed)` en lugar de operar con resultados incorrectos.
    """
    # KAT de la S-box bitsliced (valores conocidos).
    guard aes_sbox_byte(UInt8(0)) == UInt8(0x63) else:
        raise HalError(HalErrorKind.kat_failed, "KAT S-box AES(0x00)", -1)
    guard aes_sbox_byte(UInt8(0x53)) == UInt8(0xED) else:
        raise HalError(HalErrorKind.kat_failed, "KAT S-box AES(0x53)", -1)
    guard aes_sbox_byte(UInt8(0xFF)) == UInt8(0x16) else:
        raise HalError(HalErrorKind.kat_failed, "KAT S-box AES(0xFF)", -1)

    # FIPS-197 Apéndice C.1: AES-128.
    var key = Array[UInt8, 32](fill=UInt8(0))
    for i in range(16):
        key[i] = UInt8(i)
    var pt = Array[UInt8, 32](fill=UInt8(0))
    for i in range(16):
        pt[i] = UInt8(i * 17)
    var expected = Array[UInt8, 16](fill=UInt8(0))
    expected[0] = UInt8(0x69)
    expected[1] = UInt8(0xC4)
    expected[2] = UInt8(0xE0)
    expected[3] = UInt8(0xD8)
    expected[4] = UInt8(0x6A)
    expected[5] = UInt8(0x7B)
    expected[6] = UInt8(0x04)
    expected[7] = UInt8(0x30)
    expected[8] = UInt8(0xD8)
    expected[9] = UInt8(0xCD)
    expected[10] = UInt8(0xB7)
    expected[11] = UInt8(0x80)
    expected[12] = UInt8(0x70)
    expected[13] = UInt8(0xB4)
    expected[14] = UInt8(0xC5)
    expected[15] = UInt8(0x5A)

    var k = aes_expand_key_array(CipherAlg.aes_128, key)
    var ct = Array[UInt8, 32](fill=UInt8(0))
    var back = Array[UInt8, 32](fill=UInt8(0))
    aes_encrypt_block_soft(k, pt.unsafe_ptr(), ct.unsafe_ptr(), 0)
    for i in range(16):
        guard ct[i] == expected[i] else:
            raise HalError(
                HalErrorKind.kat_failed, "KAT AES-128 FIPS-197 cifrado", -1
            )
    aes_decrypt_block_soft(k, ct.unsafe_ptr(), back.unsafe_ptr(), 0)
    for i in range(16):
        guard back[i] == pt[i] else:
            raise HalError(
                HalErrorKind.kat_failed, "KAT AES-128 FIPS-197 descifrado", -1
            )

    # SP 800-38D Test Case 1: AES-GCM con clave e IV nulos y texto vacío.
    var zkey = Array[UInt8, 32](fill=UInt8(0))
    var zk = aes_expand_key_array(CipherAlg.aes_128, zkey)
    var ziv = Array[UInt8, 32](fill=UInt8(0))
    var zsrc = Array[UInt8, 32](fill=UInt8(0))
    var zdst = Array[UInt8, 32](fill=UInt8(0))
    var tag = Array[UInt8, 32](fill=UInt8(0))
    var soft = CryptoPlan.software()
    aes_gcm_encrypt(
        soft,
        zk,
        ziv.unsafe_ptr(),
        12,
        zsrc.unsafe_ptr(),
        0,
        zsrc.unsafe_ptr(),
        0,
        zdst.unsafe_ptr(),
        tag.unsafe_ptr(),
        16,
    )
    var gtag = Array[UInt8, 16](fill=UInt8(0))
    gtag[0] = UInt8(0x58)
    gtag[1] = UInt8(0xE2)
    gtag[2] = UInt8(0xFC)
    gtag[3] = UInt8(0xCE)
    gtag[4] = UInt8(0xFA)
    gtag[5] = UInt8(0x7E)
    gtag[6] = UInt8(0x30)
    gtag[7] = UInt8(0x61)
    gtag[8] = UInt8(0x36)
    gtag[9] = UInt8(0x7F)
    gtag[10] = UInt8(0x1D)
    gtag[11] = UInt8(0x57)
    gtag[12] = UInt8(0xA4)
    gtag[13] = UInt8(0xE7)
    gtag[14] = UInt8(0x45)
    gtag[15] = UInt8(0x5A)
    for i in range(16):
        guard tag[i] == gtag[i] else:
            raise HalError(
                HalErrorKind.kat_failed, "KAT AES-GCM SP 800-38D", -1
            )
    return True
