"""Pruebas de Fase I: Config, KernelRegistry, WCET y cuarentena."""

from std.testing import TestSuite, assert_equal, assert_false, assert_true

import tux_framework.api.hal as hal
from contracts.capabilities import CapabilitySet
from contracts.config import Config
from contracts.domain import BackendId
from contracts.errors import HalError, HalErrorKind
from tux_framework.dispatch.registry import KernelRegistry, KernelSpec
from tux_framework.dispatch.table import DispatchSlot, DispatchTable, OpId, Tier


def test_resolve_with_config_prefer_and_realtime() raises:
    var table = DispatchTable()
    table.add(
        DispatchSlot(OpId.map_f32, Tier.software, BackendId.software, 0, 100, True)
    )
    table.add(
        DispatchSlot(
            OpId.map_f32, Tier.cpu_simd, BackendId.cpu_simd, 0, 2000, True
        )
    )
    table.add(
        DispatchSlot(OpId.map_f32, Tier.accelerator, BackendId.cuda, 1024, 8000, True)
    )
    table.freeze()

    var auto = Config.auto()
    assert_equal(table.resolve_with_config(OpId.map_f32, 4096, auto).backend, BackendId.cuda)

    var prefer_cpu = auto.with_prefer(BackendId.cpu_simd)
    assert_equal(
        table.resolve_with_config(OpId.map_f32, 4096, prefer_cpu).backend,
        BackendId.cpu_simd,
    )

    # Preferencia a un backend ausente: degrada a la resolución normal.
    var prefer_rocm = auto.with_prefer(BackendId.rocm)
    assert_equal(
        table.resolve_with_config(OpId.map_f32, 4096, prefer_rocm).backend,
        BackendId.cuda,
    )

    # En tiempo real se excluye el tier acelerador aunque se prefiera.
    var rt_cfg = prefer_cpu.as_realtime()
    var slot_rt = table.resolve_with_config(OpId.map_f32, 4096, rt_cfg)
    assert_false(slot_rt.tier == Tier.accelerator)
    assert_equal(slot_rt.backend, BackendId.cpu_simd)

    var prefer_cuda_rt = auto.with_prefer(BackendId.cuda).as_realtime()
    var slot_rt2 = table.resolve_with_config(OpId.map_f32, 4096, prefer_cuda_rt)
    assert_false(slot_rt2.tier == Tier.accelerator)


def test_quarantine_backend_disables_slots() raises:
    var table = DispatchTable()
    table.add(
        DispatchSlot(OpId.map_f32, Tier.cpu_simd, BackendId.cpu_simd, 0, 2000, True)
    )
    table.add(
        DispatchSlot(OpId.map_f32, Tier.accelerator, BackendId.cuda, 0, 8000, True)
    )
    table.freeze()
    assert_equal(table.enabled_count(OpId.map_f32), 2)
    var disabled = table.quarantine_backend(BackendId.cuda)
    assert_equal(disabled, 1)
    assert_equal(table.enabled_count(OpId.map_f32), 1)
    var slot = table.resolve(OpId.map_f32, 100000)
    assert_equal(slot.backend, BackendId.cpu_simd)


def test_kernel_registry_capability_filtering() raises:
    var registry = KernelRegistry()
    var spec = KernelSpec(
        OpId.map_f32, CapabilitySet(CapabilitySet.AVX2), 1200, BackendId.cpu_simd
    )
    registry.register(spec)
    registry.register(
        KernelSpec(OpId.crc32c, CapabilitySet(0), 300, BackendId.cpu_simd)
    )
    assert_true(registry.supports(spec, CapabilitySet(CapabilitySet.AVX2)))
    assert_false(registry.supports(spec, CapabilitySet(CapabilitySet.AVX)))
    assert_true(registry.supports(registry.find(OpId.crc32c), CapabilitySet(0)))
    assert_true(
        registry.is_available(OpId.map_f32, CapabilitySet(CapabilitySet.AVX2))
    )
    assert_false(
        registry.is_available(OpId.map_f32, CapabilitySet(CapabilitySet.AVX))
    )
    assert_equal(registry.wcet_ns(OpId.map_f32), UInt32(1200))


