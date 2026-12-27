"""Pruebas de detección RISC-V y LoongArch con cpuinfo sintético."""

from std.pathlib import Path
from std.testing import TestSuite, assert_equal, assert_true

from contracts.capabilities import CapabilitySet, empty_device
from contracts.domain import Arch, BackendId, MicroArch, Vendor
from tux_framework.sys.devicetree import probe_loongarch, probe_riscv


def test_riscv_spacemit_from_fixture() raises:
    var cpuinfo = Path("tests/fixtures/cpuinfo_riscv_spacemit.txt").read_text()
    var desc = empty_device()
    probe_riscv(desc, cpuinfo)
    assert_true(desc.arch == Arch.riscv64)
    assert_equal(desc.vendor, Vendor.spacemit)
    assert_equal(desc.uarch, MicroArch.riscv_x100)
    assert_equal(desc.backend, BackendId.cpu_simd)
    assert_true(desc.caps.has(CapabilitySet.RVV))
    assert_true(desc.caps.has(CapabilitySet.NPU))
    assert_true(desc.caps.has(CapabilitySet.DMA_BUF))


def test_riscv_without_vector() raises:
    var desc = empty_device()
    probe_riscv(desc, "processor : 0\nisa : rv64imafdc")
    assert_true(desc.arch == Arch.riscv64)
    assert_true(not desc.caps.has(CapabilitySet.RVV))
    assert_true(not desc.caps.has(CapabilitySet.AES_HW))
    assert_equal(desc.simd_bytes, 16)


def test_riscv_zkne_zknd_zknh_from_fixture() raises:
    var cpuinfo = Path("tests/fixtures/cpuinfo_riscv_zkne.txt").read_text()
    var desc = empty_device()
    probe_riscv(desc, cpuinfo)
    assert_true(desc.arch == Arch.riscv64)
    assert_true(desc.caps.has(CapabilitySet.AES_HW))
    assert_true(desc.caps.has(CapabilitySet.SHA_HW))


def test_loongarch_from_fixture() raises:
    var cpuinfo = Path("tests/fixtures/cpuinfo_loongarch.txt").read_text()
    var desc = empty_device()
    probe_loongarch(desc, cpuinfo)
    assert_true(desc.arch == Arch.loongarch64)
    assert_equal(desc.vendor, Vendor.loongson)
    assert_true(desc.caps.has(CapabilitySet.LSX))
    assert_true(desc.caps.has(CapabilitySet.LASX))
    assert_equal(desc.simd_bytes, 32)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
