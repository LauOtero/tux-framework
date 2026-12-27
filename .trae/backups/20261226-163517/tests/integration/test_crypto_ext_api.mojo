"""Integración de la fachada Tier 0 extendida: SHA-2, HMAC y CSPRNG.

Verifica el cableado de ``Runtime.sha``, las funciones públicas nuevas de
``hal.mojo`` y la coherencia entre capacidades detectadas y planes congelados.
"""

from std.testing import TestSuite, assert_false, assert_true

import tux_framework.api.hal as hal
from contracts.capabilities import CapabilitySet
from contracts.errors import HalError, HalErrorKind
from tux_framework.crypto.sha import ShaPath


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


def _assert_digest(got: List[UInt8], expected: String) raises:
    var exp = _hex(expected)
    for i in range(len(exp)):
        assert_true(got[i] == exp[i])


def test_runtime_sha_plan_and_capabilities() raises:
    var rt = hal.discover()
    var caps = rt.graph.first_cpu().caps
    assert_true(hal.has_vaes(rt) == caps.has(CapabilitySet.VAES))
    assert_true(hal.has_vpclmulqdq(rt) == caps.has(CapabilitySet.VPCLMUL))
    var path = hal.sha_backend(rt)
    assert_true(
        path == ShaPath.software or path == ShaPath.sha_ni
    )
    assert_true(hal.has_sha_hw(rt) == (path == ShaPath.sha_ni))
    assert_true("sha=" in hal.diagnose(rt))
    assert_true(hal.crypto_self_test(rt))


def test_sha_and_hmac_facade_vectors() raises:
    var rt = hal.discover()
    var msg = _bytes_of("abc")
    var digest = List[UInt8](length=64, fill=0)

    hal.sha256(rt, msg.unsafe_ptr(), 3, digest.unsafe_ptr())
    _assert_digest(
        digest,
        "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad",
    )
    hal.sha384(rt, msg.unsafe_ptr(), 3, digest.unsafe_ptr())
    _assert_digest(
        digest,
        "cb00753f45a35e8bb5a03d699ac65007272c32ab0eded1631a8b605a43ff5bed"
        "8086072ba1e7cc2358baeca134c825a7",
    )
    hal.sha512(rt, msg.unsafe_ptr(), 3, digest.unsafe_ptr())
    _assert_digest(
        digest,
        "ddaf35a193617abacc417349ae20413112e6fa4e89a97ea20a9eeee64b55d39a"
        "2192992a274fc1a836ba3c23a3feebbd454d4423643ce80e2a9ac94fa54ca49f",
    )

    var key = _bytes_of("Jefe")
    var whats = _bytes_of("what do ya want for nothing?")
    hal.hmac_sha256(
        rt,
        key.unsafe_ptr(),
        len(key),
        whats.unsafe_ptr(),
        len(whats),
        digest.unsafe_ptr(),
    )
    _assert_digest(
        digest,
        "5bdcc146bf60754e6a042426089575c75a003f089d2739839dec58b964ec3843",
    )
    hal.hmac_sha512(
        rt,
        key.unsafe_ptr(),
        len(key),
        whats.unsafe_ptr(),
        len(whats),
        digest.unsafe_ptr(),
    )
    _assert_digest(
        digest,
        "164b7a7bfcf819e2e395fbe73b56e0a387bd64222e831fd610270cd7ea250554"
        "9758bf75c05a994a6d034f65f8f0e6fdcaeab1a34d4a6b4b636e070a38bce737",
    )


def test_facade_negative_lengths_raise() raises:
    var rt = hal.discover()
    var src = List[UInt8](length=8, fill=1)
    var dst = List[UInt8](length=64, fill=0)
    var raised = 0
    try:
        hal.sha256(rt, src.unsafe_ptr(), -1, dst.unsafe_ptr())
    except HalError as e:
        if e.kind == HalErrorKind.invalid_argument:
            raised += 1
    try:
        hal.sha512(rt, src.unsafe_ptr(), -1, dst.unsafe_ptr())
    except HalError as e:
        if e.kind == HalErrorKind.invalid_argument:
            raised += 1
    try:
        hal.hmac_sha256(rt, src.unsafe_ptr(), -1, src.unsafe_ptr(), 1, dst.unsafe_ptr())
    except HalError as e:
        if e.kind == HalErrorKind.invalid_argument:
            raised += 1
    try:
        hal.hmac_sha512(rt, src.unsafe_ptr(), 1, src.unsafe_ptr(), -1, dst.unsafe_ptr())
    except HalError as e:
        if e.kind == HalErrorKind.invalid_argument:
            raised += 1
    try:
        hal.random_bytes(rt, dst.unsafe_ptr(), -1)
    except HalError as e:
        if e.kind == HalErrorKind.invalid_argument:
            raised += 1
    assert_true(raised == 5)


def test_random_bytes_and_csprng_facade() raises:
    var rt = hal.discover()
    var a = List[UInt8](length=32, fill=0)
    var b = List[UInt8](length=32, fill=0)
    hal.random_bytes(rt, a.unsafe_ptr(), 32)
    hal.random_bytes(rt, b.unsafe_ptr(), 32)
    var diff = 0
    for i in range(32):
        if a[i] != b[i]:
            diff += 1
    assert_true(diff > 16)
    # Longitud cero es válida.
    hal.random_bytes(rt, a.unsafe_ptr(), 0)

    var rng = hal.Csprng.init(rt)
    var c = List[UInt8](length=64, fill=0)
    var d = List[UInt8](length=64, fill=0)
    rng.fill(rt, c.unsafe_ptr(), 64)
    rng.fill(rt, d.unsafe_ptr(), 64)
    var diff2 = 0
    for i in range(64):
        if c[i] != d[i]:
            diff2 += 1
    assert_true(diff2 > 32)
    var u1 = rng.next_u64(rt)
    var u2 = rng.next_u64(rt)
    assert_true(u1 != u2)
    rng.reseed(rt)
    rng.fill(rt, c.unsafe_ptr(), 16)
    rng.zeroize()

    var raised = False
    try:
        rng.fill(rt, c.unsafe_ptr(), 16)
    except HalError as e:
        raised = e.kind == HalErrorKind.invalid_argument
    assert_true(raised)

    # Estado interno del CSPRNG coherente con el plan AES de `rt`.
    assert_false(rt.crypto.is_hardware() and not hal.has_aes_hw(rt))


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
