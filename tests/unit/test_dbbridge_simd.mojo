"""Pruebas unitarias de kernels SIMD de copia y escaneo de DBBridge (T-203)."""

from std.testing import TestSuite, assert_equal, assert_true

from memory.arena import ArenaAllocator
from tux_framework_db.dbbridge.core.bytes import (
    copy_bytes_into,
    copy_bytes_to_list,
    copy_span_to_list,
)


def test_copy_exhaustive_lengths() raises:
    var src_arena = ArenaAllocator(1024, 64)
    var dst_arena = ArenaAllocator(1024, 64)
    var src = src_arena.allocate(1024, 64)
    var dst = dst_arena.allocate(1024, 64)
    for i in range(1024):
        src.unsafe_store(i, UInt8((i * 131 + 17) % 256))
    for n in range(0, 513):
        for i in range(513):
            dst.unsafe_store(i, UInt8(0))
        copy_bytes_into(dst, src.as_imm(), n)
        for i in range(n):
            assert_equal(dst.unsafe_load(i), src.unsafe_load(i))
        if n < 512:
            assert_equal(dst.unsafe_load(n), UInt8(0))


def test_copy_to_list_and_span() raises:
    var arena = ArenaAllocator(128, 64)
    var src = arena.allocate(64, 64)
    for i in range(64):
        src.unsafe_store(i, UInt8(i + 1))
    var a = copy_bytes_to_list(src.as_imm(), 64)
    assert_equal(len(a), 64)
    assert_equal(a[0], UInt8(1))
    assert_equal(a[63], UInt8(64))
    var span = Span(unsafe_ptr=src, length=64)
    var b = copy_span_to_list(span)
    assert_equal(len(b), 64)
    for i in range(64):
        assert_equal(b[i], UInt8(i + 1))
    var empty = copy_bytes_to_list(src.as_imm(), 0)
    assert_equal(len(empty), 0)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
