"""Pruebas de sondas nativas FFI y topología real (Fase V)."""

from std.pathlib import Path
from std.sys.info import CompilationTarget
from std.testing import TestSuite, assert_equal, assert_true

from contracts.capabilities import CapabilitySet, empty_device
from tux_framework.core.runtime import Runtime
from tux_framework.sys.cpuid import probe_x86_native, probe_x86_text
from tux_framework.sys.hwcaps import (
    parse_arm_hwcaps,
    parse_loongarch_hwcaps,
    parse_riscv_hwprobe_ima_ext_0,
    parse_x86_features_text,
)
from tux_framework.sys.topology import (
    Topology,
    parse_cache_size,
    parse_meminfo_total_bytes,
    parse_numa_count,
)


def test_x86_native_cpuid_consistency() raises:
    comptime if CompilationTarget.is_x86():
        var native = empty_device()
        assert_true(probe_x86_native(native))
        assert_true(native.caps.bits != 0)
        var text_desc = empty_device()
        probe_x86_text(
            text_desc, Path("/proc/cpuinfo").read_text()
        )
        assert_equal(native.vendor, text_desc.vendor)
        if text_desc.caps.has(CapabilitySet.AVX):
            assert_true(native.caps.has(CapabilitySet.AVX))
        if text_desc.caps.has(CapabilitySet.AVX2):
            assert_true(native.caps.has(CapabilitySet.AVX2))
        if text_desc.caps.has(CapabilitySet.CRC32_HW):
            assert_true(native.caps.has(CapabilitySet.CRC32_HW))
        if text_desc.caps.has(CapabilitySet.AES_HW):
            assert_true(native.caps.has(CapabilitySet.AES_HW))
    else:
        assert_true(True)


def test_hwcaps_arm_decoding() raises:
    var hw = UInt64(
        (1 << 1)
        | (1 << 3)
        | (1 << 4)
        | (1 << 6)
        | (1 << 7)
        | (1 << 17)
        | (1 << 20)
        | (1 << 21)
        | (1 << 22)
    )
    var hw2 = UInt64((1 << 1) | (1 << 23))
    var caps = parse_arm_hwcaps(hw, hw2)
    assert_true(caps.has(CapabilitySet.NEON))
    assert_true(caps.has(CapabilitySet.AES_HW))
    assert_true(caps.has(CapabilitySet.PMULL))
    assert_true(caps.has(CapabilitySet.SHA_HW))
    assert_true(caps.has(CapabilitySet.CRC32_HW))
    assert_true(caps.has(CapabilitySet.SHA3))
    assert_true(caps.has(CapabilitySet.DOTPROD))
    assert_true(caps.has(CapabilitySet.SHA512_HW))
    assert_true(caps.has(CapabilitySet.SVE))
    assert_true(caps.has(CapabilitySet.SVE2))
    assert_true(caps.has(CapabilitySet.SME))

    var empty = parse_arm_hwcaps(UInt64(0), UInt64(0))
    assert_true(empty.bits == 0)


def test_hwcaps_riscv_loongarch_decoding() raises:
    var rv = UInt64(
        (1 << 2) | (1 << 7) | (1 << 11) | (1 << 12) | (1 << 13) | (1 << 18)
    )
    var rcaps = parse_riscv_hwprobe_ima_ext_0(rv)
    assert_true(rcaps.has(CapabilitySet.RVV))
    assert_true(rcaps.has(CapabilitySet.ZBC))
    assert_true(rcaps.has(CapabilitySet.AES_HW))
    assert_true(rcaps.has(CapabilitySet.SHA_HW))
    assert_true(rcaps.has(CapabilitySet.ZVBC))

    var lcaps = parse_loongarch_hwcaps(UInt64((1 << 4) | (1 << 5) | (1 << 6)))
    assert_true(lcaps.has(CapabilitySet.LSX))
    assert_true(lcaps.has(CapabilitySet.LASX))
    assert_true(lcaps.has(CapabilitySet.CRC32_HW))


def test_x86_text_new_tokens() raises:
    var caps = parse_x86_features_text(
        "flags : sse4_2 pclmulqdq aes vaes vpclmulqdq sha_ni sha512 "
        "avx avx2 avx512f avx10 amx_tile vnni sha3"
    )
    assert_true(caps.has(CapabilitySet.AVX10))
    assert_true(caps.has(CapabilitySet.AMX))
    assert_true(caps.has(CapabilitySet.VAES))
    assert_true(caps.has(CapabilitySet.VPCLMUL))
    assert_true(caps.has(CapabilitySet.SHA512_HW))
    assert_true(caps.has(CapabilitySet.SHA3))
    assert_true(caps.has(CapabilitySet.DOTPROD))


def test_topology_text_parsers() raises:
    assert_equal(parse_cache_size("32K"), 32768)
    assert_equal(parse_cache_size("512K"), 524288)
    assert_equal(parse_cache_size("64M"), 64 * 1024 * 1024)
    assert_equal(parse_cache_size("1G"), 1024 * 1024 * 1024)
    assert_equal(parse_cache_size(""), 0)
    assert_equal(parse_cache_size("basura"), 0)

    assert_equal(parse_numa_count("0"), 1)
    assert_equal(parse_numa_count("0-1"), 2)
    assert_equal(parse_numa_count("0,2-3"), 3)
    assert_equal(parse_numa_count(""), 0)

    var mem = parse_meminfo_total_bytes(
        "MemTotal:       16384 kB\nMemFree: 100 kB\n"
    )
    assert_equal(mem, UInt64(16384 * 1024))


def test_topology_probe_and_runtime_fields() raises:
    var topo = Topology.probe()
    assert_true(topo.memory_bytes > 0)
    assert_true(topo.numa_nodes >= 1)
    assert_true(topo.l1d_bytes > 0)
    assert_true(topo.l2_bytes > 0)
    if topo.vram_bytes > 0:
        assert_true(topo.vram_bytes <= UInt64(Int64.max))

    var rt = Runtime.discover()
    var cpu = rt.graph.first_cpu()
    assert_equal(cpu.l1_cache_bytes, topo.l1d_bytes)
    assert_equal(cpu.l2_cache_bytes, topo.l2_bytes)
    assert_equal(cpu.l3_cache_bytes, topo.l3_bytes)
    assert_equal(cpu.numa_nodes, topo.numa_nodes)
    assert_true(cpu.memory_bytes > 0)
    comptime if CompilationTarget.is_x86():
        if topo.hybrid:
            assert_true(cpu.caps.has(CapabilitySet.HYBRID_CORES))


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
