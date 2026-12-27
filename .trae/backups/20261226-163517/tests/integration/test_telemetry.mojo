"""Pruebas de telemetría (F2) y calibración empírica (F5).

Esta suite se ejecuta en `scripts/run-tests.sh` con
`-Dtux_framework_TELEMETRY=true`; en el resto de suites la telemetría queda
desactivada (0 bytes en `Runtime`).
"""

from std.memory import unsafe_stack_allocation
from std.testing import TestSuite, assert_equal, assert_true
from std.time import perf_counter_ns

import tux_framework.api.hal as hal
from contracts.domain import BackendId, DeviceKind
from tux_framework.core.telemetry import ENABLE_TELEMETRY
from tux_framework.dispatch.cost import CostModel
from tux_framework.dispatch.table import OpId, Tier


def test_telemetry_enabled_counts() raises:
    assert_true(ENABLE_TELEMETRY)
    var rt = hal.discover()
    assert_true(rt.telemetry.enabled())
    assert_true(hal.telemetry_enabled(rt))
    assert_equal(rt.telemetry.snapshot().total_calls(), 0)

    var src = unsafe_stack_allocation[64, Float32]()
    var dst = unsafe_stack_allocation[64, Float32]()
    for i in range(64):
        src.unsafe_store(i, Float32(Float64(i) * 0.5))
    hal.scale_f32(rt, src, dst, 64, 2.0)
    var total = hal.reduce_f32(rt, src, 64)
    assert_true(total > 0.0)
    var data = unsafe_stack_allocation[9, UInt8]()
    var text = "123456789"
    var bytes = text.as_bytes()
    for i in range(9):
        data.unsafe_store(i, bytes[i])
    assert_equal(hal.crc32c(rt, data, 9), UInt32(0xE3069283))

    var snap = rt.telemetry.snapshot()
    assert_true(snap.total_calls() >= 3)
    assert_true(snap.total_bytes() >= UInt64(64 * 4 * 2 + 9))
    assert_true(snap.total_cycles() > 0)
    assert_true(
        snap.calls_for(OpId.map_f32, Tier.cpu_simd, BackendId.cpu_simd) >= 1
    )
    assert_true(
        snap.calls_for(OpId.reduce_f32, Tier.cpu_simd, BackendId.cpu_simd)
        >= 1
    )
    assert_true(
        snap.calls_for(OpId.crc32c, Tier.cpu_simd, BackendId.cpu_simd) >= 1
    )

    rt.telemetry.record(
        OpId.map_f32, Tier.cpu_simd, BackendId.cpu_simd, 16, UInt64(10), True
    )
    assert_equal(rt.telemetry.snapshot().total_fallbacks(), 1)

    var report = hal.stats(rt)
    assert_true("telemetry: activada" in report)
    assert_true("calls=" in report)
    assert_true("fallbacks=" in report)

    rt.telemetry.reset()
    assert_equal(rt.telemetry.snapshot().total_calls(), 0)
    assert_equal(rt.telemetry.snapshot().total_fallbacks(), 0)


def test_empirical_calibration() raises:
    var rt = hal.discover()
    var t0 = perf_counter_ns()
    var empirical = CostModel.measure_empirical(rt)
    var elapsed = perf_counter_ns() - t0
    assert_true(empirical.cpu_bw_mb_s > 0)
    assert_true(empirical.accel_bw_mb_s > 0)
    assert_true(empirical.link_mb_s > 0)
    assert_true(empirical.launch_us > 0)
    assert_true(empirical.sync_us > 0)
    var be = empirical.break_even_elements(4)
    assert_true(be >= 1024 and be <= 1_048_576)
    # Presupuesto acotado del micro-benchmark (holgado para host compartido).
    assert_true(elapsed < 10_000_000)

    var via_hal = hal.calibrate(rt)
    assert_true(via_hal.cpu_bw_mb_s > 0)
    assert_true(via_hal.launch_us > 0)


def test_discover_calibrate_builds_threshold() raises:
    var rt = hal.discover(calibrate=True)
    assert_true(rt.cost.cpu_bw_mb_s > 0)
    assert_true(rt.cost.accel_bw_mb_s > 0)
    assert_true(rt.cost.link_mb_s > 0)
    var slot = rt.table.resolve(OpId.map_f32, Int(1) << 20)
    # Modo Mojo: sin backend GPU adjunto la tabla no expone acelerador; la
    # calibración GPU del modo conjunto se prueba en test_phase3_gpu.
    assert_true(slot.tier != Tier.accelerator)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
