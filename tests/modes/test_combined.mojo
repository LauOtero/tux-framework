"""Modo combinado: `tux-framework` + `tux-framework-gpu` integrados sin conflictos.

Se ejecuta con `-I src/tux_framework_common -I src/tux_framework_gpu -I src`.
"""

from std.testing import TestSuite, assert_almost_equal, assert_equal, assert_true

import tux_framework.api.hal as hal
from tux_framework.backend import cpu_simd
from tux_framework.dispatch.fusion import fuse_scale_bias_gpu
from tux_framework.dispatch.table import OpId, Tier
from facade import create_session, gpu_available


def test_combined_discover_and_offload() raises:
    var gpu = create_session()
    var rt = hal.discover_with_gpu(gpu, calibrate=True)
    assert_equal(rt.gpu_backend, gpu.available())
    assert_true(rt.cost.cpu_bw_mb_s > 0)
    assert_true(rt.cost.accel_bw_mb_s > 0)

    if gpu.available():
        var slot = rt.table.resolve(OpId.map_f32, Int(1) << 20)
        assert_true(slot.tier == Tier.accelerator)

    var n = 20000
    var src = List[Float32](length=n, fill=0.0)
    var out_gpu = List[Float32](length=n, fill=0.0)
    var out_cpu = List[Float32](length=n, fill=0.0)
    for i in range(n):
        src[i] = Float32(i % 31) - 15.0

    hal.scale_f32_gpu(rt, gpu, src.unsafe_ptr(), out_gpu.unsafe_ptr(), n, 1.5)
    cpu_simd.scale_f32(src.unsafe_ptr(), out_cpu.unsafe_ptr(), n, 1.5)
    for i in range(n):
        assert_equal(out_gpu[i], out_cpu[i])

    var r_gpu = hal.reduce_f32_gpu(rt, gpu, src.unsafe_ptr(), n)
    var r_cpu = hal.reduce_f32(rt, src.unsafe_ptr(), n)
    assert_almost_equal(r_gpu, r_cpu, atol=1e-2)

    var fused = List[Float32](length=n, fill=0.0)
    var ok = fuse_scale_bias_gpu(gpu, src.unsafe_ptr(), fused.unsafe_ptr(), n, 2.0, 1.0)
    if ok:
        assert_almost_equal(fused[n - 1], src[n - 1] * 2.0 + 1.0, atol=1e-4)
    _ = len(src)


def test_combined_without_gpu_is_safe() raises:
    # Aunque no haya GPU, el modo combinado degrada a CPU sin fallar.
    var gpu = create_session()
    var rt = hal.discover_with_gpu(gpu, calibrate=False)
    var n = 64
    var src = List[Float32](length=n, fill=2.0)
    var dst = List[Float32](length=n, fill=0.0)
    hal.scale_f32_gpu(rt, gpu, src.unsafe_ptr(), dst.unsafe_ptr(), n, 4.0)
    assert_equal(dst[0], 8.0)
    assert_equal(gpu_available(), gpu.available())


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
