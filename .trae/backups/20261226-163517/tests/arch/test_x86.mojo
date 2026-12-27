"""Pruebas de detección x86_64 (solo se afirma en hosts x86)."""

from std.pathlib import Path
from std.sys.info import CompilationTarget
from std.testing import TestSuite, assert_false, assert_true

from contracts.capabilities import CapabilitySet, empty_device
from contracts.domain import Arch, BackendId, Vendor
from tux_framework.sys.cpuid import probe_x86, probe_x86_text


def test_x86_probe() raises:
    comptime if CompilationTarget.is_x86():
        var desc = empty_device()
        probe_x86(desc)
        assert_true(desc.arch == Arch.x86_64)
        assert_true(desc.simd_bytes == 16 or desc.simd_bytes == 32 or desc.simd_bytes == 64)
        assert_true(desc.vendor == Vendor.intel or desc.vendor == Vendor.amd or desc.vendor == Vendor.hygon or desc.vendor == Vendor.zhaoxin or desc.vendor == Vendor.unknown)
        assert_true(desc.backend == BackendId.cpu_simd or desc.backend == BackendId.software)
    else:
        # En hosts no x86 la sonda no aplica; el contrato de compilación queda verificado.
        assert_true(True)


def test_x86_crc32_detection_from_fixture() raises:
    var cpuinfo = Path("tests/fixtures/cpuinfo_x86_sse42.txt").read_text()
    var desc = empty_device()
    probe_x86_text(desc, cpuinfo)
    assert_true(desc.arch == Arch.x86_64)
    assert_true(desc.vendor == Vendor.amd)
    assert_true(desc.caps.has(CapabilitySet.AVX2))
    assert_true(desc.caps.has(CapabilitySet.CRC32_HW))
    assert_true(desc.caps.has(CapabilitySet.PCLMUL))


def test_x86_without_sse42_has_no_crc_cap() raises:
    var desc = empty_device()
    probe_x86_text(
        desc,
        "processor : 0\nvendor_id : GenuineIntel\nflags : fpu sse sse2 avx avx2\n",
    )
    assert_true(desc.arch == Arch.x86_64)
    assert_false(desc.caps.has(CapabilitySet.CRC32_HW))
    assert_false(desc.caps.has(CapabilitySet.PCLMUL))
    assert_false(desc.caps.has(CapabilitySet.AES_HW))
    assert_false(desc.caps.has(CapabilitySet.VAES))
    assert_false(desc.caps.has(CapabilitySet.SHA_HW))


def test_x86_aes_vaes_sha_detection_from_fixture() raises:
    var cpuinfo = Path("tests/fixtures/cpuinfo_x86_aes.txt").read_text()
    var desc = empty_device()
    probe_x86_text(desc, cpuinfo)
    assert_true(desc.arch == Arch.x86_64)
    assert_true(desc.caps.has(CapabilitySet.AES_HW))
    assert_true(desc.caps.has(CapabilitySet.VAES))
    assert_true(desc.caps.has(CapabilitySet.SHA_HW))
    assert_true(desc.caps.has(CapabilitySet.PCLMUL))
    assert_true(desc.caps.has(CapabilitySet.CRC32_HW))


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
