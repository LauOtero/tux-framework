"""KAT de SHA-256/384/512 (FIPS 180-4) y HMAC (RFC 4231).

Se ejercitan tanto el plan software portable como el plan hardware (SHA-NI)
cuando el binario se compila con ``-Dsha_ni=true`` y ``+sha``.
"""

from std.testing import TestSuite, assert_true

from tux_framework.crypto.sha import (
    Sha256,
    Sha512,
    ShaPlan,
    hmac_sha256,
    hmac_sha512,
    sha256,
    sha384,
    sha512,
)


def _hex_val(c: UInt8) -> UInt8:
    if c >= UInt8(0x30) and c <= UInt8(0x39):
        return c - UInt8(0x30)
    if c >= UInt8(0x61) and c <= UInt8(0x66):
        return c - UInt8(0x61) + UInt8(10)
    return UInt8(0)


def _hex(s: String) raises -> List[UInt8]:
    var out = List[UInt8](length=s.byte_length() // 2, fill=0)
    for i in range(len(out)):
        var hi = _hex_val(UInt8(ord(s[byte=2 * i])))
        var lo = _hex_val(UInt8(ord(s[byte=2 * i + 1])))
        out[i] = (hi << UInt8(4)) | lo
    return out^


def _bytes_of(s: String) raises -> List[UInt8]:
    var out = List[UInt8](length=s.byte_length(), fill=0)
    for i in range(s.byte_length()):
        out[i] = UInt8(ord(s[byte=i]))
    return out^


def _repeat(n: Int, value: UInt8) -> List[UInt8]:
    var out = List[UInt8](length=n, fill=0)
    for i in range(n):
        out[i] = value
    return out^


def _assert_hex(got: List[UInt8], n: Int, expected: String) raises:
    var exp = _hex(expected)
    assert_true(n == len(exp))
    for i in range(n):
        assert_true(got[i] == exp[i])


def _check_sha256(plan: ShaPlan, msg: List[UInt8], expected: String) raises:
    var dst = List[UInt8](length=32, fill=0)
    sha256(plan, msg.unsafe_ptr(), len(msg), dst.unsafe_ptr())
    _assert_hex(dst, 32, expected)


def _check_sha384(msg: List[UInt8], expected: String) raises:
    var dst = List[UInt8](length=48, fill=0)
    sha384(msg.unsafe_ptr(), len(msg), dst.unsafe_ptr())
    _assert_hex(dst, 48, expected)


def _check_sha512(msg: List[UInt8], expected: String) raises:
    var dst = List[UInt8](length=64, fill=0)
    sha512(msg.unsafe_ptr(), len(msg), dst.unsafe_ptr())
    _assert_hex(dst, 64, expected)


def _check_hmac256(
    plan: ShaPlan,
    key: List[UInt8],
    msg: List[UInt8],
    expected: String,
) raises:
    var dst = List[UInt8](length=32, fill=0)
    hmac_sha256(
        plan,
        key.unsafe_ptr(),
        len(key),
        msg.unsafe_ptr(),
        len(msg),
        dst.unsafe_ptr(),
    )
    _assert_hex(dst, 32, expected)


def _check_hmac512(
    key: List[UInt8],
    msg: List[UInt8],
    expected: String,
) raises:
    var dst = List[UInt8](length=64, fill=0)
    hmac_sha512(
        key.unsafe_ptr(),
        len(key),
        msg.unsafe_ptr(),
        len(msg),
        dst.unsafe_ptr(),
    )
    _assert_hex(dst, 64, expected)


def test_sha256_fips180_4() raises:
    var plans = List[ShaPlan]()
    plans.append(ShaPlan.software())
    plans.append(ShaPlan.hardware())
    var empty = _bytes_of("")
    var abc = _bytes_of("abc")
    var two = _bytes_of(
        "abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq"
    )
    for p in plans:
        _check_sha256(
            p,
            empty,
            "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855",
        )
        _check_sha256(
            p,
            abc,
            "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad",
        )
        _check_sha256(
            p,
            two,
            "248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1",
        )


def test_sha384_and_sha512_fips180_4() raises:
    var abc = _bytes_of("abc")
    var empty = _bytes_of("")
    _check_sha384(
        abc,
        "cb00753f45a35e8bb5a03d699ac65007272c32ab0eded1631a8b605a43ff5bed"
        "8086072ba1e7cc2358baeca134c825a7",
    )
    _check_sha512(
        abc,
        "ddaf35a193617abacc417349ae20413112e6fa4e89a97ea20a9eeee64b55d39a"
        "2192992a274fc1a836ba3c23a3feebbd454d4423643ce80e2a9ac94fa54ca49f",
    )
    _check_sha512(
        empty,
        "cf83e1357eefb8bdf1542850d66d8007d620e4050b5715dc83f4a921d36ce9ce"
        "47d0d13c5d85f2b0ff8318d2877eec2f63b931bd47417a81a538327af927da3e",
    )


def test_hmac_rfc4231() raises:
    var plans = List[ShaPlan]()
    plans.append(ShaPlan.software())
    plans.append(ShaPlan.hardware())
    var key20 = _repeat(20, UInt8(0x0B))
    var jefe = _bytes_of("Jefe")
    var long_key = _repeat(131, UInt8(0xAA))
    var hi = _bytes_of("Hi There")
    var whats = _bytes_of("what do ya want for nothing?")
    var larger = _bytes_of(
        "Test Using Larger Than Block-Size Key - Hash Key First"
    )
    for p in plans:
        _check_hmac256(
            p,
            key20,
            hi,
            "b0344c61d8db38535ca8afceaf0bf12b881dc200c9833da726e9376c2e32cff7",
        )
        _check_hmac256(
            p,
            jefe,
            whats,
            "5bdcc146bf60754e6a042426089575c75a003f089d2739839dec58b964ec3843",
        )
        _check_hmac256(
            p,
            long_key,
            larger,
            "60e431591ee0b67f0d8a26aacbf5b77f8e0bc6213728c5140546040f0ee37f54",
        )
    _check_hmac512(
        key20,
        hi,
        "87aa7cdea5ef619d4ff0b4241a1d6cb02379f4e2ce4ec2787ad0b30545e17cde"
        "daa833b7d6b8a702038b274eaea3f4e4be9d914eeb61f1702e696c203a126854",
    )
    _check_hmac512(
        jefe,
        whats,
        "164b7a7bfcf819e2e395fbe73b56e0a387bd64222e831fd610270cd7ea250554"
        "9758bf75c05a994a6d034f65f8f0e6fdcaeab1a34d4a6b4b636e070a38bce737",
    )
    _check_hmac512(
        long_key,
        larger,
        "80b24263c7c1a3ebb71493c1dd7be8b49b46d1f41b4aeec1121b013783f8f352"
        "6b56d037e05f2598bd0fd2215d6a1e5295e64f73f63f0aec8b915a985d786598",
    )


def test_sha256_streaming_matches_oneshot() raises:
    var msg = List[UInt8](length=137, fill=0)
    for i in range(len(msg)):
        msg[i] = UInt8((i * 37 + 11) & 0xFF)
    var plan = ShaPlan.software()
    var one = List[UInt8](length=32, fill=0)
    sha256(plan, msg.unsafe_ptr(), len(msg), one.unsafe_ptr())
    var ctx = Sha256.init()
    var off = 0
    while off < len(msg):
        var chunk = 7
        if off + chunk > len(msg):
            chunk = len(msg) - off
        ctx.update(plan, msg.unsafe_ptr().unsafe_offset(off), chunk)
        off += chunk
    var streamed = List[UInt8](length=32, fill=0)
    ctx.finish(plan, streamed.unsafe_ptr())
    for i in range(32):
        assert_true(streamed[i] == one[i])


def test_sha512_streaming_matches_oneshot() raises:
    var msg = List[UInt8](length=259, fill=0)
    for i in range(len(msg)):
        msg[i] = UInt8((i * 53 + 17) & 0xFF)
    var one = List[UInt8](length=64, fill=0)
    sha512(msg.unsafe_ptr(), len(msg), one.unsafe_ptr())
    var ctx = Sha512.init()
    var off = 0
    while off < len(msg):
        var chunk = 13
        if off + chunk > len(msg):
            chunk = len(msg) - off
        ctx.update(msg.unsafe_ptr().unsafe_offset(off), chunk)
        off += chunk
    var streamed = List[UInt8](length=64, fill=0)
    ctx.finish(streamed.unsafe_ptr())
    for i in range(64):
        assert_true(streamed[i] == one[i])


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
