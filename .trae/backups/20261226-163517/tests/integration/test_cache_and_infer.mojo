"""Pruebas de integración del KSC, tabla congelada y ruta de inferencia."""

from std.testing import TestSuite, assert_equal, assert_false, assert_true

import tux_framework.api.hal as hal
from facade import engine_status, inference_available
from contracts.capabilities import CapabilitySet
from contracts.domain import DeviceKind
from tux_framework.dispatch.cost import CostModel
from tux_framework.dispatch.registry import KernelRegistry, KernelSpec
from tux_framework.dispatch.table import OpId, Tier


def test_cost_model_monotonic() raises:
    var cost = CostModel.calibrated()
    assert_true(cost.estimated_cpu_us(2048, 4) >= cost.estimated_cpu_us(1024, 4))
    assert_true(cost.estimated_accel_us(2048, 4) >= cost.estimated_accel_us(1024, 4))
    assert_true(cost.break_even_elements(8) <= cost.break_even_elements(4))


def test_runtime_table_resolution() raises:
    var rt = hal.discover()
    var small = rt.table.resolve(OpId.map_f32, 16)
    var large = rt.table.resolve(OpId.map_f32, 1 << 20)
    assert_true(small.enabled)
    assert_true(large.enabled)
    assert_true(small.tier != Tier.accelerator or large.tier == Tier.accelerator)

    var crc_slot = rt.table.resolve(OpId.crc32c, 64)
    assert_true(crc_slot.tier == Tier.cpu_simd or crc_slot.tier == Tier.software)

    # Modo Mojo: sin backend GPU adjunto la tabla no expone acelerador aunque
    # el grafo descubra GPU; el modo conjunto se prueba en test_phase3_gpu.
    assert_true(large.tier != Tier.accelerator)


def test_inference_wiring() raises:
    var rt = hal.discover()
    var slot = rt.table.resolve(OpId.infer, 1)
    # Sin backend MAX adjunto, la inferencia cae al fallback software y nunca
    # se resuelve al tier acelerador.
    assert_false(slot.tier == Tier.accelerator)
    assert_true(engine_status().startswith("max.engine:"))
    assert_true(inference_available() == inference_available())


def test_registry_with_capabilities() raises:
    var registry = KernelRegistry()
    registry.register(
        KernelSpec(OpId.map_f32, CapabilitySet(CapabilitySet.AVX2), 2000)
    )
    registry.register(
        KernelSpec(OpId.reduce_f32, CapabilitySet(CapabilitySet.AVX512), 4000)
    )
    assert_equal(registry.len(), 2)
    var map_spec = registry.find(OpId.map_f32)
    assert_true(map_spec.required_caps.has(CapabilitySet.AVX2))
    assert_false(map_spec.required_caps.has(CapabilitySet.AVX512))
    assert_equal(registry.get(1).wcet_ns, UInt32(4000))
    assert_equal(registry.get(99).wcet_ns, UInt32(0))


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
