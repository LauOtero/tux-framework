"""Known Answer Tests de criptografía AES (FIPS-197, SP 800-38A/38D).

Cubre:
- S-box e InvS-box bitsliced para los 256 valores de byte.
- AES-128/192/256 (FIPS-197 Apéndice C) en cifrado y descifrado, en las rutas
  software y hardware disponibles.
- Modos CTR y CBC (NIST SP 800-38A).
- AES-GCM con vectores SP 800-38D (TC1..TC4) incluyendo AAD y longitudes no
  múltiplo de 16.
- GHASH: identidad y equivalencia hardware/software.
"""

from std.collections import Array
from std.testing import TestSuite, assert_equal, assert_true

from tux_framework.crypto.params import CipherAlg
from tux_framework.crypto.aes_soft import aes_expand_key
from tux_framework.crypto.aes_soft import aes_sbox_byte, sub_bytes_16, inv_sub_bytes_16
from tux_framework.crypto.engine import CryptoPlan
from tux_framework.crypto.engine import aes_ecb_encrypt, aes_ecb_decrypt
from tux_framework.crypto.engine import aes_ctr, aes_cbc_encrypt, aes_cbc_decrypt
from tux_framework.crypto.engine import aes_gcm_encrypt, aes_gcm_decrypt
from tux_framework.crypto.engine import crypto_self_test
from tux_framework.crypto.ghash import U128, block_to_poly, poly_to_block
from tux_framework.crypto.ghash import ghash_mul

comptime SBOX_HEX = "637c777bf26b6fc53001672bfed7ab76ca82c97dfa5947f0add4a2af9ca472c0b7fd9326363ff7cc34a5e5f171d8311504c723c31896059a071280e2eb27b27509832c1a1b6e5aa0523bd6b329e32f8453d100ed20fcb15b6acbbe394a4c58cfd0efaafb434d338545f9027f503c9fa851a3408f929d38f5bcb6da2110fff3d2cd0c13ec5f974417c4a77e3d645d197360814fdc222a908846eeb814de5e0bdbe0323a0a4906245cc2d3ac629195e479e7c8376d8dd54ea96c56f4ea657aae08ba78252e1ca6b4c6e8dd741f4bbd8b8a703eb5664803f60e613557b986c11d9ee1f8981169d98e949b1e87e9ce5528df8ca1890dbfe6426841992d0fb054bb16"
comptime INV_HEX = "52096ad53036a538bf40a39e81f3d7fb7ce339829b2fff87348e4344c4dee9cb547b9432a6c2233dee4c950b42fac34e082ea16628d924b2765ba2496d8bd12572f8f66486689816d4a45ccc5d65b6926c704850fdedb9da5e154657a78d9d8490d8ab008cbcd30af7e45805b8b34506d02c1e8fca3f0f02c1afbd0301138a6b3a9111414f67dcea97f2cfcef0b4e67396ac7422e7ad3585e2f937e81c75df6e47f11a711d29c5896fb7620eaa18be1bfc563e4bc6d279209adbc0fe78cd5af41fdda8338807c731b11210592780ec5f60517fa919b54a0d2de57a9f93c99cefa0e03b4dae2af5b0c8ebbb3c83539961172b047eba77d626e169146355210c7d"


def _hexval(c: UInt8) -> UInt8:
    if c >= UInt8(48) and c <= UInt8(57):
        return c - UInt8(48)
    if c >= UInt8(97):
        return c - UInt8(87)
    return c - UInt8(55)


def _hex(s: String) raises -> List[UInt8]:
    var out: List[UInt8] = []
    var i = 0
    while i + 1 < s.byte_length():
        var hi = _hexval(UInt8(ord(s[byte=i])))
        var lo = _hexval(UInt8(ord(s[byte=i + 1])))
        out.append(UInt8((hi * UInt8(16)) + lo))
        i += 2
    return out^


def _equal(a: List[UInt8], b: List[UInt8]) -> Bool:
    if len(a) != len(b):
        return False
    for i in range(len(a)):
        if a[i] != b[i]:
            return False
    return True


def _plans() -> List[CryptoPlan]:
    var p: List[CryptoPlan] = [
        CryptoPlan.software(),
        CryptoPlan.hardware(),
    ]
    return p^


def test_sbox_all_bytes() raises:
    var fwd = _hex(String(SBOX_HEX))
    var inv = _hex(String(INV_HEX))
    for x in range(256):
        assert_equal(aes_sbox_byte(UInt8(x)), fwd[x])
    # InvSubBytes sobre bloques de 16 bytes cubre los 256 valores.
    for base in range(0, 256, 16):
        var block: List[UInt8] = []
        for k in range(16):
            block.append(fwd[base + k])
        var arr = _to_block16(block)
        var invblk = inv_sub_bytes_16(arr)
        for k in range(16):
            assert_equal(invblk[k], UInt8(base + k))
    assert_equal(inv[fwd[0]], UInt8(0))


def _to_block16(x: List[UInt8]) -> Array[UInt8, 16]:
    var a = Array[UInt8, 16](fill=UInt8(0))
    for i in range(16):
        a[i] = x[i]
    return a^


