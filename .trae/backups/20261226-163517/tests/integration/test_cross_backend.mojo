"""Pruebas de integración entre backends CPU SIMD, GPU MAX y la capa HAL."""

from std.testing import TestSuite, assert_equal, assert_true

import tux_framework.api.hal as hal
from tux_framework.backend import cpu_simd
from facade import create_session, gpu_available, scale_f32


def test_gpu_availability_contract() raises:
    var available = gpu_available()
    var n = 256
    var src = List[Float32](length=n, fill=1.0)
    var dst = List[Float32](length=n, fill=0.0)
    var ran = scale_f32(src.unsafe_ptr(), dst.unsafe_ptr(), n, 2.0)
    if available:
        if ran:
            assert_equal(dst[0], 2.0)
            assert_equal(dst[n - 1], 2.0)
    else:
        assert_true(ran == False)


def test_cpu_vs_gpu_equivalence() raises:
    var n = 2048
    var src = List[Float32](length=n, fill=0.0)
    var cpu_out = List[Float32](length=n, fill=0.0)
    var gpu_out = List[Float32](length=n, fill=0.0)
    for i in range(n):
        src[i] = Float32(i % 37) * 0.125

    cpu_simd.scale_f32(src.unsafe_ptr(), cpu_out.unsafe_ptr(), n, 1.75)
    var ran = scale_f32(src.unsafe_ptr(), gpu_out.unsafe_ptr(), n, 1.75)
    if ran:
        for i in range(n):
            assert_equal(gpu_out[i], cpu_out[i])


def test_tier0_matches_cpu_reference() raises:
    var gpu = create_session()
    var rt = hal.discover_with_gpu(gpu, calibrate=False)
    var n = 20000
    var src = List[Float32](length=n, fill=0.0)
    var via_gpu = List[Float32](length=n, fill=0.0)
    var via_cpu = List[Float32](length=n, fill=0.0)
    var expected = List[Float32](length=n, fill=0.0)
    for i in range(n):
        src[i] = Float32(i % 101) - 50.0

    hal.scale_f32_gpu(rt, gpu, src.unsafe_ptr(), via_gpu.unsafe_ptr(), n, 2.5)
    hal.scale_f32(rt, src.unsafe_ptr(), via_cpu.unsafe_ptr(), n, 2.5)
    cpu_simd.scale_f32(src.unsafe_ptr(), expected.unsafe_ptr(), n, 2.5)
    for i in range(n):
        assert_equal(via_gpu[i], expected[i])
        assert_equal(via_cpu[i], expected[i])


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
