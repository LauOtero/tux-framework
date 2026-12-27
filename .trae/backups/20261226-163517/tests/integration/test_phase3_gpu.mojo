"""Pruebas del modo conjunto Mojo+MAX: sesión GPU, offload y tensores residentes."""

from std.testing import TestSuite, assert_equal, assert_true

import tux_framework.api.hal as hal
from tux_framework.backend import cpu_simd
from contracts.config import Config
from contracts.domain import BackendId, DeviceKind
from contracts.errors import HalError, HalErrorKind
from tux_framework.dispatch.table import OpId, Tier
from facade import (
    alloc_device_tensor,
    copy_from_device,
    copy_to_device,
    create_session,
    map_f32_device,
    gpu_available,
    reduce_f32_device,
    scale_on_state,
    synchronize_device,
)


def _fill(n: Int) -> List[Float32]:
    var data = List[Float32](length=n, fill=0.0)
    for i in range(n):
        data[i] = Float32(i % 13) * 0.5 - 3.0
    return data^


def _close(a: Float32, b: Float32, rel: Float32 = 1e-4) -> Bool:
    var diff = a - b
    if diff < 0.0:
        diff = -diff
    var scale = b
    if scale < 0.0:
        scale = -scale
    return diff <= rel * scale + 1e-5


def test_session_and_runtime_binding() raises:
    var gpu = create_session()
    assert_equal(gpu.available(), gpu_available())
    var rt = hal.discover_with_gpu(gpu, calibrate=False)
    assert_equal(rt.gpu_backend, gpu.available())
    assert_true("gpu_backend=" in hal.diagnose(rt))
    if gpu.available():
        var slot = rt.table.resolve(OpId.map_f32, Int(1) << 20)
        assert_true(slot.tier == Tier.accelerator)


def test_map_parity_and_gpu_offload() raises:
    var gpu = create_session()
    var rt = hal.discover_with_gpu(gpu, calibrate=False)
    var n = 20000
    var src = _fill(n)
    var gpu_out = List[Float32](length=n, fill=0.0)
    var cpu_out = List[Float32](length=n, fill=0.0)

    hal.scale_f32_gpu(rt, gpu, src.unsafe_ptr(), gpu_out.unsafe_ptr(), n, 1.75)
    cpu_simd.scale_f32(src.unsafe_ptr(), cpu_out.unsafe_ptr(), n, 1.75)
    for i in range(n):
        assert_equal(gpu_out[i], cpu_out[i])

    if gpu.available():
        var direct = List[Float32](length=n, fill=0.0)
        var expected = List[Float32](length=n, fill=0.0)
        assert_true(
            scale_on_state(
                gpu.state_or_raise(),
                src.unsafe_ptr(),
                direct.unsafe_ptr(),
                n,
                2.5,
            )
        )
        cpu_simd.scale_f32(src.unsafe_ptr(), expected.unsafe_ptr(), n, 2.5)
        for i in range(n):
            assert_equal(direct[i], expected[i])


def test_reduce_deterministic_and_cpu_fallback() raises:
    var gpu = create_session()
    var rt = hal.discover_with_gpu(gpu, calibrate=False)
    var n = 20000
    var src = _fill(n)
    var cpu_sum = cpu_simd.sum_f32(src.unsafe_ptr(), n)

    var first = hal.reduce_f32_gpu(rt, gpu, src.unsafe_ptr(), n)
    var second = hal.reduce_f32_gpu(rt, gpu, src.unsafe_ptr(), n)
    assert_equal(first, second)
    assert_true(_close(first, cpu_sum))

    # Fallback determinista bit-idéntico a la referencia CPU.
    var cpu_cfg = Config.auto().with_prefer(BackendId.cpu_simd)
    assert_equal(
        hal.reduce_f32_gpu(rt, gpu, src.unsafe_ptr(), n, cpu_cfg), cpu_sum
    )
    var rt_cfg = Config.auto().as_realtime()
    assert_equal(
        hal.reduce_f32_gpu(rt, gpu, src.unsafe_ptr(), n, rt_cfg), cpu_sum
    )


def test_device_tensor_chain_without_host_roundtrips() raises:
    var gpu = create_session()
    if not gpu.available():
        return
    var n = 4096
    var src = _fill(n)
    var first = alloc_device_tensor[.float32](gpu, n)
    var second = alloc_device_tensor[.float32](gpu, n)
    assert_true(first.is_device())
    assert_equal(first.len(), n)
    assert_true(first.has_device_buffer())

    copy_to_device(gpu, first, src.unsafe_ptr())
    map_f32_device(gpu, first, second, 2.0)
    map_f32_device(gpu, second, first, 0.5)
    var out = List[Float32](length=n, fill=0.0)
    copy_from_device(gpu, first, out.unsafe_ptr())
    synchronize_device(gpu)

    for i in range(n):
        assert_equal(out[i], src[i])

    var reduced = reduce_f32_device(gpu, first)
    var cpu_sum = cpu_simd.sum_f32(src.unsafe_ptr(), n)
    assert_true(_close(reduced, cpu_sum))
    assert_equal(reduce_f32_device(gpu, first), reduced)


def test_device_tensor_validations() raises:
    var gpu = create_session()
    if not gpu.available():
        return
    var buf = alloc_device_tensor[.float32](gpu, 64)

    var rejected_realtime = False
    try:
        map_f32_device(gpu, buf, buf, 2.0, Config.auto().as_realtime())
    except HalError as error:
        rejected_realtime = error.kind == HalErrorKind.not_supported
    assert_true(rejected_realtime)

    var rejected_negative = False
    try:
        var bad = alloc_device_tensor[.float32](gpu, -1)
        _ = bad.len()
    except HalError as error:
        rejected_negative = error.kind == HalErrorKind.invalid_argument
    assert_true(rejected_negative)

    var rejected_lengths = False
    try:
        var other = alloc_device_tensor[.float32](gpu, 32)
        map_f32_device(gpu, buf, other)
    except HalError as error:
        rejected_lengths = error.kind == HalErrorKind.invalid_argument
    assert_true(rejected_lengths)


def test_quarantine_gpu_clears_backend() raises:
    var gpu = create_session()
    var rt = hal.discover_with_gpu(gpu, calibrate=False)
    if not gpu.available():
        return
    assert_true(rt.gpu_backend)
    if not hal.has_gpu(rt):
        return

    var gpu_id: UInt32 = UInt32(4294967295)
    for i in range(rt.graph.len()):
        var dev = rt.graph.get(i)
        if dev.kind == DeviceKind.gpu:
            gpu_id = dev.id
            break
    assert_true(gpu_id != UInt32(4294967295))
    assert_true(rt.quarantine_device(gpu_id))
    assert_true(not rt.gpu_backend)
    assert_true(
        rt.table.resolve(OpId.map_f32, 1 << 20).tier == Tier.cpu_simd
    )


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
