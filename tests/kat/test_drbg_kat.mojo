"""KAT de CTR_DRBG (NIST SP 800-90A, AES-256, no-df, sin derivación).

Vectores de referencia del CAVP (CTR_DRBG.rsp, AES-256 no-df):
- KAT1: instanciación sin personalización, dos llamadas a Generate.
- KAT2: instanciación + reseed + dos llamadas a Generate.
- KAT3: con datos adicionales en reseed y en ambas llamadas a Generate.

Se valida la semántica de estado (``reseed_counter``), la entropía del SO,
el troceado de ``fill`` y los errores tipados de frontera.
"""

from std.testing import TestSuite, assert_true

from contracts.errors import HalError, HalErrorKind
from tux_framework.crypto.drbg import (
    CTR_DRBG_MAX_REQUEST,
    CTR_DRBG_SEED_BYTES,
    CtrDrbg,
)
from tux_framework.crypto.engine import CryptoPlan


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


def _plans() -> List[CryptoPlan]:
    var plans = List[CryptoPlan]()
    plans.append(CryptoPlan.software())
    plans.append(CryptoPlan.hardware())
    return plans^


def _test_kat1(plan: CryptoPlan) raises:
    var ent = _hex(
        "df5d73faa468649edda33b5cca79b0b05600419ccb7a879ddfec9db32ee494e5"
        "531b51de16a30f769262474c73bec010"
    )
    var expected = _hex(
        "d1c07cd95af8a7f11012c84ce48bb8cb87189e99d40fccb1771c619bdf82ab22"
        "80b1dc2f2581f39164f7ac0c510494b3a43c41b7db17514c87b107ae793e01c5"
    )
    var dummy = List[UInt8](length=1, fill=0)
    var d = CtrDrbg.init()
    d.instantiate(plan, ent.unsafe_ptr(), 48, dummy.unsafe_ptr(), 0)
    assert_true(d.reseed_counter == UInt64(1))
    var out = List[UInt8](length=64, fill=0)
    d.generate(plan, out.unsafe_ptr(), 64, dummy.unsafe_ptr(), 0)
    d.generate(plan, out.unsafe_ptr(), 64, dummy.unsafe_ptr(), 0)
    for i in range(64):
        assert_true(out[i] == expected[i])
    assert_true(d.reseed_counter == UInt64(3))


def _test_kat2(plan: CryptoPlan) raises:
    var ent = _hex(
        "e4bc23c5089a19d86f4119cb3fa08c0a4991e0a1def17e101e4c14d9c323460a"
        "7c2fb58e0b086c6c57b55f56cae25bad"
    )
    var reseed_ent = _hex(
        "fd85a836bba85019881e8c6bad23c9061adc75477659acaea8e4a01dfe07a183"
        "2dad1c136f59d70f8653a5dc118663d6"
    )
    var expected = _hex(
        "b2cb8905c05e5950ca31895096be29ea3d5a3b82b269495554eb80fe07de43e1"
        "93b9e7c3ece73b80e062b1c1f68202fbb1c52a040ea2478864295282234aaada"
    )
    var dummy = List[UInt8](length=1, fill=0)
    var d = CtrDrbg.init()
    d.instantiate(plan, ent.unsafe_ptr(), 48, dummy.unsafe_ptr(), 0)
    d.reseed(plan, reseed_ent.unsafe_ptr(), 48, dummy.unsafe_ptr(), 0)
    assert_true(d.reseed_counter == UInt64(1))
    var out = List[UInt8](length=64, fill=0)
    d.generate(plan, out.unsafe_ptr(), 64, dummy.unsafe_ptr(), 0)
    d.generate(plan, out.unsafe_ptr(), 64, dummy.unsafe_ptr(), 0)
    for i in range(64):
        assert_true(out[i] == expected[i])


