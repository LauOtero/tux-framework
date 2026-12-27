"""Benchmark criptográfico: AES/VAES, SHA-2, HMAC y CSPRNG.

Mide por operación (mínimo, mediana, p99 en ns y ciclos TSC):
- Cifrado/descifrado de bloque AES-128 (16 B).
- AES-128 CTR (GB/s y bytes/ciclo); usa VAES de 256 bits si está disponible.
- AES-128 CBC cifrado/descifrado (GB/s y bytes/ciclo).
- AES-GCM cifrado y descifrado autenticado (GB/s y bytes/ciclo).
- AES-256 GCM para verificar escalado con 14 rondas.
- SHA-256 (software vs SHA-NI), SHA-384 y SHA-512.
- HMAC-SHA256 y HMAC-SHA512.
- CSPRNG CTR_DRBG AES-256 (bytes/s y bytes/ciclo).

Compara la ruta `hardware` (AES-NI/VAES/ARM Crypto/Zkne, SHA-NI) con
`software` (bitsliced/SHA portable de tiempo constante). Imprime speedup por
mediana. Para ciclos de núcleo reales puede ejecutarse bajo
`perf stat -e cycles:u` en un entorno aislado.
"""

from std.benchmark import keep
from std.sys.intrinsics import llvm_intrinsic
from std.testing import assert_equal
from std.time import perf_counter_ns

import tux_framework.api.hal as hal
from tux_framework.crypto.params import AesKey, CipherAlg
from tux_framework.crypto.aes_soft import aes_expand_key
from tux_framework.crypto.drbg import CtrDrbg
from tux_framework.crypto.engine import CryptoPlan
from tux_framework.crypto.engine import aes_encrypt_block, aes_decrypt_block
from tux_framework.crypto.engine import aes_ctr, aes_cbc_encrypt
from tux_framework.crypto.engine import aes_gcm_encrypt, aes_gcm_decrypt
from tux_framework.crypto.sha import ShaPlan, sha256, sha384, sha512, hmac_sha256
from tux_framework.sys.fs import read_text_or_empty


@fieldwise_init
struct _Sample(Copyable, Movable):
    var ns: Int
    var cycles: Int


@fieldwise_init
struct BenchStats(Copyable, Movable):
    var ns_min: Float64
    var ns_med: Float64
    var ns_p99: Float64
    var cyc_min: Float64
    var cyc_med: Float64


@inline(.always)
def _cycles() -> UInt64:
    return llvm_intrinsic[
        "llvm.readcyclecounter", UInt64, has_side_effect=True
    ]()


def _sort_in_place(mut samples: List[Int]):
    for i in range(1, len(samples)):
        var key = samples[i]
        var j = i - 1
        while j >= 0 and samples[j] > key:
            samples[j + 1] = samples[j]
            j -= 1
        samples[j + 1] = key


def _make_pattern(n: Int) -> List[UInt8]:
    var buf = List[UInt8](length=n, fill=0)
    for i in range(n):
        buf[i] = UInt8((i * 131 + 7) & 0xFF)
    return buf^


def _cpu_model() -> String:
    var text = read_text_or_empty("/proc/cpuinfo")
    for raw in text.split("\n"):
        var line = String(raw.strip())
        if line.startswith("model name"):
            var parts = line.split(":")
            if len(parts) >= 2:
                return String(parts[1].strip())
    return String("desconocido")


