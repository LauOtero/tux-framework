"""Known Answer Tests de dispatch, KSC y modelo de coste."""

from std.testing import TestSuite, assert_equal, assert_true

from tux_framework.backend.cpu_simd import scale_f32_scalar
from contracts.capabilities import CapabilitySet
from contracts.domain import BackendId
from tux_framework.dispatch.cost import CostModel
from tux_framework.dispatch.specialization import scale_f32_dispatch
from tux_framework.dispatch.table import DispatchSlot, DispatchTable, OpId, Tier


def test_ksc_kat_short_lengths() raises:
    # Longitudes que fuerzan restos y bordes del bucle vectorizado.
    for n in range(0, 40):
        var src = List[Float32](length=n, fill=0.0)
        var dst = List[Float32](length=n, fill=0.0)
        var expected = List[Float32](length=n, fill=0.0)
        for i in range(n):
            src[i] = Float32(i)
        scale_f32_scalar(src.unsafe_ptr(), expected.unsafe_ptr(), n, 2.0)
        scale_f32_dispatch(src.unsafe_ptr(), dst.unsafe_ptr(), n, 2.0)
        for i in range(n):
            assert_equal(dst[i], expected[i])


def test_ksc_kat_large_length() raises:
    var n = 4096
    var src = List[Float32](length=n, fill=1.5)
    var dst = List[Float32](length=n, fill=0.0)
    scale_f32_dispatch(src.unsafe_ptr(), dst.unsafe_ptr(), n, 4.0)
    assert_equal(dst[0], 6.0)
    assert_equal(dst[n - 1], 6.0)


def test_dispatch_kat_priority() raises:
    var table = DispatchTable()
    table.add(DispatchSlot(OpId.map_f32, Tier.software, BackendId.software, 0, 0, True))
    table.add(DispatchSlot(OpId.map_f32, Tier.cpu_simd, BackendId.cpu_simd, 0, 0, True))
    table.add(DispatchSlot(OpId.map_f32, Tier.accelerator, BackendId.cuda, 2048, 0, True))
    table.freeze()

    assert_true(table.resolve(OpId.map_f32, 1).tier == Tier.cpu_simd)
    assert_true(table.resolve(OpId.map_f32, 2047).tier == Tier.cpu_simd)
    assert_true(table.resolve(OpId.map_f32, 2048).tier == Tier.accelerator)
    assert_equal(table.resolve(OpId.map_f32, 2048).backend, BackendId.cuda)


def test_cost_model_kat() raises:
    var cost = CostModel.calibrated()
    # Si el enlace de staging no deja ventaja neta, se usa el default conservador.
    assert_equal(cost.break_even_elements(4), 16384)
    assert_true(cost.estimated_accel_us(4096, 4) >= cost.estimated_accel_us(64, 4))
    assert_true(cost.estimated_cpu_us(1024, 4) >= 1)


def test_capability_mask_kat() raises:
    var caps = CapabilitySet(CapabilitySet.AVX2)
    assert_true(caps.has(CapabilitySet.AVX2))
    assert_true((caps.bits & CapabilitySet.AVX2) == CapabilitySet.AVX2)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
