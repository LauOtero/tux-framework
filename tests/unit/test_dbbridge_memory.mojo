"""Pruebas unitarias de memoria, buffers y alineación de DBBridge (T-202)."""

from std.testing import TestSuite, assert_equal, assert_true

from contracts.domain import MemorySpace
from memory.arena import ArenaAllocator
from tux_framework_db.dbbridge.core.bytes import copy_bytes_into


def test_arena_alignment_64() raises:
    var arena = ArenaAllocator(512, 64)
    var p = arena.allocate(64, 64)
    assert_equal(Int(p) % 64, 0)
    var p2 = arena.allocate(13, 64)
    assert_equal(Int(p2) % 64, 0)
    assert_true(arena.used_bytes() >= 77)
    var buf = arena.allocate_buffer[DType.uint8, MemorySpace.host](32)
    assert_equal(buf.len(), 32)
    assert_equal(Int(buf.unsafe_ptr()) % 64, 0)
    buf.fill(UInt8(0xA5))
    assert_equal(buf.unsafe_ptr().unsafe_load(0), UInt8(0xA5))
    assert_equal(buf.unsafe_ptr().unsafe_load(31), UInt8(0xA5))


def test_copy_helper_parity_and_alignment() raises:
    var src = ArenaAllocator(1024, 64)
    var dst = ArenaAllocator(1024, 64)
    var sp = src.allocate(512, 64)
    var dp = dst.allocate(512, 64)
    assert_equal(Int(sp) % 64, 0)
    assert_equal(Int(dp) % 64, 0)
    for i in range(512):
        sp.unsafe_store(i, UInt8((i * 37) % 251))
    var lengths = [0, 1, 2, 7, 8, 15, 16, 17, 31, 32, 33, 63, 64, 65, 127, 255, 256, 511]
    for idx in range(len(lengths)):
        var n = lengths[idx]
        for i in range(512):
            dp.unsafe_store(i, UInt8(0))
        copy_bytes_into(dp, sp.as_imm(), n)
        for i in range(n):
            assert_equal(dp.unsafe_load(i), sp.unsafe_load(i))
        if n < 512:
            assert_equal(dp.unsafe_load(n), UInt8(0))


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
