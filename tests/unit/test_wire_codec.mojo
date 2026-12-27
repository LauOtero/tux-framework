"""Pruebas del codec binario genérico y CRC-32/IEEE sobre el motor nativo."""

from std.testing import TestSuite, assert_equal, assert_true

from tux_framework.crc.catalog import CrcAlgorithm, crc_compute_alg, crc_params
from tux_framework.crc.engine import crc32_combine
from tux_framework.wire.pdu_codec import (
    crc32_ieee_two_segments,
    read_u16_le,
    read_u32_le,
    read_u64_le,
    write_u16_le,
    write_u32_le,
    write_u64_le,
)


def test_le_roundtrip() raises:
    var buf = List[UInt8](length=32, fill=0)
    write_u16_le(buf.unsafe_ptr(), 0, UInt16(0x1234))
    assert_equal(buf[0], UInt8(0x34))
    assert_equal(buf[1], UInt8(0x12))
    assert_equal(read_u16_le(buf.unsafe_ptr(), 0), UInt16(0x1234))

    write_u32_le(buf.unsafe_ptr(), 2, UInt32(0x89ABCDEF))
    assert_equal(buf[2], UInt8(0xEF))
    assert_equal(buf[5], UInt8(0x89))
    assert_equal(read_u32_le(buf.unsafe_ptr(), 2), UInt32(0x89ABCDEF))

    write_u64_le(buf.unsafe_ptr(), 8, UInt64(0x0123456789ABCDEF))
    assert_equal(buf[8], UInt8(0xEF))
    assert_equal(buf[15], UInt8(0x01))
    assert_equal(read_u64_le(buf.unsafe_ptr(), 8), UInt64(0x0123456789ABCDEF))


def test_native_crc_catalog_kat() raises:
    var msg: List[UInt8] = [49, 50, 51, 52, 53, 54, 55, 56, 57]
    assert_equal(
        crc_compute_alg(CrcAlgorithm.crc_32_iso_hdlc, msg.unsafe_ptr(), len(msg)),
        UInt64(0xCBF43926),
    )
    assert_equal(
        crc_compute_alg(CrcAlgorithm.crc_32_iscsi, msg.unsafe_ptr(), len(msg)),
        UInt64(0xE3069283),
    )


def test_crc_combine_and_two_segments() raises:
    var msg: List[UInt8] = [49, 50, 51, 52, 53, 54, 55, 56, 57]
    var a = List[UInt8](length=4, fill=0)
    var b = List[UInt8](length=5, fill=0)
    for i in range(4):
        a[i] = msg[i]
    for i in range(5):
        b[i] = msg[4 + i]

    # Combinación nativa para CRC-32/ISO-HDLC y CRC-32/ISCSI (CRC-32C).
    var p_ieee = crc_params(CrcAlgorithm.crc_32_iso_hdlc)
    var ca = UInt32(crc_compute_alg(CrcAlgorithm.crc_32_iso_hdlc, a.unsafe_ptr(), 4))
    var cb = UInt32(crc_compute_alg(CrcAlgorithm.crc_32_iso_hdlc, b.unsafe_ptr(), 5))
    assert_equal(crc32_combine(p_ieee, ca, cb, 5), UInt32(0xCBF43926))
    assert_equal(crc32_combine(p_ieee, ca, cb, 0), ca)

    var p_c32 = crc_params(CrcAlgorithm.crc_32_iscsi)
    var cc = UInt32(crc_compute_alg(CrcAlgorithm.crc_32_iscsi, a.unsafe_ptr(), 4))
    var cd = UInt32(crc_compute_alg(CrcAlgorithm.crc_32_iscsi, b.unsafe_ptr(), 5))
    assert_equal(crc32_combine(p_c32, cc, cd, 5), UInt32(0xE3069283))

    # Dos segmentos sin copiar: KAT y equivalencia con el CRC continuo.
    assert_equal(
        crc32_ieee_two_segments(a.unsafe_ptr(), 4, b.unsafe_ptr(), 5),
        UInt32(0xCBF43926),
    )
    assert_equal(
        crc32_ieee_two_segments(a.unsafe_ptr(), 4, b.unsafe_ptr(), 0), ca
    )

    var n1 = 1024
    var n2 = 1537
    var h = List[UInt8](length=n1, fill=0)
    var p = List[UInt8](length=n2, fill=0)
    for i in range(n1):
        h[i] = UInt8((i * 7 + 3) & 0xFF)
    for i in range(n2):
        p[i] = UInt8((i * 11 + 5) & 0xFF)
    var full = List[UInt8](length=n1 + n2, fill=0)
    for i in range(n1):
        full[i] = h[i]
    for i in range(n2):
        full[n1 + i] = p[i]
    var folded = crc32_ieee_two_segments(
        h.unsafe_ptr(), n1, p.unsafe_ptr(), n2
    )
    assert_equal(
        folded,
        UInt32(crc_compute_alg(CrcAlgorithm.crc_32_iso_hdlc, full.unsafe_ptr(), n1 + n2)),
    )


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
