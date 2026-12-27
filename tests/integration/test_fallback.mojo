"""Pruebas de integración de la fachada Tier 0 y la escalera de fallback."""

from std.testing import TestSuite, assert_equal, assert_false, assert_true

import tux_framework.api.hal as hal
from contracts.domain import DeviceKind
from contracts.errors import HalError, HalErrorKind
from tux_framework.dispatch.table import OpId, Tier
from contracts.placement import PlacementPolicy


def test_discover_and_diagnose() raises:
    var rt = hal.discover()
    assert_true(hal.device_count(rt) >= 1)
    assert_true(rt.ready)
    assert_true(rt.table.is_frozen())
    assert_equal(rt.graph.first_cpu().kind, DeviceKind.cpu)
    assert_equal(hal.has_gpu(rt), rt.graph.has_kind(DeviceKind.gpu))

    var report = hal.diagnose(rt)
    assert_true("tux-framework" in report)
    assert_true("devices=" in report)
    assert_true("kind=" in report)


def test_scale_f32_noop_and_negative() raises:
    var rt = hal.discover()
    var src: List[Float32] = [1.0, 2.0]
    var dst = List[Float32](length=2, fill=9.0)

    hal.scale_f32(rt, src.unsafe_ptr(), dst.unsafe_ptr(), 0, 2.0)
    assert_equal(dst[0], 9.0)

    var raised = False
    try:
        hal.scale_f32(rt, src.unsafe_ptr(), dst.unsafe_ptr(), -1, 2.0)
    except HalError as error:
        raised = error.kind == HalErrorKind.invalid_argument
    assert_true(raised)


def test_scale_f32_threshold_paths() raises:
    var rt = hal.discover()
    var small = 64
    var src_s = List[Float32](length=small, fill=1.25)
    var dst_s = List[Float32](length=small, fill=0.0)
    hal.scale_f32(rt, src_s.unsafe_ptr(), dst_s.unsafe_ptr(), small, 2.0)
    assert_equal(dst_s[small - 1], 2.5)

    # Supera el umbral conservador (16384): puede ejecutarse en acelerador o
    # degradar a CPU.
    var big = 32768
    var src_b = List[Float32](length=big, fill=0.0)
    var dst_b = List[Float32](length=big, fill=0.0)
    for i in range(big):
        src_b[i] = Float32(i) * 0.25
    hal.scale_f32(rt, src_b.unsafe_ptr(), dst_b.unsafe_ptr(), big, 3.0)
    assert_equal(dst_b[0], 0.0)
    assert_equal(dst_b[big - 1], Float32(big - 1) * 0.25 * 3.0)

    var slot_small = rt.table.resolve(OpId.map_f32, small)
    var slot_big = rt.table.resolve(OpId.map_f32, big)
    assert_true(slot_small.tier == Tier.cpu_simd or slot_small.tier == Tier.software)
    assert_true(slot_big.tier == Tier.accelerator or slot_big.tier == Tier.cpu_simd)


def test_reduce_and_crc_errors() raises:
    var rt = hal.discover()
    var data: List[UInt8] = [49, 50, 51, 52, 53, 54, 55, 56, 57]

    var reduced_raised = False
    try:
        _ = hal.reduce_f32(rt, data.unsafe_ptr().unsafe_bitcast[Float32](), -3)
    except HalError as error:
        reduced_raised = error.kind == HalErrorKind.invalid_argument
    assert_true(reduced_raised)

    var crc_raised = False
    try:
        _ = hal.crc32c(rt, data.unsafe_ptr(), -1)
    except HalError as error:
        crc_raised = error.kind == HalErrorKind.invalid_argument
    assert_true(crc_raised)

    assert_equal(hal.crc32c(rt, data.unsafe_ptr(), len(data)), UInt32(0xE3069283))


def test_config_builders() raises:
    var cfg = hal.Config.auto()
    assert_true(cfg.policy == PlacementPolicy.auto)
    assert_false(cfg.realtime)
    assert_equal(cfg.budget_ns, UInt32(0))

    var rt_cfg = cfg.as_realtime()
    assert_true(rt_cfg.realtime)
    assert_true(rt_cfg.policy == PlacementPolicy.staging)

    var timed = cfg.with_budget_ns(5000)
    assert_equal(timed.budget_ns, UInt32(5000))
    assert_true(cfg.budget_ns == UInt32(0))

    var staged = cfg.with_policy(PlacementPolicy.staging)
    assert_true(staged.policy == PlacementPolicy.staging)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
