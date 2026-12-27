"""Pruebas unitarias y KAT del núcleo de tux_framework."""

from std.sys.info import size_of
from std.testing import TestSuite, assert_equal, assert_false, assert_true

import tux_framework.api.hal as hal
from tux_framework.backend.cpu_simd import crc32c
from contracts.domain import BackendId
from tux_framework.core.telemetry import (
    ENABLE_TELEMETRY,
    Telemetry,
    begin_cycles,
    elapsed_cycles,
)
from tux_framework.dispatch.table import DispatchSlot, DispatchTable, OpId, Tier


def test_crc32c_kat() raises:
    var data: List[UInt8] = [49, 50, 51, 52, 53, 54, 55, 56, 57]
    var got = crc32c(data.unsafe_ptr(), len(data))
    assert_equal(got, UInt32(0xE3069283))


def test_dispatch_table_frozen() raises:
    var table = DispatchTable()
    table.add(
        DispatchSlot(OpId.map_f32, Tier.cpu_simd, BackendId.cpu_simd, 0, 0, True)
    )
    table.freeze()
    var slot = table.resolve(OpId.map_f32, 128)
    assert_true(slot.enabled)
    assert_true(slot.tier == Tier.cpu_simd)


def test_discover_has_cpu() raises:
    var rt = hal.discover()
    assert_true(hal.device_count(rt) >= 1)


def test_scale_f32() raises:
    var rt = hal.discover()
    var src: List[Float32] = [1.0, 2.0, 3.0, 4.0, 5.0]
    var dst = List[Float32](length=len(src), fill=0.0)
    hal.scale_f32(rt, src.unsafe_ptr(), dst.unsafe_ptr(), len(src), 2.0)
    assert_equal(dst[0], 2.0)
    assert_equal(dst[4], 10.0)


def test_reduce_f32() raises:
    var rt = hal.discover()
    var src: List[Float32] = [1.0, 2.0, 3.0, 4.0]
    assert_equal(hal.reduce_f32(rt, src.unsafe_ptr(), len(src)), 10.0)


def test_telemetry_zero_cost_by_default() raises:
    # Sin `-Dtux_framework_TELEMETRY=true`, los contadores no existen (0 bytes) y
    # `begin_cycles`/`elapsed_cycles` se pliegan a 0.
    assert_false(ENABLE_TELEMETRY)
    assert_equal(size_of[Telemetry](), 0)
    assert_equal(begin_cycles(), UInt64(0))
    assert_equal(elapsed_cycles(UInt64(0)), UInt64(0))
    var rt = hal.discover()
    assert_false(hal.telemetry_enabled(rt))
    assert_equal(rt.telemetry.snapshot().total_calls(), UInt64(0))
    assert_true("desactivada" in hal.stats(rt))


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
