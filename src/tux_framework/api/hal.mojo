"""Fachada pública Tier 0 de tux-framework: API simple y transparente."""

from std.collections import Array
from std.memory import ImmPointer, MutPointer
from std.origin import MutUntrackedOrigin

from contracts.capabilities import CapabilitySet
from contracts.config import Config
from contracts.domain import BackendId, DeviceKind
from contracts.errors import HalError, HalErrorKind
from contracts.gpu_iface import GpuBackend, GpuProvider
from tux_framework.core.runtime import Runtime
from tux_framework.core.telemetry import begin_cycles, elapsed_cycles
from tux_framework.crc.catalog import CrcAlgorithm, crc_params
from tux_framework.crc.hw import CrcPath, CrcPlan, crc_compute_plan
from tux_framework.crc.hw import crc_compute_alg_plan, crc_hardware_available
from tux_framework.crypto.params import AesKey, CipherAlg, GCM_TAG_BYTES
from tux_framework.crypto.aes_soft import aes_expand_key
from tux_framework.crypto.drbg import CtrDrbg
from tux_framework.crypto.engine import CryptoBackend
from tux_framework.crypto.sha import ShaPath
from tux_framework.crypto.sha import sha256 as _sha256
from tux_framework.crypto.sha import sha384 as _sha384
from tux_framework.crypto.sha import sha512 as _sha512
from tux_framework.crypto.sha import hmac_sha256 as _hmac_sha256
from tux_framework.crypto.sha import hmac_sha512 as _hmac_sha512
from tux_framework.crypto.engine import aes_ctr as _aes_ctr
from tux_framework.crypto.engine import aes_cbc_encrypt as _aes_cbc_encrypt
from tux_framework.crypto.engine import aes_cbc_decrypt as _aes_cbc_decrypt
from tux_framework.crypto.engine import aes_ecb_encrypt as _aes_ecb_encrypt
from tux_framework.crypto.engine import aes_ecb_decrypt as _aes_ecb_decrypt
from tux_framework.crypto.engine import aes_gcm_encrypt as _aes_gcm_encrypt
from tux_framework.crypto.engine import aes_gcm_decrypt as _aes_gcm_decrypt
from tux_framework.crypto.engine import aes_encrypt_block as _aes_encrypt_block
from tux_framework.crypto.engine import aes_decrypt_block as _aes_decrypt_block
from tux_framework.crypto.engine import crypto_self_test as _crypto_self_test_soft
from tux_framework.dispatch.cost import CostModel
from tux_framework.dispatch.table import DispatchSlot, OpId, Tier

import tux_framework.backend.cpu_simd as cpu_simd


@inline(.always)
def _check_wcet(
    slot: DispatchSlot, cfg: Config
) raises HalError:
    """Compuerta estricta de presupuesto temporal por slot resuelto."""
    guard cfg.budget_ns == 0 or slot.wcet_ns <= cfg.budget_ns else:
        raise HalError(
            kind=HalErrorKind.wcet_exceeded,
            detail="wcet_ns del kernel excede budget_ns solicitado",
            device=-1,
        )


def discover(calibrate: Bool = False) -> Runtime:
    """Sondea CPU y aceleradores y congela la tabla de dispatch.

    Con `calibrate=True` (fase de auto-calibración) se ajustan los parámetros
    empíricos del modelo de coste y se reconstruye la tabla con el umbral
    resultante.
    """
    return Runtime.discover(calibrate)


def diagnose(rt: Runtime) -> String:
    """Vista determinista de capacidades y plan de dispatch."""
    return rt.diagnose()


def device_count(rt: Runtime) -> Int:
    return rt.graph.len()


def has_gpu(rt: Runtime) -> Bool:
    return rt.graph.has_kind(DeviceKind.gpu)


