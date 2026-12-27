"""Pruebas unitarias del motor criptográfico AES: validación, diferenciales y
propiedades.

- Errores tipados para longitudes de clave, tamaños de bloque, etiquetas GCM
  y parámetros negativos.
- Equivalencia hardware vs software en CTR, CBC y GCM para longitudes frontera.
- AES-192/AES-256 en modo CTR (diferencial y round-trip).
- GCM: IV de 96 bits y general, longitudes de etiqueta 4..16, detección de
  manipulación de etiqueta/cifración/AAD sin liberar texto plano.
"""

from std.collections import Array
from std.testing import TestSuite, assert_equal, assert_false, assert_true

from contracts.errors import HalError, HalErrorKind
from tux_framework.crypto.params import AesKey, CipherAlg, GCM_TAG_BYTES
from tux_framework.crypto.params import aes_zeroize, secure_zero
from tux_framework.crypto.aes_soft import aes_expand_key
from tux_framework.crypto.engine import CryptoPlan
from tux_framework.crypto.engine import aes_ecb_encrypt, aes_ecb_decrypt
from tux_framework.crypto.engine import aes_ctr, aes_cbc_encrypt, aes_cbc_decrypt
from tux_framework.crypto.engine import aes_gcm_encrypt, aes_gcm_decrypt
from tux_framework.crypto.engine import aes_encrypt_block, aes_decrypt_block
from tux_framework.crypto.engine import aes_encrypt_two_blocks, aes_decrypt_two_blocks


def _key16() -> List[UInt8]:
    return [0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15]


def _key24() -> List[UInt8]:
    var out: List[UInt8] = []
    for i in range(24):
        out.append(UInt8(i))
    return out^


def _key32() -> List[UInt8]:
    var out: List[UInt8] = []
    for i in range(32):
        out.append(UInt8(i))
    return out^


def _pattern(n: Int, seed: Int) -> List[UInt8]:
    var out = List[UInt8](length=n, fill=0)
    for i in range(n):
        out[i] = UInt8((i * 37 + seed * 11 + 7) & 0xFF)
    return out^


def _iv16(seed: Int) -> List[UInt8]:
    var out = List[UInt8](length=16, fill=0)
    for i in range(16):
        out[i] = UInt8((i + seed) & 0xFF)
    return out^


def _equal(a: List[UInt8], b: List[UInt8]) -> Bool:
    if len(a) != len(b):
        return False
    for i in range(len(a)):
        if a[i] != b[i]:
            return False
    return True


def test_key_length_validation() raises:
    var key = List[UInt8](length=32, fill=0)
    var raised = False
    try:
        _ = aes_expand_key(CipherAlg.aes_128, key.unsafe_ptr(), 15)
    except HalError as e:
        raised = e.kind == HalErrorKind.invalid_argument
    assert_true(raised)
    raised = False
    try:
        _ = aes_expand_key(CipherAlg.aes_256, key.unsafe_ptr(), 24)
    except HalError as e:
        raised = e.kind == HalErrorKind.invalid_argument
    assert_true(raised)


def test_ecb_cbc_length_validation() raises:
    var plan = CryptoPlan.software()
    var key = _key16()
    var k = aes_expand_key(CipherAlg.aes_128, key.unsafe_ptr(), 16)
    var iv = _iv16(0)
    var data = _pattern(20, 1)
    var out = List[UInt8](length=20, fill=0)

    for which in range(4):
        var raised = False
        try:
            if which == 0:
                aes_ecb_encrypt(
                    plan, k, data.unsafe_ptr(), out.unsafe_ptr(), 20
                )
            elif which == 1:
                aes_ecb_decrypt(
                    plan, k, data.unsafe_ptr(), out.unsafe_ptr(), 20
                )
            elif which == 2:
                aes_cbc_encrypt(
                    plan,
                    k,
                    iv.unsafe_ptr(),
                    data.unsafe_ptr(),
                    out.unsafe_ptr(),
                    20,
                )
            else:
                aes_cbc_decrypt(
                    plan,
                    k,
                    iv.unsafe_ptr(),
                    data.unsafe_ptr(),
                    out.unsafe_ptr(),
                    20,
                )
        except HalError as e:
            raised = e.kind == HalErrorKind.invalid_argument
        assert_true(raised)


