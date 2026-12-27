"""Pruebas unitarias del modelo de capacidades y del grafo de dispositivos."""

from std.testing import TestSuite, assert_equal, assert_false, assert_true

from contracts.capabilities import (
    CapabilitySet,
    DeviceDescriptor,
    DeviceGraph,
    MAX_DEVICES,
    empty_device,
)
from contracts.domain import Arch, BackendId, DeviceKind, MemorySpaceMask, MicroArch, Vendor


def test_capability_set() raises:
    var caps = CapabilitySet(0)
    assert_false(caps.has(CapabilitySet.AVX))

    caps = caps.add(CapabilitySet.AVX).add(CapabilitySet.AVX512)
    assert_true(caps.has(CapabilitySet.AVX))
    assert_true(caps.has(CapabilitySet.AVX512))
    assert_false(caps.has(CapabilitySet.NEON))

    var other = CapabilitySet(CapabilitySet.NEON)
    var joined = caps.join(other)
    assert_true(joined.has(CapabilitySet.AVX))
    assert_true(joined.has(CapabilitySet.NEON))

    var reduced = joined.without(CapabilitySet.AVX)
    assert_false(reduced.has(CapabilitySet.AVX))
    assert_true(reduced.has(CapabilitySet.AVX512))


def test_device_descriptor_optimal_width() raises:
    var desc = empty_device()
    desc.simd_bytes = 32
    assert_equal(desc.optimal_width[DType.float32](), 8)
    assert_equal(desc.optimal_width[DType.float64](), 4)
    assert_equal(desc.optimal_width[DType.uint8](), 32)

    desc.simd_bytes = 1
    assert_equal(desc.optimal_width[DType.float64](), 1)


def test_device_graph() raises:
    var graph = DeviceGraph()
    assert_equal(graph.len(), 0)
    assert_false(graph.has_kind(DeviceKind.gpu))
    assert_true(graph.preferred(DeviceKind.gpu).healthy == False)

    var cpu = empty_device()
    cpu.id = 0
    cpu.kind = DeviceKind.cpu
    cpu.healthy = True
    cpu.arch = Arch.x86_64
    graph.add(cpu)
    assert_equal(graph.len(), 1)
    assert_true(graph.has_kind(DeviceKind.cpu))
    assert_equal(graph.first_cpu().arch, Arch.x86_64)

    var gpu = cpu
    gpu.id = 1
    gpu.kind = DeviceKind.gpu
    gpu.caps = CapabilitySet(CapabilitySet.GPU_COMPUTE)
    gpu.backend = BackendId.cuda
    graph.add(gpu)
    assert_true(graph.has_kind(DeviceKind.gpu))
    assert_equal(graph.preferred(DeviceKind.gpu).backend, BackendId.cuda)
    assert_equal(graph.first_accelerator().id, UInt32(1))

    # Saturación determinista: nunca se supera MAX_DEVICES.
    for _ in range(MAX_DEVICES + 4):
        graph.add(cpu)
    assert_equal(graph.len(), MAX_DEVICES)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