def scale_f32(
    mut rt: Runtime,
    src: ImmPointer[Float32, _],
    dst: MutPointer[Float32, _],
    n: Int,
    factor: Float32 = 2.0,
    cfg: Config = Config.auto(),
) raises HalError:
    """Transformación transparente en CPU: `dst[i] = src[i] * factor`.

    En uso Mojo-only la tabla resuelta es CPU; para offload GPU en el modo
    conjunto use `scale_f32_gpu` con un `GpuBackend` (p. ej. `tux-framework-gpu`).
    """
    guard n >= 0 else:
        raise HalError(
            kind=HalErrorKind.invalid_argument,
            detail="n negativo en scale_f32",
            device=-1,
        )
    guard n > 0 else:
        return
    var start = begin_cycles()
    var slot = rt.table.resolve_with_config(OpId.map_f32, n, cfg)
    _check_wcet(slot, cfg)
    cpu_simd.scale_f32(src, dst, n, factor)
    rt.telemetry.record(
        OpId.map_f32,
        Tier.cpu_simd,
        BackendId.cpu_simd,
        n * 4,
        elapsed_cycles(start),
        slot.tier == Tier.accelerator,
    )


def map_f32(
    mut rt: Runtime,
    src: ImmPointer[Float32, _],
    dst: MutPointer[Float32, _],
    n: Int,
    factor: Float32 = 2.0,
    cfg: Config = Config.auto(),
) raises HalError:
    """Mapa elementwise `dst[i] = src[i] * factor` (alias de `scale_f32`)."""
    scale_f32(rt, src, dst, n, factor, cfg)


def reduce_f32(
    mut rt: Runtime,
    src: ImmPointer[Float32, _],
    n: Int,
    cfg: Config = Config.auto(),
) raises HalError -> Float32:
    """Reducción de suma sobre `n` elementos Float32 (ruta CPU SIMD)."""
    guard n >= 0 else:
        raise HalError(
            kind=HalErrorKind.invalid_argument,
            detail="n negativo en reduce_f32",
            device=-1,
        )
    guard n > 0 else:
        return Float32(0)
    var start = begin_cycles()
    var slot = rt.table.resolve_with_config(OpId.reduce_f32, n, cfg)
    _check_wcet(slot, cfg)
    var result = cpu_simd.sum_f32(src, n)
    rt.telemetry.record(
        OpId.reduce_f32,
        Tier.cpu_simd,
        BackendId.cpu_simd,
        n * 4,
        elapsed_cycles(start),
        slot.tier == Tier.accelerator,
    )
    return result


def discover_with_gpu[G: GpuProvider](
    mut gpu: G, calibrate: Bool = False
) -> Runtime:
    """Descubre hardware con el backend GPU dado (modo conjunto).

    Construye un `Runtime` con slots acelerador habilitados si `gpu` está
    disponible y, con `calibrate=True`, calibra con las mediciones del backend.
    """
    return Runtime.discover_with_gpu(gpu, gpu.gpu_available(), calibrate)


def scale_f32_gpu[G: GpuBackend](
    mut rt: Runtime,
    mut gpu: G,
    src: ImmPointer[Float32, _],
    dst: MutPointer[Float32, _],
    n: Int,
    factor: Float32 = 2.0,
    cfg: Config = Config.auto(),
) raises HalError:
    """`dst = src * factor` con offload GPU según la tabla y degradación CPU."""
    guard n >= 0 else:
        raise HalError(
            kind=HalErrorKind.invalid_argument,
            detail="n negativo en scale_f32_gpu",
            device=-1,
        )
    guard n > 0 else:
        return
    var start = begin_cycles()
    var slot = rt.table.resolve_with_config(OpId.map_f32, n, cfg)
    _check_wcet(slot, cfg)
    var fell_back = False
    if not cfg.realtime and slot.tier == Tier.accelerator:
        if gpu.offload_scale_f32(
            src.unsafe_origin_cast[MutUntrackedOrigin](),
            dst.unsafe_origin_cast[MutUntrackedOrigin](),
            n,
            factor,
        ):
            rt.telemetry.record(
                OpId.map_f32,
                Tier.accelerator,
                slot.backend,
                n * 4,
                elapsed_cycles(start),
                False,
            )
            return
        fell_back = True
    cpu_simd.scale_f32(src, dst, n, factor)
    if fell_back:
        rt.telemetry.record(
            OpId.map_f32,
            Tier.cpu_simd,
            BackendId.cpu_simd,
            n * 4,
            elapsed_cycles(start),
            True,
        )
    else:
        rt.telemetry.record(
            OpId.map_f32,
            slot.tier,
            slot.backend,
            n * 4,
            elapsed_cycles(start),
            False,
        )