def test_negative_lengths() raises:
    var plan = CryptoPlan.software()
    var key = _key16()
    var k = aes_expand_key(CipherAlg.aes_128, key.unsafe_ptr(), 16)
    var iv = _iv16(0)
    var data = _pattern(16, 2)
    var out = List[UInt8](length=16, fill=0)
    var raised = False
    try:
        aes_ctr(
            plan, k, iv.unsafe_ptr(), data.unsafe_ptr(), out.unsafe_ptr(), -1
        )
    except HalError as e:
        raised = e.kind == HalErrorKind.invalid_argument
    assert_true(raised)
    raised = False
    try:
        aes_ecb_encrypt(plan, k, data.unsafe_ptr(), out.unsafe_ptr(), -16)
    except HalError as e:
        raised = e.kind == HalErrorKind.invalid_argument
    assert_true(raised)


def test_ctr_boundary_lengths_soft_vs_hw() raises:
    var soft = CryptoPlan.software()
    var hw = CryptoPlan.hardware()
    var key = _key16()
    var k = aes_expand_key(CipherAlg.aes_128, key.unsafe_ptr(), 16)
    var iv = _iv16(3)
    var sizes: List[Int] = [0, 1, 15, 16, 17, 31, 32, 33, 64, 100]
    for n in sizes:
        var pt = _pattern(n, 5)
        var cs = List[UInt8](length=n, fill=0)
        var ch = List[UInt8](length=n, fill=0)
        aes_ctr(soft, k, iv.unsafe_ptr(), pt.unsafe_ptr(), cs.unsafe_ptr(), n)
        aes_ctr(hw, k, iv.unsafe_ptr(), pt.unsafe_ptr(), ch.unsafe_ptr(), n)
        assert_true(_equal(cs, ch))
        var back = List[UInt8](length=n, fill=0)
        aes_ctr(hw, k, iv.unsafe_ptr(), ch.unsafe_ptr(), back.unsafe_ptr(), n)
        assert_true(_equal(back, pt))


def test_cbc_boundary_soft_vs_hw() raises:
    var soft = CryptoPlan.software()
    var hw = CryptoPlan.hardware()
    var key = _key16()
    var k = aes_expand_key(CipherAlg.aes_128, key.unsafe_ptr(), 16)
    var iv = _iv16(7)
    var sizes: List[Int] = [0, 16, 32, 48, 64]
    for n in sizes:
        var pt = _pattern(n, 9)
        var cs = List[UInt8](length=n, fill=0)
        var ch = List[UInt8](length=n, fill=0)
        aes_cbc_encrypt(
            soft, k, iv.unsafe_ptr(), pt.unsafe_ptr(), cs.unsafe_ptr(), n
        )
        aes_cbc_encrypt(
            hw, k, iv.unsafe_ptr(), pt.unsafe_ptr(), ch.unsafe_ptr(), n
        )
        assert_true(_equal(cs, ch))
        var back = List[UInt8](length=n, fill=0)
        aes_cbc_decrypt(
            hw, k, iv.unsafe_ptr(), ch.unsafe_ptr(), back.unsafe_ptr(), n
        )
        assert_true(_equal(back, pt))


