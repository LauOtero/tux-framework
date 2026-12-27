"""Sondas de ARM64, RISC-V y LoongArch basadas en Device Tree y cpuinfo."""

from contracts.capabilities import CapabilitySet, DeviceDescriptor
from contracts.domain import Arch, BackendId, MicroArch, Vendor
from tux_framework.sys.hwcaps import parse_arm_features_text, parse_riscv_isa_text


@fieldwise_init
struct DtRule(Copyable, Movable, ImplicitlyCopyable):
    var pat: StaticString
    var arch: Arch
    var vendor: Vendor
    var uarch: MicroArch
    var backend: BackendId
    var caps: UInt64


comptime DT_RULES = [
    DtRule(
        "apple,",
        Arch.arm64,
        Vendor.apple,
        MicroArch.apple_m_series,
        BackendId.metal,
        CapabilitySet.NEON
        | CapabilitySet.UNIFIED_MEM
        | CapabilitySet.GPU_COMPUTE
        | CapabilitySet.NPU
        | CapabilitySet.HYBRID_CORES
        | CapabilitySet.CRC32_HW
        | CapabilitySet.PMULL
        | CapabilitySet.AES_HW
        | CapabilitySet.SHA_HW,
    ),
    DtRule(
        "hisilicon,",
        Arch.arm64,
        Vendor.hisilicon,
        MicroArch.generic,
        BackendId.cann,
        CapabilitySet.NEON
        | CapabilitySet.NPU
        | CapabilitySet.GPU_COMPUTE
        | CapabilitySet.HYBRID_CORES,
    ),
    DtRule(
        "rockchip,rk3588",
        Arch.arm64,
        Vendor.rockchip,
        MicroArch.rockchip_rk3588,
        BackendId.rkmpp,
        CapabilitySet.NEON
        | CapabilitySet.NPU
        | CapabilitySet.GPU_COMPUTE
        | CapabilitySet.DMA_BUF
        | CapabilitySet.HYBRID_CORES,
    ),
    DtRule(
        "rockchip,rk3576",
        Arch.arm64,
        Vendor.rockchip,
        MicroArch.rockchip_rk3576,
        BackendId.v4l2_stateless,
        CapabilitySet.NEON
        | CapabilitySet.NPU
        | CapabilitySet.GPU_COMPUTE
        | CapabilitySet.DMA_BUF
        | CapabilitySet.HYBRID_CORES,
    ),
    DtRule(
        "rockchip,rk356",
        Arch.arm64,
        Vendor.rockchip,
        MicroArch.rockchip_rk3588,
        BackendId.rkmpp,
        CapabilitySet.NEON
        | CapabilitySet.NPU
        | CapabilitySet.GPU_COMPUTE
        | CapabilitySet.DMA_BUF,
    ),
    DtRule(
        "sun55i",
        Arch.arm64,
        Vendor.allwinner,
        MicroArch.generic,
        BackendId.cedrus,
        CapabilitySet.NEON | CapabilitySet.NPU | CapabilitySet.DMA_BUF,
    ),
    DtRule(
        "sun50i",
        Arch.arm64,
        Vendor.allwinner,
        MicroArch.generic,
        BackendId.cedrus,
        CapabilitySet.NEON | CapabilitySet.DMA_BUF,
    ),
    DtRule(
        "bcm2712",
        Arch.arm64,
        Vendor.broadcom,
        MicroArch.arm_cortex_a76,
        BackendId.v4l2_stateless,
        CapabilitySet.NEON | CapabilitySet.GPU_COMPUTE,
    ),
    DtRule(
        "bcm2711",
        Arch.arm64,
        Vendor.broadcom,
        MicroArch.generic,
        BackendId.software,
        CapabilitySet.NEON | CapabilitySet.GPU_COMPUTE,
    ),
    DtRule(
        "tegra",
        Arch.arm64,
        Vendor.nvidia,
        MicroArch.generic,
        BackendId.nvdec,
        CapabilitySet.NEON
        | CapabilitySet.NPU
        | CapabilitySet.GPU_COMPUTE
        | CapabilitySet.UNIFIED_MEM,
    ),
    DtRule(
        "qcom,",
        Arch.arm64,
        Vendor.qualcomm,
        MicroArch.generic,
        BackendId.v4l2_stateless,
        CapabilitySet.NEON
        | CapabilitySet.NPU
        | CapabilitySet.GPU_COMPUTE
        | CapabilitySet.UNIFIED_MEM
        | CapabilitySet.HYBRID_CORES,
    ),
    DtRule(
        "mediatek,",
        Arch.arm64,
        Vendor.mediatek,
        MicroArch.generic,
        BackendId.v4l2_stateless,
        CapabilitySet.NEON
        | CapabilitySet.NPU
        | CapabilitySet.GPU_COMPUTE
        | CapabilitySet.DMA_BUF
        | CapabilitySet.HYBRID_CORES,
    ),
    DtRule(
        "samsung,exynos",
        Arch.arm64,
        Vendor.samsung,
        MicroArch.generic,
        BackendId.v4l2_stateless,
        CapabilitySet.NEON
        | CapabilitySet.NPU
        | CapabilitySet.GPU_COMPUTE
        | CapabilitySet.DMA_BUF,
    ),
    DtRule(
        "ampere,",
        Arch.arm64,
        Vendor.ampere,
        MicroArch.generic,
        BackendId.software,
        CapabilitySet.NEON | CapabilitySet.DMA_BUF,
    ),
    DtRule(
        "fsl,imx",
        Arch.arm64,
        Vendor.nxp,
        MicroArch.generic,
        BackendId.v4l2_stateless,
        CapabilitySet.NEON | CapabilitySet.NPU | CapabilitySet.DMA_BUF,
    ),
    DtRule(
        "ti,k3",
        Arch.arm64,
        Vendor.ti,
        MicroArch.generic,
        BackendId.v4l2_stateless,
        CapabilitySet.NEON | CapabilitySet.NPU | CapabilitySet.DMA_BUF,
    ),
    DtRule(
        "loongson,",
        Arch.loongarch64,
        Vendor.loongson,
        MicroArch.generic,
        BackendId.cpu_simd,
        CapabilitySet.LSX | CapabilitySet.LASX,
    ),
    DtRule(
        "spacemit,",
        Arch.riscv64,
        Vendor.spacemit,
        MicroArch.riscv_x100,
        BackendId.cpu_simd,
        CapabilitySet.RVV | CapabilitySet.NPU | CapabilitySet.DMA_BUF,
    ),
    DtRule(
        "sophgo,",
        Arch.riscv64,
        Vendor.sophgo,
        MicroArch.generic,
        BackendId.sophon,
        CapabilitySet.RVV | CapabilitySet.NPU | CapabilitySet.DMA_BUF,
    ),
    DtRule(
        "starfive,",
        Arch.riscv64,
        Vendor.starfive,
        MicroArch.generic,
        BackendId.cpu_simd,
        CapabilitySet.RVV | CapabilitySet.GPU_COMPUTE | CapabilitySet.DMA_BUF,
    ),
    DtRule(
        "thead,",
        Arch.riscv64,
        Vendor.thead,
        MicroArch.generic,
        BackendId.cpu_simd,
        CapabilitySet.RVV | CapabilitySet.NPU | CapabilitySet.DMA_BUF,
    ),
]


