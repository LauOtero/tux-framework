"""Pruebas unitarias de la tabla de dispatch congelada y del KSC."""

from std.testing import TestSuite, assert_equal, assert_false, assert_true

from tux_framework.backend.cpu_simd import scale_f32_scalar
from contracts.domain import BackendId
from tux_framework.dispatch.specialization import scale_f32_dispatch
from tux_framework.dispatch.table import DispatchSlot, DispatchTable, OpId, Tier
from tux_framework.dispatch.cost import CostModel
from tux_framework.dispatch.registry import KernelRegistry, KernelSpec
from contracts.capabilities import CapabilitySet


def test_resolution_by_threshold() raises:
    var table = DispatchTable()
    table.add(DispatchSlot(OpId.map_f32, Tier.software, BackendId.software, 0, 0, True))
    table.add(DispatchSlot(OpId.map_f32, Tier.cpu_simd, BackendId.cpu_simd, 0, 0, True))
    table.add(DispatchSlot(OpId.map_f32, Tier.accelerator, BackendId.cuda, 1024, 0, True))
    table.freeze()
    assert_true(table.is_frozen())

    assert_true(table.resolve(OpId.map_f32, 512).tier == Tier.cpu_simd)
    assert_true(table.resolve(OpId.map_f32, 1023).tier == Tier.cpu_simd)
    assert_true(table.resolve(OpId.map_f32, 1024).tier == Tier.accelerator)
    assert_equal(table.resolve(OpId.map_f32, 4096).backend, BackendId.cuda)


def test_fallback_lowest_tier_and_universal() raises:
    var table = DispatchTable()
    # Ningún slot cumple su umbral para elems=10: se elige el menor tier.
    table.add(DispatchSlot(OpId.reduce_f32, Tier.cpu_simd, BackendId.cpu_simd, 100, 0, True))
    table.add(DispatchSlot(OpId.reduce_f32, Tier.software, BackendId.software, 0, 0, True))
    table.freeze()
    var slot = table.resolve(OpId.reduce_f32, 10)
    assert_true(slot.tier == Tier.software)
    assert_true(slot.backend == BackendId.software)

    # Operación sin slots: fallback software universal.
    var unknown = table.resolve(OpId.infer, 10)
    assert_true(unknown.tier == Tier.software)
    assert_true(unknown.backend == BackendId.software)
    assert_true(unknown.enabled)


def test_disabled_slot_ignored() raises:
    var table = DispatchTable()
    table.add(DispatchSlot(OpId.crc32c, Tier.cpu_simd, BackendId.cpu_simd, 0, 0, False))
    table.freeze()
    var slot = table.resolve(OpId.crc32c, 32)
    assert_true(slot.tier == Tier.software)
    assert_true(slot.backend == BackendId.software)


def test_table_capacity() raises:
    var table = DispatchTable()
    for _ in range(32):
        table.add(DispatchSlot(OpId.generic, Tier.software, BackendId.software, 0, 0, True))
    assert_equal(table.len(), 16)


def test_ksc_matches_scalar() raises:
    var n = 37
    var src = List[Float32](length=n, fill=0.0)
    var dst = List[Float32](length=n, fill=0.0)
    var expected = List[Float32](length=n, fill=0.0)
    for i in range(n):
        src[i] = Float32(i) * 0.5
    scale_f32_scalar(src.unsafe_ptr(), expected.unsafe_ptr(), n, 3.0)
    scale_f32_dispatch(src.unsafe_ptr(), dst.unsafe_ptr(), n, 3.0)
    for i in range(n):
        assert_equal(dst[i], expected[i])


def test_cost_model_and_registry() raises:
    var cost = CostModel.calibrated()
    var threshold = cost.break_even_elements(4)
    assert_true(threshold >= 1024)
    assert_true(threshold <= 1_048_576)
    assert_true(cost.estimated_accel_us(1, 4) >= cost.launch_us)

    var registry = KernelRegistry()
    assert_equal(registry.len(), 0)
    registry.register(KernelSpec(OpId.map_f32, CapabilitySet(CapabilitySet.AVX2), 1200))
    registry.register(KernelSpec(OpId.crc32c, CapabilitySet(0), 300))
    assert_equal(registry.len(), 2)
    assert_equal(registry.find(OpId.map_f32).wcet_ns, UInt32(1200))
    assert_equal(registry.find(OpId.infer).wcet_ns, UInt32(0))
    assert_false(registry.find(OpId.infer).required_caps.has(CapabilitySet.AVX2))


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
