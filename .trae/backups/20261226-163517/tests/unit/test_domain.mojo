"""Pruebas unitarias de los tipos de dominio de tux_framework."""

from std.testing import TestSuite, assert_false, assert_true

from contracts.domain import (
    Arch,
    BackendId,
    DeviceKind,
    MemorySpace,
    MemorySpaceMask,
    MicroArch,
    OS,
    Vendor,
)


def test_enums_equatable() raises:
    assert_true(Arch.x86_64 == Arch.x86_64)
    assert_false(Arch.x86_64 == Arch.arm64)
    assert_true(DeviceKind.gpu == DeviceKind.gpu)
    assert_false(DeviceKind.gpu == DeviceKind.cpu)
    assert_true(BackendId.cuda == BackendId.cuda)
    assert_true(MemorySpace.managed == MemorySpace.managed)
    assert_true(OS.linux == OS.linux)
    assert_false(OS.linux == OS.macos)
    assert_true(Vendor.amd == Vendor.amd)
    assert_true(MicroArch.generic == MicroArch.generic)


def test_memory_space_mask() raises:
    var mask = MemorySpaceMask(MemorySpaceMask.HOST | MemorySpaceMask.DEVICE)
    assert_true(mask.has(MemorySpaceMask.HOST))
    assert_true(mask.has(MemorySpaceMask.DEVICE))
    assert_false(mask.has(MemorySpaceMask.DMABUF))

    var joined = mask.join(MemorySpaceMask.DMABUF)
    assert_true(joined.has(MemorySpaceMask.DMABUF))

    var reduced = joined.without(MemorySpaceMask.HOST)
    assert_false(reduced.has(MemorySpaceMask.HOST))
    assert_true(reduced.has(MemorySpaceMask.DEVICE))


def test_enum_writable() raises:
    assert_true(String("{}").format(Arch.arm64) == "Arch.arm64")
    assert_true(String("{}").format(OS.macos) == "OS.macos")
    assert_true(String("{}").format(Vendor.nvidia) == "Vendor.nvidia")
    assert_true(String("{}").format(BackendId.metal) == "BackendId.metal")
    assert_true(String("{}").format(MemorySpace.pinned) == "MemorySpace.pinned")


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