def test_ctr_aes192_aes256_soft_vs_hw() raises:
    var soft = CryptoPlan.software()
    var hw = CryptoPlan.hardware()
    var iv = _iv16(11)
    var pt = _pattern(48, 13)

    var key192 = _key24()
    var k192 = aes_expand_key(CipherAlg.aes_192, key192.unsafe_ptr(), 24)
    var cs192 = List[UInt8](length=48, fill=0)
    var ch192 = List[UInt8](length=48, fill=0)
    aes_ctr(
        soft, k192, iv.unsafe_ptr(), pt.unsafe_ptr(), cs192.unsafe_ptr(), 48
    )
    aes_ctr(hw, k192, iv.unsafe_ptr(), pt.unsafe_ptr(), ch192.unsafe_ptr(), 48)
    assert_true(_equal(cs192, ch192))
    var back192 = List[UInt8](length=48, fill=0)
    aes_ctr(
        hw, k192, iv.unsafe_ptr(), ch192.unsafe_ptr(), back192.unsafe_ptr(), 48
    )
    assert_true(_equal(back192, pt))

    var key256 = _key32()
    var k256 = aes_expand_key(CipherAlg.aes_256, key256.unsafe_ptr(), 32)
    var cs256 = List[UInt8](length=48, fill=0)
    var ch256 = List[UInt8](length=48, fill=0)
    aes_ctr(
        soft, k256, iv.unsafe_ptr(), pt.unsafe_ptr(), cs256.unsafe_ptr(), 48
    )
    aes_ctr(hw, k256, iv.unsafe_ptr(), pt.unsafe_ptr(), ch256.unsafe_ptr(), 48)
    assert_true(_equal(cs256, ch256))
    var back256 = List[UInt8](length=48, fill=0)
    aes_ctr(
        hw, k256, iv.unsafe_ptr(), ch256.unsafe_ptr(), back256.unsafe_ptr(), 48
    )
    assert_true(_equal(back256, pt))


def test_gcm_parameter_validation() raises:
    var plan = CryptoPlan.software()
    var key = _key16()
    var k = aes_expand_key(CipherAlg.aes_128, key.unsafe_ptr(), 16)
    var iv = List[UInt8](length=12, fill=0)
    var aad = List[UInt8](length=4, fill=0)
    var src = _pattern(16, 1)
    var dst = List[UInt8](length=16, fill=0)
    var tag = List[UInt8](length=16, fill=0)

    # tag_len fuera de rango
    for tl in range(2):
        var bad_len = 3 if tl == 0 else 17
        var raised = False
        try:
            aes_gcm_encrypt(
                plan,
                k,
                iv.unsafe_ptr(),
                12,
                aad.unsafe_ptr(),
                4,
                src.unsafe_ptr(),
                16,
                dst.unsafe_ptr(),
                tag.unsafe_ptr(),
                bad_len,
            )
        except HalError as e:
            raised = e.kind == HalErrorKind.invalid_argument
        assert_true(raised)

    # IV vacío
    var raised_iv = False
    try:
        aes_gcm_encrypt(
            plan,
            k,
            iv.unsafe_ptr(),
            0,
            aad.unsafe_ptr(),
            4,
            src.unsafe_ptr(),
            16,
            dst.unsafe_ptr(),
            tag.unsafe_ptr(),
            16,
        )
    except HalError as e:
        raised_iv = e.kind == HalErrorKind.invalid_argument
    assert_true(raised_iv)


