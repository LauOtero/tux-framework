"""Pruebas unitarias de `tux_framework.net.raw_l2` (sockets L2 crudos)."""

from std.collections import Array
from std.sys.info import CompilationTarget
from std.testing import TestSuite, assert_equal, assert_true

from tux_framework.net.raw_l2 import (
    RawL2Backend,
    RawL2Socket,
    bpf_next_record,
    interface_mac,
    link_bps,
    raw_l2_available,
)
from tux_framework.wire.pdu_codec import write_u16_le, write_u32_le


def test_backend_codes_and_defaults() raises:
    assert_equal(RawL2Backend.none.code(), UInt8(0))
    assert_equal(RawL2Backend.af_packet.code(), UInt8(1))
    assert_equal(RawL2Backend.bpf.code(), UInt8(2))
    var sock = RawL2Socket()
    assert_true(not sock.is_open())
    sock.close()
    assert_true(not sock.is_open())


def test_open_failures_raise() raises:
    var sock = RawL2Socket()
    var empty_failed = False
    try:
        sock.open(String(""), UInt16(0x88B5))
    except:
        empty_failed = True
    assert_true(empty_failed)
    var missing_failed = False
    try:
        sock.open(String("tux_framework_no_such_if0"), UInt16(0x88B5))
    except:
        missing_failed = True
    assert_true(missing_failed)
    assert_true(not sock.is_open())


def test_bpf_next_record_layout() raises:
    var buf = Array[UInt8, 128](fill=UInt8(0))
    # Registro sintético: bpf_hdr de 32 B con caplen=6 y trama en offset 32.
    write_u32_le(buf.unsafe_ptr(), 16, UInt32(6))
    write_u16_le(buf.unsafe_ptr(), 24, UInt16(32))
    for i in range(6):
        buf[32 + i] = UInt8(0x88)
    var rec = bpf_next_record(buf.unsafe_ptr().as_imm(), 80, 0)
    assert_true(rec[0])
    assert_equal(rec[1], 32)
    assert_equal(rec[2], 6)
    assert_equal(rec[3], 40)  # BPF_WORDALIGN(32 + 6) = 40
    # Buffer too small: no cabe ni la cabecera.
    var bad = bpf_next_record(buf.unsafe_ptr().as_imm(), 20, 0)
    assert_true(not bad[0])
    # hdrlen menor que la cabecera mínima: rechazado.
    write_u16_le(buf.unsafe_ptr(), 24, UInt16(16))
    var bad2 = bpf_next_record(buf.unsafe_ptr().as_imm(), 80, 0)
    assert_true(not bad2[0])


def test_interface_mac_and_link_bps() raises:
    var mac = Array[UInt8, 6](fill=UInt8(0))
    comptime if CompilationTarget.is_linux():
        assert_true(interface_mac(String("lo"), mac.unsafe_ptr()))
    assert_true(
        not interface_mac(String("tux_framework_no_such_if0"), mac.unsafe_ptr())
    )
    assert_equal(link_bps(String("tux_framework_no_such_if0")), UInt64(0))
    _ = raw_l2_available()


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
