"""Determinismo temporal de las rutas criptográficas AES.

Se miden lotes con dos contenidos alternando el orden por ronda para eliminar
sesgos de frecuencia/caché. El mínimo y la mediana deben coincidir dentro del
umbral (criterio estricto p99-p50<1 % en entorno aislado; aquí se valida
independencia del contenido por mínimo/mediana y se reporta p99).

Cubre:
- AES software bitsliced (S-box sin tablas): cifrado de bloque con contenido
  nulo vs pseudoaleatorio.
- AES-GCM descifrado: fallo de etiqueta en el primer byte vs el último (la
  comparación debe recorrer toda la etiqueta, sin cortocircuito).
- SHA-256 software: contenido nulo vs pseudoaleatorio en un bloque completo.
"""

from std.benchmark import keep
from std.math import max, min
from std.testing import TestSuite, assert_true
from std.time import perf_counter_ns

from tux_framework.crypto.params import AesKey, CipherAlg
from tux_framework.crypto.aes_soft import aes_expand_key, aes_encrypt_block_soft
from tux_framework.crypto.sha import ShaPlan, sha256
from tux_framework.crypto.engine import CryptoPlan, aes_gcm_decrypt


@fieldwise_init
struct _Stats(Copyable, Movable):
    var min_zero: Int
    var med_zero: Int
    var p99_zero: Int
    var min_mixed: Int
    var med_mixed: Int
    var p99_mixed: Int


def _sort_in_place(mut samples: List[Int]):
    for i in range(1, len(samples)):
        var key = samples[i]
        var j = i - 1
        while j >= 0 and samples[j] > key:
            samples[j + 1] = samples[j]
            j -= 1
        samples[j + 1] = key


def _fill_block(mut buf: List[UInt8], mixed: Bool):
    for i in range(len(buf)):
        if mixed:
            buf[i] = UInt8((i * 37 + 11) & 0xFF)
        else:
            buf[i] = UInt8(0)


def _time_soft_block(
    key: AesKey, buf: List[UInt8], batch: Int, mut sink: UInt64
) -> Int:
    var out = List[UInt8](length=16, fill=0)
    var t0 = Int(perf_counter_ns())
    for _ in range(batch):
        aes_encrypt_block_soft(key, buf.unsafe_ptr(), out.unsafe_ptr(), 0)
        var r = UInt64(out[0])
        keep(r)
        sink = sink ^ r
    var t1 = Int(perf_counter_ns())
    return t1 - t0