def test_sub_bytes_block_matches_table() raises:
    var fwd = _hex(String(SBOX_HEX))
    var block: List[UInt8] = []
    for i in range(16):
        block.append(UInt8((i * 37 + 11) & 0xFF))
    var arr = _to_block16(block)
    var out = sub_bytes_16(arr)
    for i in range(16):
        assert_equal(out[i], fwd[block[i]])


def _check_ecb_vec(
    plan: CryptoPlan,
    alg: CipherAlg,
    key_hex: String,
    pt_hex: String,
    ct_hex: String,
) raises:
    var key = _hex(key_hex)
    var pt = _hex(pt_hex)
    var exp = _hex(ct_hex)
    var k = aes_expand_key(alg, key.unsafe_ptr(), len(key))
    var ct = List[UInt8](length=len(pt), fill=0)
    var back = List[UInt8](length=len(pt), fill=0)
    aes_ecb_encrypt(plan, k, pt.unsafe_ptr(), ct.unsafe_ptr(), len(pt))
    assert_true(_equal(ct, exp))
    aes_ecb_decrypt(plan, k, ct.unsafe_ptr(), back.unsafe_ptr(), len(pt))
    assert_true(_equal(back, pt))


def test_fips197_aes128() raises:
    var plans = _plans()
    for p in plans:
        _check_ecb_vec(
            p,
            CipherAlg.aes_128,
            "000102030405060708090a0b0c0d0e0f",
            "00112233445566778899aabbccddeeff",
            "69c4e0d86a7b0430d8cdb78070b4c55a",
        )


def test_fips197_aes192() raises:
    var plans = _plans()
    for p in plans:
        _check_ecb_vec(
            p,
            CipherAlg.aes_192,
            "000102030405060708090a0b0c0d0e0f1011121314151617",
            "00112233445566778899aabbccddeeff",
            "dda97ca4864cdfe06eaf70a0ec0d7191",
        )


def test_fips197_aes256() raises:
    var plans = _plans()
    for p in plans:
        _check_ecb_vec(
            p,
            CipherAlg.aes_256,
            "000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f",
            "00112233445566778899aabbccddeeff",
            "8ea2b7ca516745bfeafc49904b496089",
        )


def test_sp800_38a_ctr() raises:
    var key = _hex("2b7e151628aed2a6abf7158809cf4f3c")
    var iv = _hex("f0f1f2f3f4f5f6f7f8f9fafbfcfdfeff")
    var pt = _hex(
        "6bc1bee22e409f96e93d7e117393172aae2d8a571e03ac9c9eb76fac45af8e51"
        "30c81c46a35ce411e5fbc1191a0a52eff69f2445df4f9b17ad2b417be66c3710"
    )
    var exp = _hex(
        "874d6191b620e3261bef6864990db6ce9806f66b7970fdff8617187bb9fffdff"
        "5ae4df3edbd5d35e5b4f09020db03eab1e031dda2fbe03d1792170a0f3009cee"
    )
    var plans = _plans()
    for p in plans:
        var k = aes_expand_key(CipherAlg.aes_128, key.unsafe_ptr(), 16)
        var ct = List[UInt8](length=len(pt), fill=0)
        var back = List[UInt8](length=len(pt), fill=0)
        aes_ctr(
            p, k, iv.unsafe_ptr(), pt.unsafe_ptr(), ct.unsafe_ptr(), len(pt)
        )
        assert_true(_equal(ct, exp))
        aes_ctr(
            p, k, iv.unsafe_ptr(), ct.unsafe_ptr(), back.unsafe_ptr(), len(pt)
        )
        assert_true(_equal(back, pt))


def test_sp800_38a_cbc() raises:
    var key = _hex("2b7e151628aed2a6abf7158809cf4f3c")
    var iv = _hex("000102030405060708090a0b0c0d0e0f")
    var pt = _hex(
        "6bc1bee22e409f96e93d7e117393172aae2d8a571e03ac9c9eb76fac45af8e51"
        "30c81c46a35ce411e5fbc1191a0a52eff69f2445df4f9b17ad2b417be66c3710"
    )
    var exp = _hex(
        "7649abac8119b246cee98e9b12e9197d5086cb9b507219ee95db113a917678b2"
        "73bed6b8e3c1743b7116e69e222295163ff1caa1681fac09120eca307586e1a7"
    )
    var plans = _plans()
    for p in plans:
        var k = aes_expand_key(CipherAlg.aes_128, key.unsafe_ptr(), 16)
        var ct = List[UInt8](length=len(pt), fill=0)
        var back = List[UInt8](length=len(pt), fill=0)
        aes_cbc_encrypt(
            p, k, iv.unsafe_ptr(), pt.unsafe_ptr(), ct.unsafe_ptr(), len(pt)
        )
        assert_true(_equal(ct, exp))
        aes_cbc_decrypt(
            p, k, iv.unsafe_ptr(), ct.unsafe_ptr(), back.unsafe_ptr(), len(pt)
        )
        assert_true(_equal(back, pt))


