"""Pruebas unitarias de memoria heterogénea: arena, buffer, colocación y zero-copy."""

from std.testing import TestSuite, assert_equal, assert_false, assert_true

from contracts.domain import MemorySpace, MemorySpaceMask
from contracts.errors import HalError, HalErrorKind
from memory.arena import ArenaAllocator
from contracts.placement import PlacementPolicy, choose_policy
from tux_framework.memory.zerocopy import ZeroCopyInfo


def test_arena_allocation_and_alignment() raises:
    var arena = ArenaAllocator(capacity=4096, alignment=64)
    assert_equal(arena.capacity_bytes(), 4096)
    assert_equal(arena.used_bytes(), 0)

    var b = arena.allocate_buffer[DType.float32, MemorySpace.host](len=16)
    assert_equal(b.len(), 16)
    assert_equal(b.memory_space(), MemorySpace.host)
    assert_equal(arena.used_bytes(), 64)
    assert_equal(arena.used_bytes() % 64, 0)

    b.fill(3.0)
    for i in range(b.len()):
        assert_equal(b.unsafe_ptr().unsafe_load(i), 3.0)

    var raw = arena.allocate(bytes=100, align=64)
    assert_equal(arena.used_bytes(), 164)
    _ = raw


def test_arena_exhaustion() raises:
    var arena = ArenaAllocator(capacity=64, alignment=64)
    var raised = False
    try:
        _ = arena.allocate(bytes=128, align=64)
    except HalError as error:
        raised = error.kind == HalErrorKind.out_of_memory
    assert_true(raised)


def test_buffer_copy_and_version() raises:
    var arena = ArenaAllocator(capacity=1024, alignment=64)
    var src = arena.allocate_buffer[DType.float32, MemorySpace.device](len=4)
    var dst = arena.allocate_buffer[DType.float32, MemorySpace.host](len=4)
    for i in range(4):
        src.unsafe_ptr().unsafe_store(i, Float32(i + 1))
    dst.copy_from(src.unsafe_ptr())
    assert_equal(dst.unsafe_ptr().unsafe_load(3), 4.0)
    assert_equal(dst.version(), UInt32(0))
    dst.bump_version()
    assert_equal(dst.version(), UInt32(1))


def test_arena_min_alignment_and_negative_bytes() raises:
    # La arena garantiza alineación mínima de 64 B aunque se pida menos.
    var arena = ArenaAllocator(capacity=256, alignment=1)
    var first = arena.allocate(bytes=3, align=1)
    var second = arena.allocate(bytes=1, align=1)
    _ = first
    _ = second
    assert_equal(arena.used_bytes(), 65)
    var raised = False
    try:
        _ = arena.allocate(bytes=-1, align=64)
    except HalError as error:
        raised = error.kind == HalErrorKind.invalid_argument
    assert_true(raised)


def test_buffer_vector_copy_and_fill_tail() raises:
    var arena = ArenaAllocator(capacity=512)
    var src = arena.allocate_buffer[DType.int32, MemorySpace.host](len=19)
    var dst = arena.allocate_buffer[DType.int32, MemorySpace.host](len=19)
    for i in range(19):
        src.unsafe_ptr().unsafe_store(i, Int32(i * 3 + 1))
    dst.copy_from(src.unsafe_ptr())
    for i in range(19):
        assert_equal(dst.unsafe_ptr().unsafe_load(i), Int32(i * 3 + 1))
    dst.fill(Int32(7))
    for i in range(19):
        assert_equal(dst.unsafe_ptr().unsafe_load(i), Int32(7))
    var empty = arena.allocate_buffer[DType.float32, MemorySpace.host](len=0)
    empty.fill(Float32(1.0))
    empty.copy_from(src.unsafe_ptr().unsafe_bitcast[Float32]())


def test_placement_policy() raises:
    var both = MemorySpaceMask.HOST | MemorySpaceMask.MANAGED | MemorySpaceMask.DMABUF
    assert_true(choose_policy(both, False) == PlacementPolicy.managed)
    assert_true(choose_policy(both, True) == PlacementPolicy.staging)

    var dma_only = MemorySpaceMask.HOST | MemorySpaceMask.DMABUF
    assert_true(choose_policy(dma_only, False) == PlacementPolicy.zerocopy)

    var host_only = MemorySpaceMask.HOST
    assert_true(choose_policy(host_only, False) == PlacementPolicy.staging)


def test_zerocopy_probe() raises:
    var info = ZeroCopyInfo.probe()
    # La sonda nunca falla; en Linux solo DMA-BUF es posible.
    _ = info.dma_buf_available
    _ = info.unified_available


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