def test_gcm_tamper_detection() raises:
    var soft = CryptoPlan.software()
    var hw = CryptoPlan.hardware()
    var key = _key16()
    var k = aes_expand_key(CipherAlg.aes_128, key.unsafe_ptr(), 16)
    var iv = List[UInt8](length=12, fill=0)
    for i in range(12):
        iv[i] = UInt8(i + 1)
    var aad = _pattern(20, 4)
    var pt = _pattern(37, 6)
    var ct = List[UInt8](length=37, fill=0)
    var tag = List[UInt8](length=16, fill=0)
    aes_gcm_encrypt(
        soft,
        k,
        iv.unsafe_ptr(),
        12,
        aad.unsafe_ptr(),
        20,
        pt.unsafe_ptr(),
        37,
        ct.unsafe_ptr(),
        tag.unsafe_ptr(),
        16,
    )
    # Hardware debe reproducir exactamente el mismo cifrado y etiqueta.
    var ct_hw = List[UInt8](length=37, fill=0)
    var tag_hw = List[UInt8](length=16, fill=0)
    aes_gcm_encrypt(
        hw,
        k,
        iv.unsafe_ptr(),
        12,
        aad.unsafe_ptr(),
        20,
        pt.unsafe_ptr(),
        37,
        ct_hw.unsafe_ptr(),
        tag_hw.unsafe_ptr(),
        16,
    )
    assert_true(_equal(ct, ct_hw))
    assert_true(_equal(tag, tag_hw))

    # Manipular la etiqueta: debe fallar sin escribir dst.
    var bad_tag = List[UInt8](length=16, fill=0)
    for i in range(16):
        bad_tag[i] = tag[i]
    bad_tag[15] = bad_tag[15] ^ UInt8(1)
    var dst = List[UInt8](length=37, fill=UInt8(0xAA))
    var ok = aes_gcm_decrypt(
        soft,
        k,
        iv.unsafe_ptr(),
        12,
        aad.unsafe_ptr(),
        20,
        ct.unsafe_ptr(),
        37,
        dst.unsafe_ptr(),
        bad_tag.unsafe_ptr(),
        16,
    )
    assert_false(ok)
    for i in range(37):
        assert_equal(dst[i], UInt8(0xAA))

    # Manipular el cifrado (bit flip): debe fallar.
    var bad_ct = List[UInt8](length=37, fill=0)
    for i in range(37):
        bad_ct[i] = ct[i]
    bad_ct[0] = bad_ct[0] ^ UInt8(0x80)
    ok = aes_gcm_decrypt(
        soft,
        k,
        iv.unsafe_ptr(),
        12,
        aad.unsafe_ptr(),
        20,
        bad_ct.unsafe_ptr(),
        37,
        dst.unsafe_ptr(),
        tag.unsafe_ptr(),
        16,
    )
    assert_false(ok)

    # Manipular el AAD: debe fallar.
    var bad_aad = List[UInt8](length=20, fill=0)
    for i in range(20):
        bad_aad[i] = aad[i]
    bad_aad[5] = bad_aad[5] ^ UInt8(2)
    ok = aes_gcm_decrypt(
        soft,
        k,
        iv.unsafe_ptr(),
        12,
        bad_aad.unsafe_ptr(),
        20,
        ct.unsafe_ptr(),
        37,
        dst.unsafe_ptr(),
        tag.unsafe_ptr(),
        16,
    )
    assert_false(ok)


def test_gcm_general_iv_and_tag_lengths() raises:
    var soft = CryptoPlan.software()
    var hw = CryptoPlan.hardware()
    var key = _key16()
    var k = aes_expand_key(CipherAlg.aes_128, key.unsafe_ptr(), 16)
    var iv = _iv16(5)  # IV de 16 bytes: ruta general de J0
    var aad = _pattern(13, 2)
    var pt = _pattern(33, 8)
    var tag_lens: List[Int] = [4, 8, 12, 16]
    for tl in tag_lens:
        var cs = List[UInt8](length=33, fill=0)
        var ch = List[UInt8](length=33, fill=0)
        var ts = List[UInt8](length=tl, fill=0)
        var th = List[UInt8](length=tl, fill=0)
        aes_gcm_encrypt(
            soft,
            k,
            iv.unsafe_ptr(),
            16,
            aad.unsafe_ptr(),
            13,
            pt.unsafe_ptr(),
            33,
            cs.unsafe_ptr(),
            ts.unsafe_ptr(),
            tl,
        )
        aes_gcm_encrypt(
            hw,
            k,
            iv.unsafe_ptr(),
            16,
            aad.unsafe_ptr(),
            13,
            pt.unsafe_ptr(),
            33,
            ch.unsafe_ptr(),
            th.unsafe_ptr(),
            tl,
        )
        assert_true(_equal(cs, ch))
        assert_true(_equal(ts, th))
        var back = List[UInt8](length=33, fill=0)
        var ok = aes_gcm_decrypt(
            hw,
            k,
            iv.unsafe_ptr(),
            16,
            aad.unsafe_ptr(),
            13,
            ch.unsafe_ptr(),
            33,
            back.unsafe_ptr(),
            th.unsafe_ptr(),
            tl,
        )
        assert_true(ok)
        assert_true(_equal(back, pt))


