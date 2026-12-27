"""Pruebas unitarias de `tux_framework.storage.resilience` (WAL y golden image)."""

from std.collections import Array
from std.ffi import c_int, c_size_t, external_call
from std.memory import ImmPointer
from std.sys.info import CompilationTarget
from std.testing import TestSuite, assert_equal, assert_true

from tux_framework.storage.resilience import (
    WalWriter,
    golden_crc,
    golden_load,
    golden_save,
    record_crc,
    wal_replay_count,
)


def _unlink(path: String) raises:
    var owned = String(path)
    _ = external_call["unlink", c_int](owned.as_c_string_span())


def _write_file(
    path: String, data_ptr: ImmPointer[UInt8, _], length: Int
) raises:
    var owned = String(path)
    var flags: Int32 = Int32(1 | 0x40 | 0x200 | 0x80000)
    comptime if CompilationTarget.is_macos():
        flags = Int32(1 | 0x200 | 0x400 | 0x1000000)
    var fd = external_call["open", c_int, num_fixed_args=3](
        owned.as_c_string_span(), c_int(flags), c_int(420)
    )
    if fd >= 0:
        _ = external_call["write", Int64](fd, data_ptr, c_size_t(length))
        _ = external_call["close", c_int](fd)


def _touch_bytes() -> Array[UInt8, 16]:
    var data = Array[UInt8, 16](fill=UInt8(0))
    for i in range(16):
        data[i] = UInt8((i * 13 + 7) & 0xFF)
    return data^


def test_record_crc_sequence_sensitive() raises:
    var data = _touch_bytes()
    var c1 = record_crc(UInt64(1), data.unsafe_ptr(), 16)
    var c2 = record_crc(UInt64(2), data.unsafe_ptr(), 16)
    assert_true(c1 != c2)
    assert_equal(c1, record_crc(UInt64(1), data.unsafe_ptr(), 16))
    assert_equal(
        golden_crc(data.unsafe_ptr(), 16),
        golden_crc(data.unsafe_ptr(), 16),
    )


def test_wal_roundtrip_and_replay() raises:
    var path = String("/tmp/tux_framework_wal_unit.bin")
    _unlink(path)
    var wal = WalWriter()
    wal.open(path, UInt32(2))
    var rec = _touch_bytes()
    wal.append(rec.unsafe_ptr(), 16)
    wal.append(rec.unsafe_ptr(), 8)
    wal.append(rec.unsafe_ptr(), 12)
    assert_equal(wal.sequence(), UInt64(3))
    wal.close()
    var scratch = Array[UInt8, 64](fill=UInt8(0))
    var count = wal_replay_count(path, scratch.unsafe_ptr(), 64)
    assert_equal(count, 3)
    _unlink(path)


def test_golden_roundtrip_and_corruption() raises:
    var path = String("/tmp/tux_framework_golden_unit.bin")
    _unlink(path)
    var data = _touch_bytes()
    golden_save(path, data.unsafe_ptr(), 16)
    var dst = Array[UInt8, 32](fill=UInt8(0))
    var n = golden_load(path, dst.unsafe_ptr(), 32)
    assert_equal(n, 16)
    for i in range(16):
        assert_equal(dst[i], data[i])
    var raw = Array[UInt8, 24](fill=UInt8(0))
    for i in range(16):
        raw[i] = data[i]
    raw[0] = raw[0] ^ UInt8(0xFF)
    _write_file(path, raw.unsafe_ptr(), 24)
    var failed = False
    try:
        _ = golden_load(path, dst.unsafe_ptr(), 32)
    except:
        failed = True
    assert_true(failed)
    _unlink(path)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