def _measure_soft_block(key: AesKey, batch: Int, rounds: Int) raises -> _Stats:
    var buf = List[UInt8](length=16, fill=0)
    var sink = UInt64(0)
    for _ in range(10):
        _fill_block(buf, True)
        var s1 = UInt64(0)
        _ = _time_soft_block(key, buf, 4, s1)
        sink = sink ^ s1
    var sz = List[Int]()
    var sm = List[Int]()
    for r in range(rounds):
        var tz: Int
        var tm: Int
        if (r % 2) == 0:
            _fill_block(buf, False)
            tz = _time_soft_block(key, buf, batch, sink)
            _fill_block(buf, True)
            tm = _time_soft_block(key, buf, batch, sink)
        else:
            _fill_block(buf, True)
            tm = _time_soft_block(key, buf, batch, sink)
            _fill_block(buf, False)
            tz = _time_soft_block(key, buf, batch, sink)
        sz.append(tz)
        sm.append(tm)
    assert_true(sink != UInt64(0xDEADBEEFCAFE))
    _sort_in_place(sz)
    _sort_in_place(sm)
    return _Stats(
        min_zero=sz[0],
        med_zero=sz[rounds // 2],
        p99_zero=sz[(rounds * 99) // 100],
        min_mixed=sm[0],
        med_mixed=sm[rounds // 2],
        p99_mixed=sm[(rounds * 99) // 100],
    )


def test_soft_aes_content_independence() raises:
    var keybytes = List[UInt8](length=16, fill=0)
    for i in range(16):
        keybytes[i] = UInt8(i)
    var k = aes_expand_key(CipherAlg.aes_128, keybytes.unsafe_ptr(), 16)
    var st = _measure_soft_block(k, 20, 31)
    var dmin = max(st.min_zero, st.min_mixed) - min(st.min_zero, st.min_mixed)
    var dmed = max(st.med_zero, st.med_mixed) - min(st.med_zero, st.med_mixed)
    assert_true(dmin * 50 < min(st.min_zero, st.min_mixed))
    assert_true(dmed * 20 < min(st.med_zero, st.med_mixed))
    print(
        "ct_aes soft: min {} / {} ns, med {} / {} ns, p99 {} / {} ns".format(
            st.min_zero,
            st.min_mixed,
            st.med_zero,
            st.med_mixed,
            st.p99_zero,
            st.p99_mixed,
        )
    )


def _time_gcm_verify(
    plan: CryptoPlan,
    key: AesKey,
    iv: List[UInt8],
    aad: List[UInt8],
    ct: List[UInt8],
    tag: List[UInt8],
    batch: Int,
    mut sink: UInt64,
) raises -> Int:
    var back = List[UInt8](length=len(ct), fill=0)
    var t0 = Int(perf_counter_ns())
    for _ in range(batch):
        var v = aes_gcm_decrypt(
            plan,
            key,
            iv.unsafe_ptr(),
            len(iv),
            aad.unsafe_ptr(),
            len(aad),
            ct.unsafe_ptr(),
            len(ct),
            back.unsafe_ptr(),
            tag.unsafe_ptr(),
            len(tag),
        )
        if v:
            sink = sink + UInt64(1)
    var t1 = Int(perf_counter_ns())
    return t1 - t0


def _measure_gcm_verify(
    plan: CryptoPlan,
    key: AesKey,
    iv: List[UInt8],
    aad: List[UInt8],
    ct: List[UInt8],
    tag_first: List[UInt8],
    tag_last: List[UInt8],
    batch: Int,
    rounds: Int,
) raises -> _Stats:
    var sink = UInt64(0)
    for _ in range(6):
        var s = UInt64(0)
        _ = _time_gcm_verify(plan, key, iv, aad, ct, tag_first, 2, s)
        _ = _time_gcm_verify(plan, key, iv, aad, ct, tag_last, 2, s)
        sink = sink ^ s
    var sz = List[Int]()
    var sm = List[Int]()
    for r in range(rounds):
        var tz: Int
        var tm: Int
        if (r % 2) == 0:
            tz = _time_gcm_verify(
                plan, key, iv, aad, ct, tag_first, batch, sink
            )
            tm = _time_gcm_verify(plan, key, iv, aad, ct, tag_last, batch, sink)
        else:
            tm = _time_gcm_verify(plan, key, iv, aad, ct, tag_last, batch, sink)
            tz = _time_gcm_verify(
                plan, key, iv, aad, ct, tag_first, batch, sink
            )
        sz.append(tz)
        sm.append(tm)
    assert_true(sink != UInt64(0xDEADBEEFCAFE))
    _sort_in_place(sz)
    _sort_in_place(sm)
    return _Stats(
        min_zero=sz[0],
        med_zero=sz[rounds // 2],
        p99_zero=sz[(rounds * 99) // 100],
        min_mixed=sm[0],
        med_mixed=sm[rounds // 2],
        p99_mixed=sm[(rounds * 99) // 100],
    )


def test_gcm_tag_compare_constant_time() raises:
    var plan = CryptoPlan.software()
    var keybytes = List[UInt8](length=16, fill=0)
    for i in range(16):
        keybytes[i] = UInt8(i + 1)
    var k = aes_expand_key(CipherAlg.aes_128, keybytes.unsafe_ptr(), 16)
    var iv = List[UInt8](length=12, fill=7)
    var aad = List[UInt8](length=4, fill=3)
    var ct = List[UInt8](length=16, fill=5)
    var tag_first = List[UInt8](length=16, fill=0)
    var tag_last = List[UInt8](length=16, fill=0)
    # Etiqueta con fallo en el primer byte vs fallo en el último byte.
    tag_first[0] = UInt8(0xFF)
    tag_last[15] = UInt8(0xFF)
    var st = _measure_gcm_verify(
        plan, k, iv, aad, ct, tag_first, tag_last, 8, 31
    )
    var dmin = max(st.min_zero, st.min_mixed) - min(st.min_zero, st.min_mixed)
    var dmed = max(st.med_zero, st.med_mixed) - min(st.med_zero, st.med_mixed)
    assert_true(dmin * 50 < min(st.min_zero, st.min_mixed))
    assert_true(dmed * 20 < min(st.med_zero, st.med_mixed))
    print(
        "ct_gcm tag : min {} / {} ns, med {} / {} ns, p99 {} / {} ns".format(
            st.min_zero,
            st.min_mixed,
            st.med_zero,
            st.med_mixed,
            st.p99_zero,
            st.p99_mixed,
        )
    )


def _time_sha256(
    plan: ShaPlan, buf: List[UInt8], batch: Int, mut sink: UInt64
) -> Int:
    var out = List[UInt8](length=32, fill=0)
    var t0 = Int(perf_counter_ns())
    for _ in range(batch):
        sha256(plan, buf.unsafe_ptr(), len(buf), out.unsafe_ptr())
        var r = UInt64(out[0])
        keep(r)
        sink = sink ^ r
    var t1 = Int(perf_counter_ns())
    return t1 - t0


def _measure_sha256(plan: ShaPlan, batch: Int, rounds: Int) raises -> _Stats:
    var buf = List[UInt8](length=64, fill=0)
    var sink = UInt64(0)
    for _ in range(10):
        _fill_block(buf, True)
        var s1 = UInt64(0)
        _ = _time_sha256(plan, buf, 4, s1)
        sink = sink ^ s1
    var sz = List[Int]()
    var sm = List[Int]()
    for r in range(rounds):
        var tz: Int
        var tm: Int
        if (r % 2) == 0:
            _fill_block(buf, False)
            tz = _time_sha256(plan, buf, batch, sink)
            _fill_block(buf, True)
            tm = _time_sha256(plan, buf, batch, sink)
        else:
            _fill_block(buf, True)
            tm = _time_sha256(plan, buf, batch, sink)
            _fill_block(buf, False)
            tz = _time_sha256(plan, buf, batch, sink)
        sz.append(tz)
        sm.append(tm)
    assert_true(sink != UInt64(0xDEADBEEFCAFE))
    _sort_in_place(sz)
    _sort_in_place(sm)
    return _Stats(
        min_zero=sz[0],
        med_zero=sz[rounds // 2],
        p99_zero=sz[(rounds * 99) // 100],
        min_mixed=sm[0],
        med_mixed=sm[rounds // 2],
        p99_mixed=sm[(rounds * 99) // 100],
    )


def test_soft_sha256_content_independence() raises:
    var plan = ShaPlan.software()
    var st = _measure_sha256(plan, 8, 31)
    var dmin = max(st.min_zero, st.min_mixed) - min(st.min_zero, st.min_mixed)
    var dmed = max(st.med_zero, st.med_mixed) - min(st.med_zero, st.med_mixed)
    assert_true(dmin * 50 < min(st.min_zero, st.min_mixed))
    assert_true(dmed * 20 < min(st.med_zero, st.med_mixed))
    print(
        "ct_sha256  : min {} / {} ns, med {} / {} ns, p99 {} / {} ns".format(
            st.min_zero,
            st.min_mixed,
            st.med_zero,
            st.med_mixed,
            st.p99_zero,
            st.p99_mixed,
        )
    )


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