def test_gcm_empty_and_unaligned_lengths() raises:
    var soft = CryptoPlan.software()
    var hw = CryptoPlan.hardware()
    var key = _key16()
    var k = aes_expand_key(CipherAlg.aes_128, key.unsafe_ptr(), 16)
    var iv = List[UInt8](length=12, fill=9)
    var aad = _pattern(1, 1)
    var sizes: List[Int] = [0, 1, 15, 16, 17, 31, 33]
    for n in sizes:
        var pt = _pattern(n, 3)
        var cs = List[UInt8](length=n, fill=0)
        var ch = List[UInt8](length=n, fill=0)
        var ts = List[UInt8](length=16, fill=0)
        var th = List[UInt8](length=16, fill=0)
        aes_gcm_encrypt(
            soft,
            k,
            iv.unsafe_ptr(),
            12,
            aad.unsafe_ptr(),
            1,
            pt.unsafe_ptr(),
            n,
            cs.unsafe_ptr(),
            ts.unsafe_ptr(),
            16,
        )
        aes_gcm_encrypt(
            hw,
            k,
            iv.unsafe_ptr(),
            12,
            aad.unsafe_ptr(),
            1,
            pt.unsafe_ptr(),
            n,
            ch.unsafe_ptr(),
            th.unsafe_ptr(),
            16,
        )
        assert_true(_equal(cs, ch))
        assert_true(_equal(ts, th))
        var back = List[UInt8](length=n, fill=0)
        var ok = aes_gcm_decrypt(
            hw,
            k,
            iv.unsafe_ptr(),
            12,
            aad.unsafe_ptr(),
            1,
            ch.unsafe_ptr(),
            n,
            back.unsafe_ptr(),
            th.unsafe_ptr(),
            16,
        )
        assert_true(ok)
        assert_true(_equal(back, pt))


def test_key_hygiene_zeroize() raises:
    var key = _key16()
    var k = aes_expand_key(CipherAlg.aes_128, key.unsafe_ptr(), 16)
    var nonzero = False
    for i in range(60):
        if k.words[i] != UInt32(0):
            nonzero = True
    assert_true(nonzero)
    aes_zeroize(k)
    for i in range(60):
        assert_equal(k.words[i], UInt32(0))
    var buf = _pattern(16, 1)
    secure_zero(buf.unsafe_ptr(), 16)
    for i in range(16):
        assert_equal(buf[i], UInt8(0))


def _two_block_check(alg: CipherAlg, key_len: Int, seed: Int) raises:
    var key = List[UInt8](length=key_len, fill=0)
    for i in range(key_len):
        key[i] = UInt8((i * 5 + seed) & 0xFF)
    var k = aes_expand_key(alg, key.unsafe_ptr(), key_len)
    var pt = _pattern(32, seed)
    var plans = List[CryptoPlan]()
    plans.append(CryptoPlan.software())
    plans.append(CryptoPlan.hardware())
    for plan in plans:
        var single = List[UInt8](length=32, fill=0)
        var pair = List[UInt8](length=32, fill=0)
        aes_encrypt_block(plan, k, pt.unsafe_ptr(), single.unsafe_ptr(), 0)
        aes_encrypt_block(plan, k, pt.unsafe_ptr(), single.unsafe_ptr(), 16)
        aes_encrypt_two_blocks(plan, k, pt.unsafe_ptr(), pair.unsafe_ptr(), 0)
        assert_true(_equal(single, pair))
        var back1 = List[UInt8](length=32, fill=0)
        var back2 = List[UInt8](length=32, fill=0)
        aes_decrypt_block(plan, k, pair.unsafe_ptr(), back1.unsafe_ptr(), 0)
        aes_decrypt_block(plan, k, pair.unsafe_ptr(), back1.unsafe_ptr(), 16)
        aes_decrypt_two_blocks(plan, k, pair.unsafe_ptr(), back2.unsafe_ptr(), 0)
        assert_true(_equal(back1, back2))
        assert_true(_equal(back2, pt))


def test_two_block_paths_differential() raises:
    _two_block_check(CipherAlg.aes_128, 16, 3)
    _two_block_check(CipherAlg.aes_192, 24, 5)
    _two_block_check(CipherAlg.aes_256, 32, 7)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