def reduce_f32_gpu[G: GpuBackend](
    mut rt: Runtime,
    mut gpu: G,
    src: ImmPointer[Float32, _],
    n: Int,
    cfg: Config = Config.auto(),
) raises HalError -> Float32:
    """Suma determinista con offload GPU y degradación determinista a CPU."""
    guard n >= 0 else:
        raise HalError(
            kind=HalErrorKind.invalid_argument,
            detail="n negativo en reduce_f32_gpu",
            device=-1,
        )
    guard n > 0 else:
        return Float32(0)
    var start = begin_cycles()
    var slot = rt.table.resolve_with_config(OpId.reduce_f32, n, cfg)
    _check_wcet(slot, cfg)
    if not cfg.realtime and slot.tier == Tier.accelerator:
        var gpu_sum = gpu.offload_reduce_f32(
            src.unsafe_origin_cast[MutUntrackedOrigin](), n
        )
        if Bool(gpu_sum):
            rt.telemetry.record(
                OpId.reduce_f32,
                Tier.accelerator,
                slot.backend,
                n * 4,
                elapsed_cycles(start),
                False,
            )
            return gpu_sum.value()
    var result = cpu_simd.sum_f32(src, n)
    rt.telemetry.record(
        OpId.reduce_f32,
        Tier.cpu_simd,
        BackendId.cpu_simd,
        n * 4,
        elapsed_cycles(start),
        slot.tier == Tier.accelerator,
    )
    return result


def crc_backend(rt: Runtime) -> CrcPath:
    """Ruta CRC congelada para la CPU descubierta (hardware/clmul o software)."""
    return CrcPlan.from_caps(rt.graph.first_cpu().caps).path


def has_crc_hw(rt: Runtime) -> Bool:
    """Indica si `rt` eligió aceleración hardware/SIMD para CRC."""
    return crc_hardware_available(rt.graph.first_cpu().caps)


def crc(
    mut rt: Runtime,
    alg: CrcAlgorithm,
    src: ImmPointer[UInt8, _],
    n: Int,
    cfg: Config = Config.auto(),
) raises HalError -> UInt64:
    """Calcula cualquier variante CRC del catálogo según la CPU detectada.

    Selecciona instrucción CRC32 (CRC-32C), folding CLMUL (PCLMULQDQ x86 /
    PMULL ARM64) para el resto de variantes con polinomio impar, o la ruta
    software óptima cuando no hay aceleración o la entrada es muy corta.
    """
    guard n >= 0 else:
        raise HalError(
            kind=HalErrorKind.invalid_argument,
            detail="n negativo en crc",
            device=-1,
        )
    var start = begin_cycles()
    var slot = rt.table.resolve_with_config(OpId.crc, n, cfg)
    _check_wcet(slot, cfg)
    var plan = CrcPlan.from_caps(rt.graph.first_cpu().caps)
    var result = crc_compute_alg_plan(plan, alg, src, n)
    rt.telemetry.record(
        OpId.crc,
        slot.tier,
        slot.backend,
        n,
        elapsed_cycles(start),
        False,
    )
    return result


def crc32c(
    mut rt: Runtime,
    src: ImmPointer[UInt8, _],
    n: Int,
    cfg: Config = Config.auto(),
) raises HalError -> UInt32:
    """CRC-32C (Castagnoli) con el plan resuelto por la tabla.

    Usa la instrucción CRC32 del hardware detectado (SSE4.2 en x86_64 o
    CRC32 en ARM64) y degrada a slicing-by-8 software si no está disponible.
    """
    guard n >= 0 else:
        raise HalError(
            kind=HalErrorKind.invalid_argument,
            detail="n negativo en crc32c",
            device=-1,
        )
    var start = begin_cycles()
    var slot = rt.table.resolve_with_config(OpId.crc32c, n, cfg)
    _check_wcet(slot, cfg)
    var plan = CrcPlan.from_caps(rt.graph.first_cpu().caps)
    var params = crc_params(CrcAlgorithm.crc_32_iscsi)
    var crc_value = UInt32(
        crc_compute_plan(plan, params, src, n) & UInt64(0xFFFFFFFF)
    )
    rt.telemetry.record(
        OpId.crc32c,
        slot.tier,
        slot.backend,
        n,
        elapsed_cycles(start),
        False,
    )
    return crc_value