def _test_kat3(plan: CryptoPlan) raises:
    var ent = _hex(
        "99903165903fea49c2db26ed675e44cc14cb2c1f28b836b203240b02771e8311"
        "46ffc4335373bb344688c5c950670291"
    )
    var reseed_ent = _hex(
        "b4ee99fa9e0eddaf4a3612013cd636c4af69177b43eebb3c58a305b9979b68b5"
        "cc820504f6c029aad78a5d29c66e84a0"
    )
    var reseed_add = _hex(
        "2d8c5c28b05696e74774eb69a10f01c5fabc62691ddf7848a8004bb5eeb4d2c5"
        "febe1aa01f4d557b23d7e9a0e4e90655"
    )
    var add1 = _hex(
        "0dc9cde42ac6e856f01a55f219c614de90c659260948db5053d414bab0ec2e13"
        "e995120c3eb5aafc25dc4bdcef8ace24"
    )
    var add2 = _hex(
        "711be6c035013189f362211889248ca8a3268e63a7eb26836d915810a680ac4a"
        "33cd1180811a31a0f44f08db3dd64f91"
    )
    var expected = _hex(
        "11c7a0326ea737baa7a993d510fafee5374e7bbe17ef0e3e29f50fa68aac2124"
        "b017d449768491cac06d136d691a4e80785739f9aaedf311bba752a3268cc531"
    )
    var dummy = List[UInt8](length=1, fill=0)
    var d = CtrDrbg.init()
    d.instantiate(plan, ent.unsafe_ptr(), 48, dummy.unsafe_ptr(), 0)
    d.reseed(
        plan, reseed_ent.unsafe_ptr(), 48, reseed_add.unsafe_ptr(), 48
    )
    var out = List[UInt8](length=64, fill=0)
    d.generate(plan, out.unsafe_ptr(), 64, add1.unsafe_ptr(), 48)
    d.generate(plan, out.unsafe_ptr(), 64, add2.unsafe_ptr(), 48)
    for i in range(64):
        assert_true(out[i] == expected[i])


def test_nist_cavp_vectors_soft_and_hw() raises:
    for plan in _plans():
        _test_kat1(plan)
        _test_kat2(plan)
        _test_kat3(plan)


def test_seed_from_os_and_distinctness() raises:
    var plan = CryptoPlan.software()
    for _ in range(2):
        var a = CtrDrbg.init()
        var b = CtrDrbg.init()
        a.seed_from_os(plan)
        b.seed_from_os(plan)
        assert_true(a.seeded)
        var ba = List[UInt8](length=32, fill=0)
        var bb = List[UInt8](length=32, fill=0)
        a.fill(plan, ba.unsafe_ptr(), 32)
        b.fill(plan, bb.unsafe_ptr(), 32)
        var diff = 0
        for i in range(32):
            if ba[i] != bb[i]:
                diff += 1
        # Dos semillas independientes del SO no deben coincidir.
        assert_true(diff > 16)
        var u = a.generate_u64(plan)
        var u2 = a.generate_u64(plan)
        assert_true(u != u2)


def test_fill_chunks_large_requests() raises:
    var plan = CryptoPlan.hardware()
    var d = CtrDrbg.init()
    d.seed_from_os(plan)
    var n = CTR_DRBG_MAX_REQUEST + 137
    var buf = List[UInt8](length=n, fill=0)
    d.fill(plan, buf.unsafe_ptr(), n)
    var nonzero = 0
    for i in range(n):
        if buf[i] != UInt8(0):
            nonzero += 1
    assert_true(nonzero > n / 2 + n / 4)


def test_drbg_validation_and_zeroize() raises:
    var plan = CryptoPlan.software()
    var dummy = List[UInt8](length=1, fill=0)
    var out = List[UInt8](length=16, fill=0)
    var ent = List[UInt8](length=48, fill=7)

    # Generate sin instanciar.
    var d = CtrDrbg.init()
    var raised = False
    try:
        d.generate(plan, out.unsafe_ptr(), 16, dummy.unsafe_ptr(), 0)
    except HalError as e:
        raised = e.kind == HalErrorKind.invalid_argument
    assert_true(raised)

    # Entropía de tamaño incorrecto.
    raised = False
    try:
        d.instantiate(plan, ent.unsafe_ptr(), 32, dummy.unsafe_ptr(), 0)
    except HalError as e:
        raised = e.kind == HalErrorKind.invalid_argument
    assert_true(raised)

    d.instantiate(plan, ent.unsafe_ptr(), 48, dummy.unsafe_ptr(), 0)

    # Petición mayor que 64 KiB.
    raised = False
    try:
        d.generate(
            plan,
            out.unsafe_ptr(),
            CTR_DRBG_MAX_REQUEST + 1,
            dummy.unsafe_ptr(),
            0,
        )
    except HalError as e:
        raised = e.kind == HalErrorKind.invalid_argument
    assert_true(raised)

    # Datos adicionales > 48 bytes.
    raised = False
    try:
        d.generate(plan, out.unsafe_ptr(), 16, ent.unsafe_ptr(), 49)
    except HalError as e:
        raised = e.kind == HalErrorKind.invalid_argument
    assert_true(raised)

    assert_true(CTR_DRBG_SEED_BYTES == 48)
    d.zeroize()
    assert_true(not d.seeded)
    raised = False
    try:
        d.generate(plan, out.unsafe_ptr(), 16, dummy.unsafe_ptr(), 0)
    except HalError as e:
        raised = e.kind == HalErrorKind.invalid_argument
    assert_true(raised)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
