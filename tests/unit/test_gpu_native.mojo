"""Pruebas de la aceleración GPU nativa del componente Mojo (`tux_framework.gpu`)."""

from std.testing import TestSuite, assert_almost_equal, assert_equal, assert_true

from contracts.capabilities import CapabilitySet
from contracts.domain import BackendId, DeviceKind
from tux_framework.gpu.driver import NativeGpuDriver
from tux_framework.gpu.hw import native_gpu_descriptor, probe_native_gpu
from tux_framework.gpu.init import init_native_gpu
from tux_framework.gpu.kernels import (
    native_fuse_linear_f32,
    native_reduce_f32,
    native_scale_f32,
)


def test_probe_native_gpu_and_descriptor() raises:
    var caps = probe_native_gpu()
    assert_true(caps.simd_bytes >= 16)
    assert_true(caps.cache_line == 64 or caps.cache_line == 128)
    assert_true(
        caps.backend_hint == BackendId.level_zero
        or caps.backend_hint == BackendId.metal
    )
    assert_equal(caps.accelerator_present, caps.accelerator_present)

    var desc = native_gpu_descriptor(7)
    assert_equal(desc.id, UInt32(7))
    assert_true(desc.kind == DeviceKind.gpu)
    assert_true(desc.caps.has(CapabilitySet.GPU_COMPUTE))
    assert_equal(desc.simd_bytes, caps.simd_bytes)
    assert_equal(desc.healthy, caps.accelerator_present)


def test_init_plan_geometry() raises:
    var plan = init_native_gpu()
    assert_true(plan.use_native_simd)
    assert_equal(plan.offload_delegated, plan.caps.accelerator_present)
    assert_true(plan.block_elems >= 1)
    assert_equal(plan.block_elems * 4, plan.caps.simd_bytes)


def test_native_kernels_and_driver() raises:
    var n = 37
    var src = List[Float32](length=n, fill=0.0)
    var dst = List[Float32](length=n, fill=0.0)
    for i in range(n):
        src[i] = Float32(i) * 0.5 - 4.0

    native_scale_f32(src.unsafe_ptr(), dst.unsafe_ptr(), n, 3.0)
    for i in range(n):
        assert_almost_equal(dst[i], src[i] * 3.0, atol=1e-5)

    native_fuse_linear_f32(src.unsafe_ptr(), dst.unsafe_ptr(), n, 2.0, 1.0)
    for i in range(n):
        assert_almost_equal(dst[i], src[i] * 2.0 + 1.0, atol=1e-5)

    var expected_sum = Float32(0)
    for i in range(n):
        expected_sum += src[i]
    assert_almost_equal(native_reduce_f32(src.unsafe_ptr(), n), expected_sum, atol=1e-4)
    assert_equal(native_reduce_f32(src.unsafe_ptr(), 0), Float32(0))

    var drv = NativeGpuDriver.create()
    assert_true(drv.vector_elems() >= 1)
    assert_true(drv.scale_f32(src.unsafe_ptr(), dst.unsafe_ptr(), n, 0.5))
    assert_almost_equal(dst[5], src[5] * 0.5, atol=1e-5)
    assert_true(drv.fuse_linear_f32(src.unsafe_ptr(), dst.unsafe_ptr(), n, 1.0, 2.0))
    assert_almost_equal(dst[5], src[5] + 2.0, atol=1e-5)
    assert_almost_equal(drv.reduce_f32(src.unsafe_ptr(), n), expected_sum, atol=1e-4)
    # n == 0 no escribe ni falla.
    dst[0] = Float32(99.0)
    assert_true(drv.scale_f32(src.unsafe_ptr(), dst.unsafe_ptr(), 0, 2.0))
    assert_equal(dst[0], Float32(99.0))


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
