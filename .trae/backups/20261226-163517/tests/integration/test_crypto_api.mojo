"""Pruebas de integración de la fachada Tier 0 de criptografía.

Verifica que `hal.discover()` congela el plan criptográfico, que la fachada
selecciona la ruta coherente con las capacidades detectadas y que las
operaciones AES (CTR, CBC, GCM) y la autoprueba funcionan sobre el `Runtime`.
"""

from std.testing import TestSuite, assert_false, assert_true

import tux_framework.api.hal as hal
from contracts.errors import HalError, HalErrorKind
from tux_framework.crypto.params import CipherAlg
from tux_framework.crypto.engine import CryptoBackend


def _key() -> List[UInt8]:
    var out: List[UInt8] = []
    for i in range(16):
        out.append(UInt8(i))
    return out^


def _data(n: Int) -> List[UInt8]:
    var out = List[UInt8](length=n, fill=0)
    for i in range(n):
        out[i] = UInt8((i * 29 + 3) & 0xFF)
    return out^


def _equal(a: List[UInt8], b: List[UInt8]) -> Bool:
    for i in range(len(a)):
        if a[i] != b[i]:
            return False
    return True


def test_crypto_plan_and_self_test() raises:
    var rt = hal.discover()
    var backend = hal.crypto_backend(rt)
    var is_hw = hal.has_aes_hw(rt)
    # El backend hardware y la bandera deben ser coherentes.
    if backend == CryptoBackend.soft:
        assert_false(is_hw)
    else:
        assert_true(is_hw)
    assert_true(
        backend == CryptoBackend.soft
        or backend == CryptoBackend.x86_aesni
        or backend == CryptoBackend.x86_vaes
        or backend == CryptoBackend.arm_crypto
        or backend == CryptoBackend.riscv_zkne
    )
    assert_true(hal.crypto_self_test(rt))


def test_aes_key_and_invalid_length() raises:
    var key = _key()
    var k = hal.aes_key(CipherAlg.aes_128, key.unsafe_ptr(), 16)
    assert_true(k.rounds == 10)
    var raised = False
    try:
        _ = hal.aes_key(CipherAlg.aes_128, key.unsafe_ptr(), 8)
    except HalError as e:
        raised = e.kind == HalErrorKind.invalid_argument
    assert_true(raised)


def test_aes_ctr_cbc_facade() raises:
    var rt = hal.discover()
    var key = _key()
    var k = hal.aes_key(CipherAlg.aes_128, key.unsafe_ptr(), 16)
    var iv = List[UInt8](length=16, fill=1)
    var pt = _data(64)
    var ct = List[UInt8](length=64, fill=0)
    var back = List[UInt8](length=64, fill=0)

    hal.aes_ctr(rt, k, iv.unsafe_ptr(), pt.unsafe_ptr(), ct.unsafe_ptr(), 64)
    hal.aes_ctr(rt, k, iv.unsafe_ptr(), ct.unsafe_ptr(), back.unsafe_ptr(), 64)
    assert_true(_equal(back, pt))

    var cbc_ct = List[UInt8](length=64, fill=0)
    var cbc_back = List[UInt8](length=64, fill=0)
    hal.aes_cbc_encrypt(
        rt, k, iv.unsafe_ptr(), pt.unsafe_ptr(), cbc_ct.unsafe_ptr(), 64
    )
    hal.aes_cbc_decrypt(
        rt, k, iv.unsafe_ptr(), cbc_ct.unsafe_ptr(), cbc_back.unsafe_ptr(), 64
    )
    assert_true(_equal(cbc_back, pt))


def test_aes_gcm_facade_and_tamper() raises:
    var rt = hal.discover()
    var key = _key()
    var k = hal.aes_key(CipherAlg.aes_128, key.unsafe_ptr(), 16)
    var iv = List[UInt8](length=12, fill=2)
    var aad = _data(7)
    var pt = _data(33)
    var ct = List[UInt8](length=33, fill=0)
    var tag = List[UInt8](length=16, fill=0)
    hal.aes_gcm_encrypt(
        rt,
        k,
        iv.unsafe_ptr(),
        12,
        aad.unsafe_ptr(),
        7,
        pt.unsafe_ptr(),
        33,
        ct.unsafe_ptr(),
        tag.unsafe_ptr(),
        16,
    )
    var back = List[UInt8](length=33, fill=0)
    var ok = hal.aes_gcm_decrypt(
        rt,
        k,
        iv.unsafe_ptr(),
        12,
        aad.unsafe_ptr(),
        7,
        ct.unsafe_ptr(),
        33,
        back.unsafe_ptr(),
        tag.unsafe_ptr(),
        16,
    )
    assert_true(ok)
    assert_true(_equal(back, pt))

    var bad = List[UInt8](length=16, fill=0)
    for i in range(16):
        bad[i] = tag[i]
    bad[0] = bad[0] ^ UInt8(4)
    var dst = List[UInt8](length=33, fill=0)
    ok = hal.aes_gcm_decrypt(
        rt,
        k,
        iv.unsafe_ptr(),
        12,
        aad.unsafe_ptr(),
        7,
        ct.unsafe_ptr(),
        33,
        dst.unsafe_ptr(),
        bad.unsafe_ptr(),
        16,
    )
    assert_false(ok)


def test_diagnose_reports_crypto() raises:
    var rt = hal.discover()
    var report = hal.diagnose(rt)
    assert_true("crypto=" in report)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
