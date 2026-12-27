"""Modelo de capacidades y grafo de dispositivos (compartido Mojo/MAX)."""

from std.collections import Array
from std.math import max
from std.sys.info import size_of

from contracts.domain import Arch, BackendId, DeviceKind, MemorySpaceMask, MicroArch, Vendor

comptime MAX_DEVICES = 8


@fieldwise_init
struct CapabilitySet(Copyable, Movable, ImplicitlyCopyable):
    """Conjunto de capacidades tipado como bits de 64 bits."""

    var bits: UInt64

    # ISA vectorial y matricial
    comptime AVX: UInt64 = 1 << 0
    comptime AVX2: UInt64 = 1 << 1
    comptime AVX512: UInt64 = 1 << 2
    comptime AVX10: UInt64 = 1 << 3
    comptime AMX: UInt64 = 1 << 4
    comptime NEON: UInt64 = 1 << 5
    comptime SVE: UInt64 = 1 << 6
    comptime SVE2: UInt64 = 1 << 7
    comptime SME: UInt64 = 1 << 8
    comptime RVV: UInt64 = 1 << 9
    comptime LSX: UInt64 = 1 << 10
    comptime LASX: UInt64 = 1 << 11
    comptime FP64: UInt64 = 1 << 12

    # Aceleración CRC-32C por instrucción dedicada (SSE4.2 / ARM CRC32)
    comptime CRC32_HW: UInt64 = 1 << 13
    # Multiplicación carry-less SIMD: PCLMULQDQ (x86) / PMULL (ARM)
    comptime PCLMUL: UInt64 = 1 << 14
    comptime PMULL: UInt64 = 1 << 15

    # Aceleradores
    comptime GPU_COMPUTE: UInt64 = 1 << 16
    comptime NPU: UInt64 = 1 << 17
    comptime FPGA: UInt64 = 1 << 18
    comptime DSP: UInt64 = 1 << 19

    # Aceleración criptográfica nativa (AES-NI x86, ARMv8 Crypto, RISC-V Zkne/Zknd)
    comptime AES_HW: UInt64 = 1 << 20
    # AES vectorial de 256/512 bits (VAES en x86)
    comptime VAES: UInt64 = 1 << 21
    # Extensiones SHA (SHA-NI x86, ARMv8 SHA2, RISC-V Zknh)
    comptime SHA_HW: UInt64 = 1 << 22
    # CLMUL vectorial 256/512 bits (VPCLMULQDQ, x86)
    comptime VPCLMUL: UInt64 = 1 << 23
    # Extensiones SHA-512 hardware (x86 sha512, ARM FEAT_SHA512)
    comptime SHA512_HW: UInt64 = 1 << 28

    # Memoria y sistema
    comptime DMA_BUF: UInt64 = 1 << 24
    comptime UNIFIED_MEM: UInt64 = 1 << 25
    comptime IO_URING: UInt64 = 1 << 26
    comptime HYBRID_CORES: UInt64 = 1 << 27
    # Extensiones detectadas por sondas nativas (Fase V)
    comptime DOTPROD: UInt64 = 1 << 29
    comptime SHA3: UInt64 = 1 << 30
    comptime ZBC: UInt64 = 1 << 31
    comptime ZVBC: UInt64 = 1 << 32

    @inline(.always)
    def has(self, cap: UInt64) -> Bool:
        return (self.bits & cap) != 0

    @inline(.always)
    def add(self, cap: UInt64) -> CapabilitySet:
        return CapabilitySet(self.bits | cap)

    @inline(.always)
    def join(self, other: CapabilitySet) -> CapabilitySet:
        return CapabilitySet(self.bits | other.bits)

    @inline(.always)
    def without(self, cap: UInt64) -> CapabilitySet:
        return CapabilitySet(self.bits & ~cap)


@fieldwise_init
@align(64)
struct DeviceDescriptor(Copyable, Movable, ImplicitlyCopyable):
    """Descripción inmutable de un dispositivo tras el descubrimiento."""

    var id: UInt32
    var kind: DeviceKind
    var arch: Arch
    var vendor: Vendor
    var uarch: MicroArch
    var backend: BackendId
    var caps: CapabilitySet
    var simd_bytes: Int
    var cache_line: Int
    var mem_spaces: UInt32
    var memory_bytes: UInt64
    var mem_bandwidth_gbps: UInt16
    var compute_gflops: UInt16
    var numa_node: Int16
    var l1_cache_bytes: Int
    var l2_cache_bytes: Int
    var l3_cache_bytes: Int
    var numa_nodes: Int
    var healthy: Bool

    @inline(.always)
    def optimal_width[dtype: DType](self) -> Int:
        return max(self.simd_bytes // size_of[dtype](), 1)


def empty_device() -> DeviceDescriptor:
    """Descriptor neutro usado como valor de relleno en tablas fijas."""
    return DeviceDescriptor(
        id=0,
        kind=DeviceKind.cpu,
        arch=Arch.unknown,
        vendor=Vendor.unknown,
        uarch=MicroArch.generic,
        backend=BackendId.software,
        caps=CapabilitySet(0),
        simd_bytes=16,
        cache_line=64,
        mem_spaces=MemorySpaceMask.HOST,
        memory_bytes=0,
        mem_bandwidth_gbps=0,
        compute_gflops=0,
        numa_node=0,
        l1_cache_bytes=0,
        l2_cache_bytes=0,
        l3_cache_bytes=0,
        numa_nodes=1,
        healthy=False,
    )


struct DeviceGraph(Copyable, Movable):
    """Colección fija y determinista de dispositivos descubiertos."""

    var _devices: Array[DeviceDescriptor, MAX_DEVICES]
    var _count: Int

    def __init__(out self):
        self._devices = Array[DeviceDescriptor, MAX_DEVICES](
            fill=empty_device()
        )
        self._count = 0

    def add(mut self, dev: DeviceDescriptor):
        guard self._count < MAX_DEVICES else:
            return
        self._devices[self._count] = dev
        self._count += 1

    def len(self) -> Int:
        return self._count

    def get(self, i: Int) -> DeviceDescriptor:
        guard i >= 0 and i < self._count else:
            return empty_device()
        return self._devices[i]

    def has_kind(self, kind: DeviceKind) -> Bool:
        for i in range(self._count):
            var dev = self._devices[i]
            if dev.kind == kind and dev.healthy:
                return True
        return False

    def preferred(self, kind: DeviceKind) -> DeviceDescriptor:
        for i in range(self._count):
            var dev = self._devices[i]
            if dev.kind == kind and dev.healthy:
                return dev
        for i in range(self._count):
            var dev = self._devices[i]
            if dev.kind == DeviceKind.cpu:
                return dev
        return empty_device()

    def first_cpu(self) -> DeviceDescriptor:
        return self.preferred(DeviceKind.cpu)

    def first_accelerator(self) -> DeviceDescriptor:
        for i in range(self._count):
            var dev = self._devices[i]
            if dev.kind != DeviceKind.cpu and dev.healthy:
                return dev
        return empty_device()

    def quarantine(mut self, dev_id: UInt32) -> Bool:
        """Marca `healthy = False` en el dispositivo indicado sin abortar.

        Devuelve True si el dispositivo existía; False si el id es desconocido.
        """
        for i in range(self._count):
            if self._devices[i].id == dev_id:
                self._devices[i].healthy = False
                return True
        return False

    def backend_of(self, dev_id: UInt32) -> BackendId:
        """Backend del dispositivo `dev_id`, o `unknown` si no existe."""
        for i in range(self._count):
            if self._devices[i].id == dev_id:
                return self._devices[i].backend
        return BackendId.unknown