def telemetry_enabled(rt: Runtime) -> Bool:
    """Indica si la telemetría se compiló con `-Dtux_framework_TELEMETRY=true`."""
    return rt.telemetry.enabled()


def stats(rt: Runtime) -> String:
    """Resumen de telemetría (contadores por op/tier/backend, fallbacks, ciclos)."""
    return rt.telemetry.format()


def calibrate(mut rt: Runtime) -> CostModel:
    """Calibración empírica del modelo de coste para el hardware de `rt`."""
    return CostModel.measure_empirical(rt)


# ---------------------------------------------------------------------------
# Criptografía AES (fachada Tier 0)
# ---------------------------------------------------------------------------
def crypto_backend(rt: Runtime) -> CryptoBackend:
    """Backend criptográfico congelado en `rt` (AES-NI/ARM/RISC-V o software)."""
    return rt.crypto.backend


def has_aes_hw(rt: Runtime) -> Bool:
    """Indica si `rt` eligió aceleración AES por hardware."""
    return rt.crypto.is_hardware()


def has_vaes(rt: Runtime) -> Bool:
    """Indica si la CPU detectada declara VAES (AES vectorial 256/512)."""
    return rt.graph.first_cpu().caps.has(CapabilitySet.VAES)


def has_vpclmulqdq(rt: Runtime) -> Bool:
    """Indica si la CPU detectada declara VPCLMULQDQ (CLMUL vectorial)."""
    return rt.graph.first_cpu().caps.has(CapabilitySet.VPCLMUL)


def has_sha_hw(rt: Runtime) -> Bool:
    """Indica si `rt` eligió aceleración SHA-256 por hardware (SHA-NI)."""
    return rt.sha.is_hardware()


def sha_backend(rt: Runtime) -> ShaPath:
    """Ruta SHA congelada para la CPU descubierta (software o SHA-NI)."""
    return rt.sha.path


def crypto_self_test(rt: Runtime) raises HalError -> Bool:
    """Autoprueba de arranque (estilo POST FIPS): software y hardware activo.

    Verifica la S-box, el vector FIPS-197 de AES-128 y el KAT de AES-GCM. Si
    `rt` eligió ruta hardware, valida además el vector de cifrado en esa ruta
    (AES-NI/ARM Crypto/Zkne). Ante cualquier discrepancia lanza
    `HalError(kat_failed)`.
    """
    _ = _crypto_self_test_soft()
    if rt.crypto.is_hardware():
        var key = Array[UInt8, 32](fill=UInt8(0))
        for i in range(16):
            key[i] = UInt8(i)
        var pt = Array[UInt8, 32](fill=UInt8(0))
        for i in range(16):
            pt[i] = UInt8(i * 17)
        var ct = Array[UInt8, 32](fill=UInt8(0))
        var k = aes_expand_key(CipherAlg.aes_128, key.unsafe_ptr(), 16)
        _aes_encrypt_block(rt.crypto, k, pt.unsafe_ptr(), ct.unsafe_ptr(), 0)
        guard (
            ct[0] == UInt8(0x69)
            and ct[1] == UInt8(0xC4)
            and ct[2] == UInt8(0xE0)
            and ct[3] == UInt8(0xD8)
            and ct[12] == UInt8(0x70)
            and ct[13] == UInt8(0xB4)
            and ct[14] == UInt8(0xC5)
            and ct[15] == UInt8(0x5A)
        ) else:
            raise HalError(
                HalErrorKind.kat_failed,
                "KAT AES-128 falló en la ruta hardware activa",
                -1,
            )
    return True


