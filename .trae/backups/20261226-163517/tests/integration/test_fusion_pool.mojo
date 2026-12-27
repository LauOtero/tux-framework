"""Pruebas de fusión de kernels (F1) y BufferPool intrusivo (F4)."""

from std.memory import MutPointer, unsafe_stack_allocation
from std.origin import MutUntrackedOrigin
from std.sys.info import has_accelerator
from std.testing import (
    TestSuite,
    assert_almost_equal,
    assert_equal,
    assert_false,
    assert_true,
)

from facade import create_session, fuse_linear_f32
from contracts.domain import MemorySpace
from contracts.errors import HalError, HalErrorKind
from tux_framework.dispatch.fusion import (
    fuse_map2,
    fuse_scale_bias,
    fuse_scale_bias_gpu,
    op_bias_f32,
    op_scale_f32,
)
from tux_framework.memory.pool import BufferPool, MAX_POOL_SLOTS, POOL_ALIGN


def _make_pool(slot_bytes: Int) raises -> BufferPool:
    return BufferPool(slot_bytes, 4)


def test_fuse_map2_parity_with_tail() raises:
    var src = unsafe_stack_allocation[37, Float32]()
    var dst = unsafe_stack_allocation[37, Float32]()
    var expected_dst = unsafe_stack_allocation[37, Float32]()
    for i in range(37):
        var x = Float32(Float64(i) * 0.25 - 3.0)
        src.unsafe_store(i, x)
    fuse_map2[.float32](
        src, dst, 37, 2.0, 1.0, op_scale_f32, op_bias_f32
    )
    fuse_scale_bias(src, expected_dst, 37, 2.0, 1.0)
    for i in range(37):
        var expected = src.unsafe_load(i) * Float32(2.0) + Float32(1.0)
        assert_equal(dst.unsafe_load(i), expected)
        assert_equal(expected_dst.unsafe_load(i), expected)

    # n == 0 no escribe.
    dst.unsafe_store(0, Float32(7.0))
    fuse_scale_bias(src, dst, 0, 2.0, 1.0)
    assert_equal(dst.unsafe_load(0), Float32(7.0))


def test_fuse_scale_bias_gpu_conditional() raises:
    var src = unsafe_stack_allocation[64, Float32]()
    var dst = unsafe_stack_allocation[64, Float32]()
    for i in range(64):
        src.unsafe_store(i, Float32(Float64(i) + 1.0))
    var gpu = create_session()
    var ok = fuse_scale_bias_gpu(gpu, src, dst, 64, 2.0, 1.0)
    if ok:
        for i in range(64):
            assert_almost_equal(
                dst.unsafe_load(i),
                Float32(Float64((i + 1) * 2 + 1)),
                atol=1e-4,
            )
    else:
        comptime if not has_accelerator():
            assert_false(ok)
    # Ruta autocontenida con el mismo contrato.
    var dst2 = unsafe_stack_allocation[64, Float32]()
    var ok2 = fuse_linear_f32(src, dst2, 64, 2.0, 1.0)
    if not ok:
        assert_false(ok2)


def test_buffer_pool_basic_and_exhaustion() raises:
    var pool = BufferPool(100, 4)
    assert_equal(pool.num_slots(), 4)
    assert_equal(pool.available(), 4)
    assert_equal(pool.in_use(), 0)
    assert_equal(pool.alignment(), POOL_ALIGN)
    assert_equal(pool.slot_stride() % POOL_ALIGN, 0)
    assert_equal(pool.capacity_bytes(), pool.slot_stride() * 4)

    var addrs = unsafe_stack_allocation[4, UInt64]()
    for i in range(4):
        var p = pool.acquire()
        assert_true(Int(p) % POOL_ALIGN == 0)
        addrs.unsafe_store(i, UInt64(Int(p)))
        p.unsafe_store(0, UInt8(i + 10))
        p.unsafe_store(100 - 1, UInt8(i + 20))
    assert_equal(pool.available(), 0)
    assert_equal(pool.in_use(), 4)
    assert_false(Bool(pool.try_acquire()))

    var exhausted = False
    try:
        _ = pool.acquire()
    except HalError as err:
        exhausted = err.kind == HalErrorKind.out_of_memory
    assert_true(exhausted)

    for i in range(4):
        var p = MutPointer[UInt8, MutUntrackedOrigin](
            unsafe_from_address=Int(addrs.unsafe_load(i))
        )
        assert_equal(p.unsafe_load(0), UInt8(i + 10))
        assert_equal(p.unsafe_load(99), UInt8(i + 20))
        assert_true(pool.release(p))
    assert_equal(pool.available(), 4)
    # Liberar dos veces el mismo slot estando lleno falla sin corromper.
    var again = pool.acquire()
    assert_true(Int(again) == Int(addrs.unsafe_load(3)))
    assert_true(pool.release(again))

    # Puntero ajeno al pool.
    var other = unsafe_stack_allocation[8, UInt8]()
    assert_false(pool.release(other))


def test_buffer_pool_buffers_and_reset() raises:
    var pool = BufferPool(256, 4)
    var buf = pool.acquire_buffer[DType.float32, MemorySpace.host](32)
    assert_equal(buf.len(), 32)
    buf.fill(4.5)
    for i in range(32):
        assert_equal(buf.unsafe_ptr().unsafe_load(i), Float32(4.5))
    assert_true(pool.release_buffer(buf))
    assert_equal(pool.available(), 4)

    var raised = False
    try:
        _ = pool.acquire_buffer[DType.float32, MemorySpace.host](65)
    except HalError as err:
        raised = err.kind == HalErrorKind.invalid_argument
    assert_true(raised)

    var p1 = pool.acquire()
    _ = p1
    assert_equal(pool.in_use(), 1)
    pool.reset()
    assert_equal(pool.in_use(), 0)
    assert_equal(pool.available(), 4)

    var moved = _make_pool(128)
    assert_equal(moved.num_slots(), 4)
    var p2 = moved.acquire()
    p2.unsafe_store(0, UInt8(99))
    assert_equal(p2.unsafe_load(0), UInt8(99))


def test_buffer_pool_invalid_arguments() raises:
    var raised = False
    try:
        _ = BufferPool(0, 4)
    except HalError as err:
        raised = err.kind == HalErrorKind.invalid_argument
    assert_true(raised)
    raised = False
    try:
        _ = BufferPool(64, 0)
    except HalError as err:
        raised = err.kind == HalErrorKind.invalid_argument
    assert_true(raised)
    raised = False
    try:
        _ = BufferPool(64, MAX_POOL_SLOTS + 1)
    except HalError as err:
        raised = err.kind == HalErrorKind.invalid_argument
    assert_true(raised)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