def _stats(
    mut ns_samples: List[Int],
    mut cyc_samples: List[Int],
    reps: Int,
    trials: Int,
) -> BenchStats:
    _sort_in_place(ns_samples)
    _sort_in_place(cyc_samples)
    var f_reps = Float64(reps)
    return BenchStats(
        ns_min=Float64(ns_samples[0]) / f_reps,
        ns_med=Float64(ns_samples[trials // 2]) / f_reps,
        ns_p99=Float64(ns_samples[(trials * 99) // 100]) / f_reps,
        cyc_min=Float64(cyc_samples[0]) / f_reps,
        cyc_med=Float64(cyc_samples[trials // 2]) / f_reps,
    )


def _print_row(label: String, n: Int, st: BenchStats):
    var gbps = Float64(n) / st.ns_med
    var bytes_cycle = Float64(n) / st.cyc_med
    print(
        "  {} ns_min={} ns_med={} ns_p99={} | cyc_min={} cyc_med={} | {} GB/s |"
        " {} B/cyc".format(
            label,
            st.ns_min,
            st.ns_med,
            st.ns_p99,
            st.cyc_min,
            st.cyc_med,
            gbps,
            bytes_cycle,
        )
    )


# ---------------------------------------------------------------------------
# Muestras por primitiva
# ---------------------------------------------------------------------------
def _sample_block(
    plan: CryptoPlan,
    key: AesKey,
    src: List[UInt8],
    mut dst: List[UInt8],
    encrypt: Bool,
    reps: Int,
) raises -> _Sample:
    var sink = UInt64(0)
    var t0 = Int(perf_counter_ns())
    var c0 = _cycles()
    for _ in range(reps):
        if encrypt:
            aes_encrypt_block(plan, key, src.unsafe_ptr(), dst.unsafe_ptr(), 0)
        else:
            aes_decrypt_block(plan, key, src.unsafe_ptr(), dst.unsafe_ptr(), 0)
        var r = UInt64(dst[0])
        keep(r)
        sink = sink ^ r
    var c1 = _cycles()
    var t1 = Int(perf_counter_ns())
    assert_equal(sink == UInt64(0xDEADBEEF), False)
    return _Sample(ns=t1 - t0, cycles=Int(c1 - c0))


def _sample_ctr(
    plan: CryptoPlan,
    key: AesKey,
    iv: List[UInt8],
    src: List[UInt8],
    mut dst: List[UInt8],
    n: Int,
    reps: Int,
) raises -> _Sample:
    var sink = UInt64(0)
    var t0 = Int(perf_counter_ns())
    var c0 = _cycles()
    for _ in range(reps):
        aes_ctr(
            plan, key, iv.unsafe_ptr(), src.unsafe_ptr(), dst.unsafe_ptr(), n
        )
        var r = UInt64(dst[0]) if n > 0 else UInt64(0)
        keep(r)
        sink = sink ^ r
    var c1 = _cycles()
    var t1 = Int(perf_counter_ns())
    assert_equal(sink == UInt64(0xDEADBEEF), False)
    return _Sample(ns=t1 - t0, cycles=Int(c1 - c0))


def _sample_cbc(
    plan: CryptoPlan,
    key: AesKey,
    iv: List[UInt8],
    src: List[UInt8],
    mut dst: List[UInt8],
    n: Int,
    reps: Int,
) raises -> _Sample:
    var sink = UInt64(0)
    var t0 = Int(perf_counter_ns())
    var c0 = _cycles()
    for _ in range(reps):
        aes_cbc_encrypt(
            plan, key, iv.unsafe_ptr(), src.unsafe_ptr(), dst.unsafe_ptr(), n
        )
        var r = UInt64(dst[0]) if n > 0 else UInt64(0)
        keep(r)
        sink = sink ^ r
    var c1 = _cycles()
    var t1 = Int(perf_counter_ns())
    assert_equal(sink == UInt64(0xDEADBEEF), False)
    return _Sample(ns=t1 - t0, cycles=Int(c1 - c0))


def _sample_gcm(
    plan: CryptoPlan,
    key: AesKey,
    iv: List[UInt8],
    aad: List[UInt8],
    src: List[UInt8],
    mut dst: List[UInt8],
    mut tag: List[UInt8],
    n: Int,
    decrypt: Bool,
    reps: Int,
) raises -> _Sample:
    var sink = UInt64(0)
    var t0 = Int(perf_counter_ns())
    var c0 = _cycles()
    for _ in range(reps):
        if decrypt:
            var ok = aes_gcm_decrypt(
                plan,
                key,
                iv.unsafe_ptr(),
                len(iv),
                aad.unsafe_ptr(),
                len(aad),
                src.unsafe_ptr(),
                n,
                dst.unsafe_ptr(),
                tag.unsafe_ptr(),
                16,
            )
            if ok:
                sink = sink + UInt64(1)
        else:
            aes_gcm_encrypt(
                plan,
                key,
                iv.unsafe_ptr(),
                len(iv),
                aad.unsafe_ptr(),
                len(aad),
                src.unsafe_ptr(),
                n,
                dst.unsafe_ptr(),
                tag.unsafe_ptr(),
                16,
            )
            var r = UInt64(tag[0])
            keep(r)
            sink = sink ^ r
    var c1 = _cycles()
    var t1 = Int(perf_counter_ns())
    assert_equal(sink == UInt64(0xDEADBEEF), False)
    return _Sample(ns=t1 - t0, cycles=Int(c1 - c0))


def _bench_sample(
    sample_fn: Int,
    plan: CryptoPlan,
    key: AesKey,
    iv: List[UInt8],
    aad: List[UInt8],
    src: List[UInt8],
    mut dst: List[UInt8],
    mut tag: List[UInt8],
    n: Int,
    reps: Int,
    trials: Int,
) raises -> BenchStats:
    # Calentamiento
    for _ in range(3):
        if sample_fn == 0:
            _ = _sample_block(plan, key, src, dst, True, 1)
        elif sample_fn == 1:
            _ = _sample_block(plan, key, src, dst, False, 1)
        elif sample_fn == 2:
            _ = _sample_ctr(plan, key, iv, src, dst, n, 1)
        elif sample_fn == 3:
            _ = _sample_cbc(plan, key, iv, src, dst, n, 1)
        elif sample_fn == 4:
            _ = _sample_gcm(plan, key, iv, aad, src, dst, tag, n, False, 1)
        else:
            _ = _sample_gcm(plan, key, iv, aad, src, dst, tag, n, True, 1)
    var ns_samples = List[Int]()
    var cyc_samples = List[Int]()
    for _ in range(trials):
        var s = _Sample(ns=0, cycles=0)
        if sample_fn == 0:
            s = _sample_block(plan, key, src, dst, True, reps)
        elif sample_fn == 1:
            s = _sample_block(plan, key, src, dst, False, reps)
        elif sample_fn == 2:
            s = _sample_ctr(plan, key, iv, src, dst, n, reps)
        elif sample_fn == 3:
            s = _sample_cbc(plan, key, iv, src, dst, n, reps)
        elif sample_fn == 4:
            s = _sample_gcm(plan, key, iv, aad, src, dst, tag, n, False, reps)
        else:
            s = _sample_gcm(plan, key, iv, aad, src, dst, tag, n, True, reps)
        ns_samples.append(s.ns)
        cyc_samples.append(s.cycles)
    return _stats(ns_samples, cyc_samples, reps, trials)


def _bench_op(
    name: String,
    sample_fn: Int,
    hw: CryptoPlan,
    sw: CryptoPlan,
    key: AesKey,
    iv: List[UInt8],
    aad: List[UInt8],
    src: List[UInt8],
    mut dst: List[UInt8],
    mut tag: List[UInt8],
    n: Int,
    reps: Int,
    trials: Int,
    hw_available: Bool,
) raises:
    print("--- {} n={} reps={} trials={} ---".format(name, n, reps, trials))
    var st_sw = _bench_sample(
        sample_fn, sw, key, iv, aad, src, dst, tag, n, reps, trials
    )
    _print_row("software", n, st_sw)
    if hw_available:
        var st_hw = _bench_sample(
            sample_fn, hw, key, iv, aad, src, dst, tag, n, reps, trials
        )
        _print_row("hardware", n, st_hw)
        if st_hw.ns_med > 0.0:
            print(
                "  speedup hardware/software (mediana): {}x".format(
                    st_sw.ns_med / st_hw.ns_med
                )
            )
    else:
        print("  hardware no disponible en esta plataforma (se omite)")


# ---------------------------------------------------------------------------
# Muestras SHA-2, HMAC y CSPRNG
# ---------------------------------------------------------------------------
def _sample_sha256(
    plan: ShaPlan,
    src: List[UInt8],
    mut dst: List[UInt8],
    n: Int,
    reps: Int,
) raises -> _Sample:
    var sink = UInt64(0)
    var t0 = Int(perf_counter_ns())
    var c0 = _cycles()
    for _ in range(reps):
        sha256(plan, src.unsafe_ptr(), n, dst.unsafe_ptr())
        var r = UInt64(dst[0])
        keep(r)
        sink = sink ^ r
    var c1 = _cycles()
    var t1 = Int(perf_counter_ns())
    assert_equal(sink == UInt64(0xDEADBEEF), False)
    return _Sample(ns=t1 - t0, cycles=Int(c1 - c0))


def _sample_sha384(
    src: List[UInt8],
    mut dst: List[UInt8],
    n: Int,
    reps: Int,
) raises -> _Sample:
    var sink = UInt64(0)
    var t0 = Int(perf_counter_ns())
    var c0 = _cycles()
    for _ in range(reps):
        sha384(src.unsafe_ptr(), n, dst.unsafe_ptr())
        var r = UInt64(dst[0])
        keep(r)
        sink = sink ^ r
    var c1 = _cycles()
    var t1 = Int(perf_counter_ns())
    assert_equal(sink == UInt64(0xDEADBEEF), False)
    return _Sample(ns=t1 - t0, cycles=Int(c1 - c0))


def _sample_sha512(
    src: List[UInt8],
    mut dst: List[UInt8],
    n: Int,
    reps: Int,
) raises -> _Sample:
    var sink = UInt64(0)
    var t0 = Int(perf_counter_ns())
    var c0 = _cycles()
    for _ in range(reps):
        sha512(src.unsafe_ptr(), n, dst.unsafe_ptr())
        var r = UInt64(dst[0])
        keep(r)
        sink = sink ^ r
    var c1 = _cycles()
    var t1 = Int(perf_counter_ns())
    assert_equal(sink == UInt64(0xDEADBEEF), False)
    return _Sample(ns=t1 - t0, cycles=Int(c1 - c0))


def _sample_hmac256(
    plan: ShaPlan,
    key: List[UInt8],
    src: List[UInt8],
    mut dst: List[UInt8],
    n: Int,
    reps: Int,
) raises -> _Sample:
    var sink = UInt64(0)
    var t0 = Int(perf_counter_ns())
    var c0 = _cycles()
    for _ in range(reps):
        hmac_sha256(
            plan,
            key.unsafe_ptr(),
            len(key),
            src.unsafe_ptr(),
            n,
            dst.unsafe_ptr(),
        )
        var r = UInt64(dst[0])
        keep(r)
        sink = sink ^ r
    var c1 = _cycles()
    var t1 = Int(perf_counter_ns())
    assert_equal(sink == UInt64(0xDEADBEEF), False)
    return _Sample(ns=t1 - t0, cycles=Int(c1 - c0))


def _sample_drbg(
    plan: CryptoPlan,
    mut rng: CtrDrbg,
    mut dst: List[UInt8],
    n: Int,
    reps: Int,
) raises -> _Sample:
    var sink = UInt64(0)
    var t0 = Int(perf_counter_ns())
    var c0 = _cycles()
    for _ in range(reps):
        rng.fill(plan, dst.unsafe_ptr(), n)
        var r = UInt64(dst[0])
        keep(r)
        sink = sink ^ r
    var c1 = _cycles()
    var t1 = Int(perf_counter_ns())
    assert_equal(sink == UInt64(0xDEADBEEF), False)
    return _Sample(ns=t1 - t0, cycles=Int(c1 - c0))


def _measure_sha256(
    plan: ShaPlan,
    src: List[UInt8],
    mut dst: List[UInt8],
    n: Int,
    reps: Int,
    trials: Int,
) raises -> BenchStats:
    for _ in range(3):
        _ = _sample_sha256(plan, src, dst, n, 1)
    var ns_samples = List[Int]()
    var cyc_samples = List[Int]()
    for _ in range(trials):
        var s = _sample_sha256(plan, src, dst, n, reps)
        ns_samples.append(s.ns)
        cyc_samples.append(s.cycles)
    return _stats(ns_samples, cyc_samples, reps, trials)


def _measure_sha512_384(
    which: Int,
    src: List[UInt8],
    mut dst: List[UInt8],
    n: Int,
    reps: Int,
    trials: Int,
) raises -> BenchStats:
    for _ in range(3):
        if which == 384:
            _ = _sample_sha384(src, dst, n, 1)
        else:
            _ = _sample_sha512(src, dst, n, 1)
    var ns_samples = List[Int]()
    var cyc_samples = List[Int]()
    for _ in range(trials):
        var s = _Sample(ns=0, cycles=0)
        if which == 384:
            s = _sample_sha384(src, dst, n, reps)
        else:
            s = _sample_sha512(src, dst, n, reps)
        ns_samples.append(s.ns)
        cyc_samples.append(s.cycles)
    return _stats(ns_samples, cyc_samples, reps, trials)


def _measure_hmac256(
    plan: ShaPlan,
    key: List[UInt8],
    src: List[UInt8],
    mut dst: List[UInt8],
    n: Int,
    reps: Int,
    trials: Int,
) raises -> BenchStats:
    for _ in range(3):
        _ = _sample_hmac256(plan, key, src, dst, n, 1)
    var ns_samples = List[Int]()
    var cyc_samples = List[Int]()
    for _ in range(trials):
        var s = _sample_hmac256(plan, key, src, dst, n, reps)
        ns_samples.append(s.ns)
        cyc_samples.append(s.cycles)
    return _stats(ns_samples, cyc_samples, reps, trials)


def _measure_drbg(
    plan: CryptoPlan,
    mut rng: CtrDrbg,
    mut dst: List[UInt8],
    n: Int,
    reps: Int,
    trials: Int,
) raises -> BenchStats:
    for _ in range(3):
        _ = _sample_drbg(plan, rng, dst, n, 1)
    var ns_samples = List[Int]()
    var cyc_samples = List[Int]()
    for _ in range(trials):
        var s = _sample_drbg(plan, rng, dst, n, reps)
        ns_samples.append(s.ns)
        cyc_samples.append(s.cycles)
    return _stats(ns_samples, cyc_samples, reps, trials)


def main() raises:
    var rt = hal.discover()
    var hw = rt.crypto
    var hw_available = hw.is_hardware()
    var sw = CryptoPlan.software()
    print("CPU:", _cpu_model())
    print(
        "tux-framework crypto_backend:",
        hal.crypto_backend(rt),
        "has_aes_hw:",
        hal.has_aes_hw(rt),
        "has_vaes:",
        hal.has_vaes(rt),
        "has_vpclmulqdq:",
        hal.has_vpclmulqdq(rt),
    )
    print(
        "tux-framework sha_backend:",
        hal.sha_backend(rt),
        "has_sha_hw:",
        hal.has_sha_hw(rt),
    )

    # Claves AES-128 y AES-256.
    var key16 = List[UInt8](length=16, fill=0)
    for i in range(16):
        key16[i] = UInt8(i)
    var key32 = List[UInt8](length=32, fill=0)
    for i in range(32):
        key32[i] = UInt8(i)
    var k128 = aes_expand_key(CipherAlg.aes_128, key16.unsafe_ptr(), 16)
    var k256 = aes_expand_key(CipherAlg.aes_256, key32.unsafe_ptr(), 32)

    var iv = List[UInt8](length=16, fill=0)
    for i in range(16):
        iv[i] = UInt8(i + 1)
    var gcm_iv = List[UInt8](length=12, fill=3)
    var aad = _make_pattern(16)
    var blk = _make_pattern(16)
    var blk_out = List[UInt8](length=16, fill=0)
    var dummy_tag = List[UInt8](length=16, fill=0)

    # Bloque AES-128 (ECB de un bloque): cifrado y descifrado.
    _bench_op(
        "AES-128 encrypt_block",
        0,
        hw,
        sw,
        k128,
        iv,
        aad,
        blk,
        blk_out,
        dummy_tag,
        16,
        100,
        11,
        hw_available,
    )
    # Para descifrado necesitamos un bloque cifrado válido.
    aes_encrypt_block(hw, k128, blk.unsafe_ptr(), blk_out.unsafe_ptr(), 0)
    var cblk = List[UInt8](length=16, fill=0)
    for i in range(16):
        cblk[i] = blk_out[i]
    _bench_op(
        "AES-128 decrypt_block",
        1,
        hw,
        sw,
        k128,
        iv,
        aad,
        cblk,
        blk_out,
        dummy_tag,
        16,
        100,
        11,
        hw_available,
    )

    var sizes: List[Int] = [64, 1024, 16384]
    for si in range(len(sizes)):
        var n = sizes[si]
        var src = _make_pattern(n)
        var dst = List[UInt8](length=n, fill=0)
        var tag = List[UInt8](length=16, fill=0)
        var target = 65536 if n <= 4096 else n
        var reps = target // n
        if reps < 1:
            reps = 1

        _bench_op(
            "AES-128 CTR",
            2,
            hw,
            sw,
            k128,
            iv,
            aad,
            src,
            dst,
            tag,
            n,
            reps,
            9,
            hw_available,
        )
        var cbc_n = (n // 16) * 16
        if cbc_n == 0:
            cbc_n = 16
        _bench_op(
            "AES-128 CBC enc",
            3,
            hw,
            sw,
            k128,
            iv,
            aad,
            src,
            dst,
            tag,
            cbc_n,
            reps,
            9,
            hw_available,
        )
        # GCM: cifrar para obtener etiqueta válida y luego medir ambos sentidos.
        aes_gcm_encrypt(
            hw,
            k128,
            gcm_iv.unsafe_ptr(),
            12,
            aad.unsafe_ptr(),
            16,
            src.unsafe_ptr(),
            n,
            dst.unsafe_ptr(),
            tag.unsafe_ptr(),
            16,
        )
        var ct = List[UInt8](length=n, fill=0)
        for i in range(n):
            ct[i] = dst[i]
        _bench_op(
            "AES-128 GCM enc",
            4,
            hw,
            sw,
            k128,
            gcm_iv,
            aad,
            src,
            dst,
            tag,
            n,
            reps,
            9,
            hw_available,
        )
        _bench_op(
            "AES-128 GCM dec",
            5,
            hw,
            sw,
            k128,
            gcm_iv,
            aad,
            ct,
            dst,
            tag,
            n,
            reps,
            9,
            hw_available,
        )

    # AES-256 GCM (14 rondas) en 1024 B.
    var src2 = _make_pattern(1024)
    var dst2 = List[UInt8](length=1024, fill=0)
    var tag2 = List[UInt8](length=16, fill=0)
    aes_gcm_encrypt(
        hw,
        k256,
        gcm_iv.unsafe_ptr(),
        12,
        aad.unsafe_ptr(),
        16,
        src2.unsafe_ptr(),
        1024,
        dst2.unsafe_ptr(),
        tag2.unsafe_ptr(),
        16,
    )
    _bench_op(
        "AES-256 GCM enc",
        4,
        hw,
        sw,
        k256,
        gcm_iv,
        aad,
        src2,
        dst2,
        tag2,
        1024,
        64,
        9,
        hw_available,
    )

    # -----------------------------------------------------------------------
    # SHA-2, HMAC y CSPRNG
    # -----------------------------------------------------------------------
    var sha_hw = rt.sha
    var sha_available = sha_hw.is_hardware()
    var sha_sw = ShaPlan.software()
    var hash_n = 16384
    var hash_reps = 4
    var hash_trials = 9
    var msg = _make_pattern(hash_n)
    var dig = List[UInt8](length=64, fill=0)

    print(
        "--- SHA-256 n={} reps={} trials={} ---".format(
            hash_n, hash_reps, hash_trials
        )
    )
    var st_sha_sw = _measure_sha256(
        sha_sw, msg, dig, hash_n, hash_reps, hash_trials
    )
    _print_row("software", hash_n, st_sha_sw)
    if sha_available:
        var st_sha_hw = _measure_sha256(
            sha_hw, msg, dig, hash_n, hash_reps, hash_trials
        )
        _print_row("hardware", hash_n, st_sha_hw)
        if st_sha_hw.ns_med > 0.0:
            print(
                "  speedup hardware/software (mediana): {}x".format(
                    st_sha_sw.ns_med / st_sha_hw.ns_med
                )
            )
    else:
        print("  SHA-NI no disponible en este binario/CPU (se omite)")

    print(
        "--- SHA-384 n={} reps={} trials={} ---".format(
            hash_n, hash_reps, hash_trials
        )
    )
    var st_384 = _measure_sha512_384(
        384, msg, dig, hash_n, hash_reps, hash_trials
    )
    _print_row("software", hash_n, st_384)
    print(
        "--- SHA-512 n={} reps={} trials={} ---".format(
            hash_n, hash_reps, hash_trials
        )
    )
    var st_512 = _measure_sha512_384(
        512, msg, dig, hash_n, hash_reps, hash_trials
    )
    _print_row("software", hash_n, st_512)

    var hmac_key = _make_pattern(32)
    print(
        "--- HMAC-SHA256 n={} reps={} trials={} ---".format(
            hash_n, hash_reps, hash_trials
        )
    )
    var st_hmac_sw = _measure_hmac256(
        sha_sw, hmac_key, msg, dig, hash_n, hash_reps, hash_trials
    )
    _print_row("software", hash_n, st_hmac_sw)
    if sha_available:
        var st_hmac_hw = _measure_hmac256(
            sha_hw, hmac_key, msg, dig, hash_n, hash_reps, hash_trials
        )
        _print_row("hardware", hash_n, st_hmac_hw)
        if st_hmac_hw.ns_med > 0.0:
            print(
                "  speedup hardware/software (mediana): {}x".format(
                    st_hmac_sw.ns_med / st_hmac_hw.ns_med
                )
            )

    var rng_n = 1024
    var rng_reps = 8
    var rng_trials = 7
    var rnd_buf = List[UInt8](length=rng_n, fill=0)
    print(
        "--- CSPRNG CTR_DRBG AES-256 n={} reps={} trials={} ---".format(
            rng_n, rng_reps, rng_trials
        )
    )
    var rng_sw = CtrDrbg.init()
    rng_sw.seed_from_os(sw)
    var st_rng_sw = _measure_drbg(
        sw, rng_sw, rnd_buf, rng_n, rng_reps, rng_trials
    )
    _print_row("software", rng_n, st_rng_sw)
    var rng_hw = CtrDrbg.init()
    rng_hw.seed_from_os(hw)
    var st_rng_hw = _measure_drbg(
        hw, rng_hw, rnd_buf, rng_n, rng_reps, rng_trials
    )
    _print_row("hardware", rng_n, st_rng_hw)
    if st_rng_hw.ns_med > 0.0:
        print(
            "  speedup hardware/software (mediana): {}x".format(
                st_rng_sw.ns_med / st_rng_hw.ns_med
            )
        )