def aes_key(
    alg: CipherAlg,
    key: ImmPointer[UInt8, _],
    key_len: Int,
) raises HalError -> AesKey:
    """Expande una clave AES (16/24/32 bytes) a claves de ronda reutilizables.

    El contexto `AesKey` valida la longitud y aplica el horario de claves en
    tiempo constante; se reutiliza en todas las operaciones de bloque/modo.
    """
    return aes_expand_key(alg, key, key_len)


def aes_encrypt_block(
    rt: Runtime,
    key: AesKey,
    src: ImmPointer[UInt8, _],
    dst: MutPointer[UInt8, _],
) -> None:
    """Cifra un único bloque AES (16 bytes) según el plan congelado de `rt`."""
    _aes_encrypt_block(rt.crypto, key, src, dst, 0)


def aes_decrypt_block(
    rt: Runtime,
    key: AesKey,
    src: ImmPointer[UInt8, _],
    dst: MutPointer[UInt8, _],
) -> None:
    """Descifra un único bloque AES (16 bytes) según el plan de `rt`."""
    _aes_decrypt_block(rt.crypto, key, src, dst, 0)


def aes_ecb_encrypt(
    rt: Runtime,
    key: AesKey,
    src: ImmPointer[UInt8, _],
    dst: MutPointer[UInt8, _],
    n: Int,
) raises HalError:
    """AES-ECB (NIST SP 800-38A); `n` debe ser múltiplo de 16."""
    _aes_ecb_encrypt(rt.crypto, key, src, dst, n)


def aes_ecb_decrypt(
    rt: Runtime,
    key: AesKey,
    src: ImmPointer[UInt8, _],
    dst: MutPointer[UInt8, _],
    n: Int,
) raises HalError:
    """AES-ECB descifrado; `n` debe ser múltiplo de 16."""
    _aes_ecb_decrypt(rt.crypto, key, src, dst, n)


def aes_ctr(
    rt: Runtime,
    key: AesKey,
    iv: ImmPointer[UInt8, _],
    src: ImmPointer[UInt8, _],
    dst: MutPointer[UInt8, _],
    n: Int,
) raises HalError:
    """AES-CTR (NIST SP 800-38A); `iv` es el contador inicial de 16 bytes."""
    _aes_ctr(rt.crypto, key, iv, src, dst, n)


def aes_cbc_encrypt(
    rt: Runtime,
    key: AesKey,
    iv: ImmPointer[UInt8, _],
    src: ImmPointer[UInt8, _],
    dst: MutPointer[UInt8, _],
    n: Int,
) raises HalError:
    """AES-CBC cifrado; `n` debe ser múltiplo de 16."""
    _aes_cbc_encrypt(rt.crypto, key, iv, src, dst, n)


def aes_cbc_decrypt(
    rt: Runtime,
    key: AesKey,
    iv: ImmPointer[UInt8, _],
    src: ImmPointer[UInt8, _],
    dst: MutPointer[UInt8, _],
    n: Int,
) raises HalError:
    """AES-CBC descifrado; `n` debe ser múltiplo de 16."""
    _aes_cbc_decrypt(rt.crypto, key, iv, src, dst, n)