def test_runtime_registry_and_wcet_slots() raises:
    var rt = hal.discover()
    assert_true(rt.registry.len() >= 4)
    var spec = rt.registry.find_for(OpId.map_f32, BackendId.cpu_simd)
    assert_equal(spec.wcet_ns, UInt32(2000))
    assert_equal(
        rt.table.resolve(OpId.map_f32, 8).wcet_ns, UInt32(2000)
    )
    assert_equal(
        rt.table.resolve(OpId.reduce_f32, 8).wcet_ns, UInt32(4000)
    )
    assert_equal(
        rt.table.resolve(OpId.crc32c, 8).wcet_ns, UInt32(1000)
    )
    assert_true("kernels=" in hal.diagnose(rt))


def test_wcet_budget_enforcement_in_facade() raises:
    var rt = hal.discover()
    var src: List[Float32] = [1.0, 2.0, 3.0, 4.0]
    var dst = List[Float32](length=4, fill=0.0)
    var strict = Config.auto().with_budget_ns(1)
    var raised = 0
    try:
        hal.scale_f32(rt, src.unsafe_ptr(), dst.unsafe_ptr(), 4, 2.0, strict)
    except HalError as error:
        if error.kind == HalErrorKind.wcet_exceeded:
            raised += 1
    try:
        _ = hal.reduce_f32(rt, src.unsafe_ptr(), 4, strict)
    except HalError as error:
        if error.kind == HalErrorKind.wcet_exceeded:
            raised += 1
    var bytes: List[UInt8] = [49, 50, 51, 52, 53, 54, 55, 56, 57]
    try:
        _ = hal.crc32c(rt, bytes.unsafe_ptr(), len(bytes), strict)
    except HalError as error:
        if error.kind == HalErrorKind.wcet_exceeded:
            raised += 1
    try:
        _ = hal.crc(rt, hal.CrcAlgorithm.crc_32_iscsi, bytes.unsafe_ptr(), len(bytes), strict)
    except HalError as error:
        if error.kind == HalErrorKind.wcet_exceeded:
            raised += 1
    assert_equal(raised, 4)

    # Con presupuesto suficiente la operación se ejecuta normalmente.
    var ok_cfg = Config.auto().with_budget_ns(5000)
    hal.scale_f32(rt, src.unsafe_ptr(), dst.unsafe_ptr(), 4, 3.0, ok_cfg)
    assert_equal(dst[3], 12.0)
    assert_equal(hal.reduce_f32(rt, src.unsafe_ptr(), 4, ok_cfg), 10.0)
    assert_equal(
        hal.crc32c(rt, bytes.unsafe_ptr(), len(bytes), ok_cfg),
        UInt32(0xE3069283),
    )


def test_realtime_avoids_accelerator_slot() raises:
    var rt = hal.discover()
    var rt_cfg = Config.auto().as_realtime()
    var slot = rt.table.resolve_with_config(OpId.map_f32, 1 << 20, rt_cfg)
    assert_false(slot.tier == Tier.accelerator)
    # Ejecución en modo tiempo real sin tocar GPU.
    var n = 32
    var src = List[Float32](length=n, fill=1.0)
    var dst = List[Float32](length=n, fill=0.0)
    hal.scale_f32(rt, src.unsafe_ptr(), dst.unsafe_ptr(), n, 2.0, rt_cfg)
    assert_equal(dst[n - 1], 2.0)


def test_runtime_quarantine_device() raises:
    var rt = hal.discover()
    var before = rt.table.enabled_count(OpId.map_f32)
    var ok = rt.quarantine_device(0)
    assert_true(ok)
    assert_false(rt.graph.get(0).healthy)
    var after = rt.table.enabled_count(OpId.map_f32)
    assert_true(after < before)
    # La resolución sigue siendo válida (fallback software universal).
    var slot = rt.table.resolve_with_config(OpId.map_f32, 16, Config.auto())
    assert_true(slot.enabled)
    assert_equal(slot.backend, BackendId.software)
    # Dispositivo inexistente no aborta y devuelve False.
    assert_false(rt.quarantine_device(99))
    # La operación sigue degradando de forma segura a software/escalar.
    var src: List[Float32] = [1.0, 2.0]
    var dst = List[Float32](length=2, fill=0.0)
    hal.scale_f32(rt, src.unsafe_ptr(), dst.unsafe_ptr(), 2, 4.0)
    assert_equal(dst[1], 8.0)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