def _check_gcm_vec(
    plan: CryptoPlan,
    key_hex: String,
    iv_hex: String,
    aad_hex: String,
    pt_hex: String,
    ct_hex: String,
    tag_hex: String,
) raises:
    var key = _hex(key_hex)
    var iv = _hex(iv_hex)
    var aad = _hex(aad_hex)
    var pt = _hex(pt_hex)
    var exp_ct = _hex(ct_hex)
    var exp_tag = _hex(tag_hex)
    var k = aes_expand_key(CipherAlg.aes_128, key.unsafe_ptr(), 16)
    var ct = List[UInt8](length=len(pt), fill=0)
    var tag = List[UInt8](length=16, fill=0)
    aes_gcm_encrypt(
        plan,
        k,
        iv.unsafe_ptr(),
        len(iv),
        aad.unsafe_ptr(),
        len(aad),
        pt.unsafe_ptr(),
        len(pt),
        ct.unsafe_ptr(),
        tag.unsafe_ptr(),
        16,
    )
    assert_true(_equal(ct, exp_ct))
    assert_true(_equal(tag, exp_tag))
    var back = List[UInt8](length=len(pt), fill=0)
    var valid = aes_gcm_decrypt(
        plan,
        k,
        iv.unsafe_ptr(),
        len(iv),
        aad.unsafe_ptr(),
        len(aad),
        ct.unsafe_ptr(),
        len(pt),
        back.unsafe_ptr(),
        tag.unsafe_ptr(),
        16,
    )
    assert_true(valid)
    assert_true(_equal(back, pt))


def test_sp800_38d_gcm_tc1_tc2() raises:
    var plans = _plans()
    for p in plans:
        _check_gcm_vec(
            p,
            "00000000000000000000000000000000",
            "000000000000000000000000",
            "",
            "",
            "",
            "58e2fccefa7e3061367f1d57a4e7455a",
        )
        _check_gcm_vec(
            p,
            "00000000000000000000000000000000",
            "000000000000000000000000",
            "",
            "00000000000000000000000000000000",
            "0388dace60b6a392f328c2b971b2fe78",
            "ab6e47d42cec13bdf53a67b21257bddf",
        )


def test_sp800_38d_gcm_tc3_tc4() raises:
    var plans = _plans()
    for p in plans:
        _check_gcm_vec(
            p,
            "feffe9928665731c6d6a8f9467308308",
            "cafebabefacedbaddecaf888",
            "",
            (
                "d9313225f88406e5a55909c5aff5269a86a7a9531534f7da2e4c303d8a318a72"
                "1c3c0c95956809532fcf0e2449a6b525b16aedf5aa0de657ba637b391aafd255"
            ),
            (
                "42831ec2217774244b7221b784d0d49ce3aa212f2c02a4e035c17e2329aca12e"
                "21d514b25466931c7d8f6a5aac84aa051ba30b396a0aac973d58e091473f5985"
            ),
            "4d5c2af327cd64a62cf35abd2ba6fab4",
        )
        _check_gcm_vec(
            p,
            "feffe9928665731c6d6a8f9467308308",
            "cafebabefacedbaddecaf888",
            "feedfacedeadbeeffeedfacedeadbeefabaddad2",
            (
                "d9313225f88406e5a55909c5aff5269a86a7a9531534f7da2e4c303d8a318a72"
                "1c3c0c95956809532fcf0e2449a6b525b16aedf5aa0de657ba637b39"
            ),
            (
                "42831ec2217774244b7221b784d0d49ce3aa212f2c02a4e035c17e2329aca12e"
                "21d514b25466931c7d8f6a5aac84aa051ba30b396a0aac973d58e091"
            ),
            "5bc94fbc3221a5db94fae95ae7121a47",
        )


def test_ghash_identity_and_differential() raises:
    # Identidad x * 1 = x en representación polinómica.
    var x = U128(0x0123456789ABCDEF, 0xFEDCBA9876543210)
    var one = U128(UInt64(1), UInt64(0))
    var r_soft = ghash_mul(x, one, False)
    assert_equal(r_soft.lo, x.lo)
    assert_equal(r_soft.hi, x.hi)
    var r_hw = ghash_mul(x, one, True)
    assert_equal(r_hw.lo, x.lo)
    assert_equal(r_hw.hi, x.hi)
    # Conmutatividad y equivalencia hardware/software.
    var y = U128(0xDEADBEEFCAFEBABE, 0x1111222233334444)
    var a = ghash_mul(x, y, False)
    var b = ghash_mul(y, x, False)
    assert_equal(a.lo, b.lo)
    assert_equal(a.hi, b.hi)
    var c = ghash_mul(x, y, True)
    assert_equal(a.lo, c.lo)
    assert_equal(a.hi, c.hi)
    # Conversión bloque <-> polinomio.
    var blk: List[UInt8] = [
        0,
        1,
        2,
        3,
        4,
        5,
        6,
        7,
        8,
        9,
        10,
        11,
        12,
        13,
        14,
        15,
    ]
    var arr = _to_block16(blk)
    var back = poly_to_block(block_to_poly(arr))
    for i in range(16):
        assert_equal(back[i], UInt8(i))


def test_crypto_self_test() raises:
    assert_true(crypto_self_test())


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
