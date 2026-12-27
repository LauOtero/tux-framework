"""Pruebas de detección ARM64 con Device Tree y cpuinfo sintéticos."""

from std.pathlib import Path
from std.testing import TestSuite, assert_equal, assert_true

from contracts.capabilities import CapabilitySet, empty_device
from contracts.domain import Arch, BackendId, MicroArch, Vendor
from tux_framework.sys.devicetree import probe_arm


def test_arm_rk3588_from_fixtures() raises:
    var compat = Path("tests/fixtures/compatible_rk3588.txt").read_text()
    var cpuinfo = Path("tests/fixtures/cpuinfo_arm_rk3588.txt").read_text()
    var desc = empty_device()
    probe_arm(desc, compat, cpuinfo)
    assert_true(desc.arch == Arch.arm64)
    assert_equal(desc.vendor, Vendor.rockchip)
    assert_equal(desc.uarch, MicroArch.rockchip_rk3588)
    assert_equal(desc.backend, BackendId.rkmpp)
    assert_true(desc.caps.has(CapabilitySet.NEON))
    assert_true(desc.caps.has(CapabilitySet.SVE))
    assert_true(desc.caps.has(CapabilitySet.SVE2))
    assert_true(desc.caps.has(CapabilitySet.NPU))
    assert_true(desc.caps.has(CapabilitySet.DMA_BUF))
    assert_true(desc.caps.has(CapabilitySet.CRC32_HW))
    assert_true(desc.caps.has(CapabilitySet.PMULL))
    assert_true(desc.caps.has(CapabilitySet.AES_HW))
    assert_true(desc.caps.has(CapabilitySet.SHA_HW))
    assert_equal(desc.simd_bytes, 32)


def test_arm_generic_fallback() raises:
    var desc = empty_device()
    probe_arm(desc, "", "processor : 0\nFeatures : fp asimd")
    assert_true(desc.arch == Arch.arm64)
    assert_true(desc.caps.has(CapabilitySet.NEON))
    assert_true(not desc.caps.has(CapabilitySet.CRC32_HW))
    assert_true(not desc.caps.has(CapabilitySet.PMULL))
    assert_equal(desc.vendor, Vendor.unknown)
    assert_equal(desc.simd_bytes, 16)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