def aes_gcm_encrypt(
    rt: Runtime,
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
    """AES-GCM (NIST SP 800-38D): cifra `n` bytes y genera la etiqueta."""
    _aes_gcm_encrypt(
        rt.crypto, key, iv, iv_len, aad, aad_len, src, n, dst, tag, tag_len
    )


def aes_gcm_decrypt(
    rt: Runtime,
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
    """AES-GCM descifrado autenticado; devuelve `False` si la etiqueta falla."""
    return _aes_gcm_decrypt(
        rt.crypto, key, iv, iv_len, aad, aad_len, src, n, dst, tag, tag_len
    )


# ---------------------------------------------------------------------------
# SHA-2 / HMAC (fachada Tier 0)
# ---------------------------------------------------------------------------
def sha256(
    rt: Runtime,
    src: ImmPointer[UInt8, _],
    n: Int,
    dst: MutPointer[UInt8, _],
) raises HalError:
    """SHA-256 (FIPS 180-4) de `n` bytes; escribe 32 bytes en `dst`."""
    guard n >= 0 else:
        raise HalError(
            HalErrorKind.invalid_argument, "n negativo en sha256", -1
        )
    _sha256(rt.sha, src, n, dst)


def sha384(
    rt: Runtime,
    src: ImmPointer[UInt8, _],
    n: Int,
    dst: MutPointer[UInt8, _],
) raises HalError:
    """SHA-384 (FIPS 180-4) de `n` bytes; escribe 48 bytes en `dst`."""
    guard n >= 0 else:
        raise HalError(
            HalErrorKind.invalid_argument, "n negativo en sha384", -1
        )
    _sha384(src, n, dst)


def sha512(
    rt: Runtime,
    src: ImmPointer[UInt8, _],
    n: Int,
    dst: MutPointer[UInt8, _],
) raises HalError:
    """SHA-512 (FIPS 180-4) de `n` bytes; escribe 64 bytes en `dst`."""
    guard n >= 0 else:
        raise HalError(
            HalErrorKind.invalid_argument, "n negativo en sha512", -1
        )
    _sha512(src, n, dst)


def hmac_sha256(
    rt: Runtime,
    key: ImmPointer[UInt8, _],
    key_len: Int,
    msg: ImmPointer[UInt8, _],
    msg_len: Int,
    dst: MutPointer[UInt8, _],
) raises HalError:
    """HMAC-SHA256 (RFC 2104); escribe 32 bytes en `dst`."""
    guard key_len >= 0 and msg_len >= 0 else:
        raise HalError(
            HalErrorKind.invalid_argument, "longitud negativa en hmac_sha256", -1
        )
    _hmac_sha256(rt.sha, key, key_len, msg, msg_len, dst)


def hmac_sha512(
    rt: Runtime,
    key: ImmPointer[UInt8, _],
    key_len: Int,
    msg: ImmPointer[UInt8, _],
    msg_len: Int,
    dst: MutPointer[UInt8, _],
) raises HalError:
    """HMAC-SHA512 (RFC 2104); escribe 64 bytes en `dst`."""
    guard key_len >= 0 and msg_len >= 0 else:
        raise HalError(
            HalErrorKind.invalid_argument, "longitud negativa en hmac_sha512", -1
        )
    _hmac_sha512(key, key_len, msg, msg_len, dst)


# ---------------------------------------------------------------------------
# CSPRNG (fachada Tier 0, CTR_DRBG AES-256 SP 800-90A)
# ---------------------------------------------------------------------------
def random_bytes(
    rt: Runtime,
    dst: MutPointer[UInt8, _],
    n: Int,
) raises HalError:
    """Rellena `n` bytes con un CSPRNG CTR_DRBG sembrado del SO."""
    guard n >= 0 else:
        raise HalError(
            HalErrorKind.invalid_argument, "n negativo en random_bytes", -1
        )
    var rng = CtrDrbg.init()
    rng.seed_from_os(rt.crypto)
    rng.fill(rt.crypto, dst, n)
    rng.zeroize()


@fieldwise_init
struct Csprng(Copyable, Movable):
    """Generador CSPRNG reutilizable (CTR_DRBG AES-256, SP 800-90A)."""

    var drbg: CtrDrbg

    @staticmethod
    def init(rt: Runtime) raises HalError -> Csprng:
        """Instancia y siembra el generador desde la entropía del SO."""
        var d = CtrDrbg.init()
        d.seed_from_os(rt.crypto)
        return Csprng(drbg=d^)

    def fill(
        mut self,
        rt: Runtime,
        dst: MutPointer[UInt8, _],
        n: Int,
    ) raises HalError:
        """Escribe `n` bytes aleatorios en `dst`."""
        self.drbg.fill(rt.crypto, dst, n)

    def next_u64(mut self, rt: Runtime) raises HalError -> UInt64:
        """Devuelve 64 bits aleatorios en little-endian."""
        return self.drbg.generate_u64(rt.crypto)

    def reseed(mut self, rt: Runtime) raises HalError:
        """Renueva la entropía del generador desde el SO."""
        self.drbg.reseed_from_os(rt.crypto)

    def zeroize(mut self):
        """Borra clave, contador y estado sensible del generador."""
        self.drbg.zeroize()
