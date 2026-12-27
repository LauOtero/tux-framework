"""Pruebas de memoria zero-copy: DMA-BUF Linux y UMA Apple (Fase IV-A)."""

from std.sys.info import has_accelerator
from std.testing import TestSuite, assert_equal, assert_false, assert_true

from facade import create_session, scale_f32_zero_copy
from contracts.domain import MemorySpace
from contracts.errors import HalError, HalErrorKind
from tux_framework.memory.zerocopy import (
    DmaBufAllocator,
    UnifiedAppleAllocator,
    ZeroCopyInfo,
    ZeroCopyKind,
)


def _make_dmabuf(bytes: Int) raises -> DmaBufAllocator:
    var alloc = DmaBufAllocator(bytes)
    alloc.ptr().unsafe_store(0, UInt8(42))
    return alloc^


def _make_unified(bytes: Int) raises -> UnifiedAppleAllocator:
    var alloc = UnifiedAppleAllocator(bytes)
    return alloc^


def test_dmabuf_allocator_and_raii() raises:
    var alloc = DmaBufAllocator(8192)
    assert_equal(alloc.len(), 8192)
    assert_equal(alloc.capacity_bytes() % 4096, 0)
    assert_true(Int(alloc.ptr()) != 0)
    assert_true(Int(alloc.ptr()) % 4096 == 0)
    if alloc.is_dma_buf():
        assert_true(alloc.fd() >= 0)
        assert_equal(alloc.kind(), ZeroCopyKind.dmabuf)
    else:
        # Respaldo: mapeo anónimo coherente sin fd DMA-BUF.
        assert_equal(alloc.fd(), Int32(-1))
        assert_equal(alloc.kind(), ZeroCopyKind.none)

    alloc.begin_cpu_access()
    for i in range(64):
        alloc.ptr().unsafe_store(i, UInt8(i))
    alloc.end_cpu_access()
    for i in range(64):
        assert_equal(alloc.ptr().unsafe_load(i), UInt8(i))

    # Retorno por valor: el destructor del origen no debe liberar la copia.
    var moved = _make_dmabuf(4096)
    assert_equal(moved.ptr().unsafe_load(0), UInt8(42))
    moved.ptr().unsafe_store(1, UInt8(7))
    assert_equal(moved.ptr().unsafe_load(1), UInt8(7))
    assert_true(moved.len() > 0)


def test_dmabuf_to_buffer_view() raises:
    var alloc = DmaBufAllocator(256)
    var buf = alloc.to_buffer[DType.float32, MemorySpace.dmabuf](64)
    assert_true(buf.is_shared_memory())
    assert_false(buf.is_device())
    assert_equal(buf.len(), 64)
    buf.fill(2.5)
    for i in range(64):
        assert_equal(buf.unsafe_ptr().unsafe_load(i), Float32(2.5))

    var raised = False
    var kind = HalErrorKind.invalid_argument
    try:
        _ = alloc.to_buffer[DType.float32, MemorySpace.dmabuf](65)
    except HalError as err:
        raised = True
        kind = err.kind
    assert_true(raised)
    assert_true(kind == HalErrorKind.invalid_argument)


def test_unified_allocator_alignment_and_buffer() raises:
    var alloc = UnifiedAppleAllocator(100)
    assert_equal(alloc.len(), 100)
    assert_equal(alloc.capacity_bytes(), 16384)
    assert_equal(alloc.alignment(), 16384)
    assert_true(Int(alloc.ptr()) % 16384 == 0)
    assert_equal(alloc.kind(), ZeroCopyKind.unified)

    alloc.begin_cpu_access()
    var buf = alloc.to_buffer[DType.int32, MemorySpace.managed](25)
    assert_true(buf.is_shared_memory())
    buf.fill(Int32(7))
    for i in range(buf.len()):
        assert_equal(buf.unsafe_ptr().unsafe_load(i), Int32(7))

    alloc.end_cpu_access()

    var moved = _make_unified(32768)
    assert_true(Int(moved.ptr()) % 16384 == 0)
    assert_equal(moved.capacity_bytes(), 32768)
    assert_true(alloc.len() > 0)


def test_zerocopy_invalid_sizes() raises:
    var raised = False
    try:
        _ = DmaBufAllocator(0)
    except HalError as err:
        raised = err.kind == HalErrorKind.invalid_argument
    assert_true(raised)

    raised = False
    try:
        _ = UnifiedAppleAllocator(-8)
    except HalError as err:
        raised = err.kind == HalErrorKind.invalid_argument
    assert_true(raised)


def test_zerocopy_info_kind() raises:
    var info = ZeroCopyInfo.probe()
    var kind = info.kind()
    if info.dma_buf_available:
        assert_true(kind == ZeroCopyKind.dmabuf)
    elif info.unified_available:
        assert_true(kind == ZeroCopyKind.unified)
    else:
        assert_true(kind == ZeroCopyKind.none)


def test_gpu_scale_zero_copy_when_available() raises:
    var alloc_src = DmaBufAllocator(16384)
    var alloc_dst = DmaBufAllocator(16384)
    var src_buf = alloc_src.to_buffer[DType.float32, MemorySpace.dmabuf](4096)
    var dst_buf = alloc_dst.to_buffer[DType.float32, MemorySpace.dmabuf](4096)
    for i in range(4096):
        src_buf.unsafe_ptr().unsafe_store(i, Float32(Float64(i % 8)))
    var gpu = create_session()
    var executed = False
    if gpu.available():
        executed = scale_f32_zero_copy(
            gpu.state_or_raise(),
            src_buf.unsafe_ptr(),
            dst_buf.unsafe_ptr(),
            4096,
            2.0,
        )
    if executed:
        for i in range(4096):
            assert_equal(
                dst_buf.unsafe_ptr().unsafe_load(i),
                Float32(Float64((i % 8) * 2)),
            )
    else:
        comptime if not has_accelerator():
            assert_true(not executed)
    # Los `Buffer` son vistas no propietarias: mantener vivos los asignadores.
    assert_true(alloc_src.len() == 16384)
    assert_true(alloc_dst.len() == 16384)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