def probe_arm(mut desc: DeviceDescriptor, compat: String, cpuinfo: String):
    """Sonda ARM64: HWCAP textual en cpuinfo + reglas de Device Tree."""
    desc.arch = Arch.arm64
    desc.simd_bytes = 16
    desc.cache_line = 64
    desc.backend = BackendId.cpu_simd
    desc.caps = desc.caps.add(CapabilitySet.NEON)

    desc.caps = desc.caps.join(parse_arm_features_text(cpuinfo))
    if "sve2" in cpuinfo or "sve" in cpuinfo:
        desc.simd_bytes = 32

    comptime for rule in DT_RULES:
        comptime if rule.arch == Arch.arm64:
            if (String(rule.pat) in compat) or (String(rule.pat) in cpuinfo):
                desc.vendor = rule.vendor
                desc.uarch = rule.uarch
                desc.backend = rule.backend
                desc.caps = desc.caps.join(CapabilitySet(rule.caps))
                return


def probe_riscv(mut desc: DeviceDescriptor, cpuinfo: String):
    """Sonda RISC-V 64 a partir de isa y capacidades expuestas en cpuinfo."""
    desc.arch = Arch.riscv64
    desc.simd_bytes = 16
    desc.cache_line = 64
    desc.backend = BackendId.cpu_simd

    if "spacemit" in cpuinfo or "x100" in cpuinfo:
        desc.vendor = Vendor.spacemit
        desc.uarch = MicroArch.riscv_x100
    elif "sophgo" in cpuinfo or "sg2042" in cpuinfo:
        desc.vendor = Vendor.sophgo
    elif "starfive" in cpuinfo:
        desc.vendor = Vendor.starfive
    elif "thead" in cpuinfo:
        desc.vendor = Vendor.thead

    desc.caps = desc.caps.join(parse_riscv_isa_text(cpuinfo))

    comptime for rule in DT_RULES:
        comptime if rule.arch == Arch.riscv64:
            if String(rule.pat) in cpuinfo:
                desc.vendor = rule.vendor
                desc.uarch = rule.uarch
                desc.backend = rule.backend
                desc.caps = desc.caps.join(CapabilitySet(rule.caps))
                return


def probe_loongarch(mut desc: DeviceDescriptor, cpuinfo: String):
    """Sonda LoongArch64 basada en las extensiones LSX/LASX."""
    desc.arch = Arch.loongarch64
    desc.vendor = Vendor.loongson
    desc.simd_bytes = 16
    desc.cache_line = 64
    desc.backend = BackendId.cpu_simd
    if "lasx" in cpuinfo:
        desc.caps = desc.caps.add(CapabilitySet.LSX).add(CapabilitySet.LASX)
        desc.simd_bytes = 32
    elif "lsx" in cpuinfo:
        desc.caps = desc.caps.add(CapabilitySet.LSX)
