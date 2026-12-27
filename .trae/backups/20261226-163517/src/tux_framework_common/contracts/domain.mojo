"""Tipos de dominio de tux-framework: arquitectura, dispositivo, backend y memoria."""


enum Arch(Equatable, ImplicitlyCopyable, Writable):
    case x86_64
    case arm64
    case riscv64
    case loongarch64
    case unknown


enum OS(Equatable, ImplicitlyCopyable, Writable):
    case linux
    case macos
    case other


enum DeviceKind(Equatable, ImplicitlyCopyable, Writable):
    case cpu
    case gpu
    case fpga
    case dsp
    case accelerator


enum Vendor(Equatable, ImplicitlyCopyable, Writable):
    case intel
    case amd
    case hygon
    case zhaoxin
    case apple
    case hisilicon
    case phytium
    case rockchip
    case allwinner
    case broadcom
    case nvidia
    case qualcomm
    case mediatek
    case samsung
    case ampere
    case nxp
    case ti
    case loongson
    case spacemit
    case sophgo
    case starfive
    case thead
    case unknown


enum MicroArch(Equatable, ImplicitlyCopyable, Writable):
    case generic
    case intel_haswell_broadwell
    case intel_skylake_comet
    case intel_alder_raptor
    case intel_meteor_arrow_lunar
    case amd_zen3
    case amd_zen4
    case amd_zen5
    case apple_m_series
    case rockchip_rk3588
    case rockchip_rk3576
    case arm_cortex_a76
    case riscv_x100
    case unknown


enum BackendId(Equatable, ImplicitlyCopyable, Writable):
    case software
    case cpu_simd
    case cuda
    case rocm
    case level_zero
    case metal
    case vaapi
    case video_toolbox
    case rkmpp
    case v4l2_stateless
    case cedrus
    case nvdec
    case cann
    case sophon
    case opencl
    case xrt
    case unknown


enum MemorySpace(Equatable, ImplicitlyCopyable, Writable):
    case host
    case device
    case managed
    case pinned
    case dmabuf
    case shared_virtual


@fieldwise_init
struct MemorySpaceMask(Copyable, Movable, ImplicitlyCopyable):
    """Máscara de espacios de memoria soportados por un dispositivo."""

    var bits: UInt32

    comptime HOST: UInt32 = 1 << 0
    comptime DEVICE: UInt32 = 1 << 1
    comptime MANAGED: UInt32 = 1 << 2
    comptime PINNED: UInt32 = 1 << 3
    comptime DMABUF: UInt32 = 1 << 4
    comptime SHARED_VIRTUAL: UInt32 = 1 << 5

    @inline(.always)
    def has(self, mask: UInt32) -> Bool:
        return (self.bits & mask) != 0

    @inline(.always)
    def join(self, other: UInt32) -> MemorySpaceMask:
        return MemorySpaceMask(self.bits | other)

    @inline(.always)
    def without(self, mask: UInt32) -> MemorySpaceMask:
        return MemorySpaceMask(self.bits & ~mask)
