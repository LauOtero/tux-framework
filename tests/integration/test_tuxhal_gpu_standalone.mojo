"""Pruebas del componente MAX autónomo (`tux-framework-gpu` sin importar `tux-framework`)."""

from std.math import ceildiv
from std.origin import MutUntrackedOrigin
from std.testing import TestSuite, assert_almost_equal, assert_equal, assert_true

from contracts.tensor import QuantFormat
from facade import (
    BLOCK_SIZE,
    GpuSession,
    active_block_size,
    active_profile,
    active_vendor,
    alloc_device_tensor,
    copy_to_device,
    create_session,
    detect_quantization,
    engine_status,
    fuse_linear_on_state,
    gpu_available,
    gpu_profile,
    inference_available,
    plan_map,
    plan_reduce,
    reduce_f32_device,
    reduce_on_state,
    scale_on_state,
    synchronize_device,
)


def test_arch_profile_and_plan() raises:
    assert_true(active_vendor().byte_length() > 0)
    assert_true(active_profile().byte_length() > 0)
    assert_equal(BLOCK_SIZE, active_block_size())
    assert_true(active_block_size() >= 32 and active_block_size() <= 1024)

    var p = plan_map(1000)
    assert_equal(p.block, BLOCK_SIZE)
    assert_equal(p.grid, ceildiv(1000, BLOCK_SIZE))
    var r = plan_reduce(1000)
    assert_equal(r.chunks, p.grid)
    assert_equal(r.grid, p.grid)
    assert_equal(plan_map(0).grid, 0)
    assert_equal(plan_reduce(0).chunks, 0)


def test_session_matches_operator_availability() raises:
    var gpu = create_session()
    assert_equal(gpu.available(), gpu_available())
    assert_true(gpu_profile().byte_length() > 0)


def test_operators_parity_and_calibration() raises:
    var gpu = create_session()
    if not gpu.available():
        return
    var n = 1024
    var src = List[Float32](length=n, fill=0.0)
    for i in range(n):
        src[i] = Float32(i % 23) - 11.0
    var dst = List[Float32](length=n, fill=0.0)
    var expected = Float32(0)
    for i in range(n):
        expected += src[i]

    var state = gpu.state_or_raise()
    assert_true(
        scale_on_state(state, src.unsafe_ptr(), dst.unsafe_ptr(), n, 2.5)
    )
    for i in range(n):
        assert_almost_equal(dst[i], src[i] * 2.5, atol=1e-4)
    assert_true(
        fuse_linear_on_state(state, src.unsafe_ptr(), dst.unsafe_ptr(), n, 2.0, 1.0)
    )
    for i in range(n):
        assert_almost_equal(dst[i], src[i] * 2.0 + 1.0, atol=1e-4)

    var total = reduce_on_state(state, src.unsafe_ptr(), n)
    assert_true(Bool(total))
    assert_almost_equal(total.value(), expected, atol=1e-2)

    var m = gpu.measure_gpu(
        src.unsafe_ptr().unsafe_origin_cast[MutUntrackedOrigin]().as_imm()
    )
    assert_true(m.available)
    assert_true(m.accel_bw > 0)
    assert_true(m.link_bw > 0)
    assert_true(m.launch_us > 0)
    assert_true(m.sync_us > 0)
    # Mantener `src` vivo hasta después del kernel (punteros sin origin rastreado).
    _ = len(src)


def test_device_tensor_chain() raises:
    var gpu = create_session()
    if not gpu.available():
        return
    var n = 512
    var src = List[Float32](length=n, fill=0.0)
    for i in range(n):
        src[i] = Float32(i) * 0.25
    var expected = Float32(0)
    for i in range(n):
        expected += src[i]

    var dev = alloc_device_tensor[.float32](gpu, n)
    copy_to_device(gpu, dev, src.unsafe_ptr())
    synchronize_device(gpu)
    assert_almost_equal(reduce_f32_device(gpu, dev), expected, atol=1e-2)
    _ = len(src)


def test_engine_status_and_quant_detection() raises:
    assert_true(engine_status().startswith("max.engine:"))
    assert_true(inference_available() == inference_available())
    assert_true(
        detect_quantization("tests/fixtures/model_fp8_ident.mef")
        == QuantFormat.mxfp8
    )
    assert_true(
        detect_quantization("tests/fixtures/model_add_cpu.mef")
        == QuantFormat.none
    )
    assert_true(detect_quantization("inexistente.mef") == QuantFormat.none)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
