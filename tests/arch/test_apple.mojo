"""Pruebas de detección Apple Silicon y memoria unificada."""

from std.pathlib import Path
from std.sys.info import CompilationTarget
from std.testing import TestSuite, assert_equal, assert_true

from contracts.capabilities import CapabilitySet, empty_device
from contracts.domain import Arch, BackendId, MicroArch, OS, Vendor
from tux_framework.memory.zerocopy import ZeroCopyInfo
from tux_framework.sys.devicetree import probe_arm


def test_apple_silicon_dt_rule() raises:
    var compat = Path("tests/fixtures/compatible_apple.txt").read_text()
    var desc = empty_device()
    probe_arm(desc, compat, "processor : 0\nFeatures : fp asimd")
    assert_true(desc.arch == Arch.arm64)
    assert_equal(desc.vendor, Vendor.apple)
    assert_equal(desc.uarch, MicroArch.apple_m_series)
    assert_equal(desc.backend, BackendId.metal)
    assert_true(desc.caps.has(CapabilitySet.NEON))
    assert_true(desc.caps.has(CapabilitySet.UNIFIED_MEM))
    assert_true(desc.caps.has(CapabilitySet.GPU_COMPUTE))
    assert_true(desc.caps.has(CapabilitySet.NPU))
    assert_true(desc.caps.has(CapabilitySet.HYBRID_CORES))
    assert_true(desc.caps.has(CapabilitySet.CRC32_HW))
    assert_true(desc.caps.has(CapabilitySet.PMULL))
    assert_true(desc.caps.has(CapabilitySet.AES_HW))
    assert_true(desc.caps.has(CapabilitySet.SHA_HW))


def test_apple_unified_memory_probe() raises:
    var info = ZeroCopyInfo.probe()
    comptime if CompilationTarget.is_macos():
        assert_true(info.unified_available)
    else:
        assert_true(not info.unified_available)


def test_os_enum_contract() raises:
    assert_true(OS.linux == OS.linux)
    assert_true(OS.macos == OS.macos)
    assert_true(not (OS.linux == OS.macos))


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
