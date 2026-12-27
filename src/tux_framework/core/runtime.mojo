"""Descubrimiento de plataforma, congelación del plan y diagnóstico."""

from std.memory import ImmPointer
from std.origin import MutUntrackedOrigin
from std.sys.info import CompilationTarget, has_accelerator, simd_width_of

from contracts.gpu_iface import GpuCalibrator, GpuMeasure
from contracts.capabilities import CapabilitySet, DeviceDescriptor, DeviceGraph, empty_device
from tux_framework.core.telemetry import Telemetry
from contracts.domain import Arch, BackendId, DeviceKind, MemorySpaceMask, MicroArch, OS, Vendor
from tux_framework.crypto.engine import CryptoPlan
from tux_framework.crypto.sha import ShaPlan
from tux_framework.dispatch.cost import CostModel
from tux_framework.dispatch.registry import KernelRegistry, KernelSpec
from tux_framework.dispatch.table import DispatchSlot, DispatchTable, OpId, Tier
from tux_framework.memory.zerocopy import ZeroCopyInfo
from tux_framework.sys.cpuid import probe_x86
from tux_framework.sys.devicetree import probe_arm, probe_loongarch, probe_riscv
from tux_framework.sys.fs import path_exists, read_text_or_empty
from tux_framework.sys.hwcaps import detect_cpu_caps
from tux_framework.sys.topology import Topology


def _make_accel(
    id: UInt32,
    kind: DeviceKind,
    arch: Arch,
    vendor: Vendor,
    backend: BackendId,
    caps: CapabilitySet,
    spaces: UInt32,
    memory_bytes: UInt64 = 0,
    numa_nodes: Int = 1,
) -> DeviceDescriptor:
    return DeviceDescriptor(
        id=id,
        kind=kind,
        arch=arch,
        vendor=vendor,
        uarch=MicroArch.generic,
        backend=backend,
        caps=caps,
        simd_bytes=16,
        cache_line=64,
        mem_spaces=spaces,
        memory_bytes=memory_bytes,
        mem_bandwidth_gbps=0,
        compute_gflops=0,
        numa_node=0,
        l1_cache_bytes=0,
        l2_cache_bytes=0,
        l3_cache_bytes=0,
        numa_nodes=numa_nodes,
        healthy=True,
    )


def _discover_cpu() -> DeviceDescriptor:
    var desc = empty_device()
    desc.id = 0
    desc.kind = DeviceKind.cpu
    desc.healthy = True
    desc.simd_bytes = simd_width_of[DType.uint8]()

    comptime if CompilationTarget.is_macos() and CompilationTarget.is_x86():
        # macOS Intel: sysctl (machdep.cpu.*) vía hwcaps, con respaldo por
        # características del objetivo de compilación.
        desc.arch = Arch.x86_64
        desc.cache_line = 64
        var mac_caps = detect_cpu_caps()
        desc.caps = desc.caps.join(mac_caps)
        if mac_caps.has(CapabilitySet.AVX):
            desc.simd_bytes = 32
            desc.backend = BackendId.cpu_simd
        if mac_caps.has(CapabilitySet.AVX512):
            desc.simd_bytes = 64
    elif CompilationTarget.is_x86():
        probe_x86(desc)
    elif CompilationTarget.is_macos():
        desc.arch = Arch.arm64
        desc.vendor = Vendor.apple
        desc.uarch = MicroArch.apple_m_series
        desc.backend = BackendId.cpu_simd
        desc.simd_bytes = 16
        desc.cache_line = 128
        desc.caps = desc.caps.join(detect_cpu_caps()).add(
            CapabilitySet.UNIFIED_MEM
        )
    elif CompilationTarget.is_arm():
        var compat = read_text_or_empty("/proc/device-tree/compatible")
        if compat.byte_length() == 0:
            compat = read_text_or_empty(
                "/sys/firmware/devicetree/base/compatible"
            )
        var cpuinfo = read_text_or_empty("/proc/cpuinfo")
        probe_arm(desc, compat, cpuinfo)
        desc.caps = desc.caps.join(detect_cpu_caps())
    elif CompilationTarget.is_riscv():
        probe_riscv(desc, read_text_or_empty("/proc/cpuinfo"))
        desc.caps = desc.caps.join(detect_cpu_caps())
    else:
        var cpuinfo = read_text_or_empty("/proc/cpuinfo")
        if "loongarch" in cpuinfo:
            probe_loongarch(desc, cpuinfo)
            desc.caps = desc.caps.join(detect_cpu_caps())
        else:
            desc.arch = Arch.unknown
            desc.backend = BackendId.software
            desc.healthy = True
    return desc


def _probe_accelerators(
    mut graph: DeviceGraph, cpu: DeviceDescriptor, topo: Topology
):
    var spaces = MemorySpaceMask.DEVICE | MemorySpaceMask.MANAGED
    var cpu_has_dma = cpu.caps.has(CapabilitySet.DMA_BUF)
    if cpu_has_dma:
        spaces = spaces | MemorySpaceMask.DMABUF

    comptime if CompilationTarget.is_macos():
        if has_accelerator():
            graph.add(
                _make_accel(
                    UInt32(graph.len()),
                    DeviceKind.gpu,
                    cpu.arch,
                    Vendor.apple,
                    BackendId.metal,
                    cpu.caps.add(CapabilitySet.GPU_COMPUTE),
                    spaces,
                    memory_bytes=topo.vram_bytes,
                    numa_nodes=topo.numa_nodes,
                )
            )
    else:
        var has_nvidia = path_exists("/dev/nvidia0") or path_exists(
            "/proc/driver/nvidia/version"
        )
        var has_amd = path_exists("/dev/kfd")
        var has_dri = path_exists("/dev/dri/renderD128")
        if has_nvidia or has_amd or has_dri or has_accelerator():
            var vendor = Vendor.unknown
            var backend = BackendId.unknown
            if has_nvidia:
                vendor = Vendor.nvidia
                backend = BackendId.cuda
            elif has_amd:
                vendor = Vendor.amd
                backend = BackendId.rocm
            elif has_dri:
                backend = BackendId.level_zero
            graph.add(
                _make_accel(
                    UInt32(graph.len()),
                    DeviceKind.gpu,
                    cpu.arch,
                    vendor,
                    backend,
                    cpu.caps.add(CapabilitySet.GPU_COMPUTE),
                    spaces,
                    memory_bytes=topo.vram_bytes,
                    numa_nodes=topo.numa_nodes,
                )
            )

        if path_exists("/dev/davinci0"):
            graph.add(
                _make_accel(
                    UInt32(graph.len()),
                    DeviceKind.accelerator,
                    cpu.arch,
                    Vendor.hisilicon,
                    BackendId.cann,
                    cpu.caps.add(CapabilitySet.NPU),
                    spaces,
                )
            )
        elif path_exists("/dev/bm-tpu0"):
            graph.add(
                _make_accel(
                    UInt32(graph.len()),
                    DeviceKind.accelerator,
                    cpu.arch,
                    Vendor.sophgo,
                    BackendId.sophon,
                    cpu.caps.add(CapabilitySet.NPU),
                    spaces,
                )
            )
        elif path_exists("/dev/accel/accel0"):
            graph.add(
                _make_accel(
                    UInt32(graph.len()),
                    DeviceKind.accelerator,
                    cpu.arch,
                    Vendor.unknown,
                    BackendId.unknown,
                    cpu.caps.add(CapabilitySet.NPU),
                    spaces,
                )
            )

        if path_exists("/sys/class/fpga") or path_exists("/sys/class/fpga0"):
            graph.add(
                _make_accel(
                    UInt32(graph.len()),
                    DeviceKind.fpga,
                    cpu.arch,
                    Vendor.unknown,
                    BackendId.opencl,
                    cpu.caps.add(CapabilitySet.FPGA),
                    spaces,
                )
            )

        if path_exists("/dev/fastrpc-cdsp") or path_exists("/dev/fastrpc-sdsp"):
            graph.add(
                _make_accel(
                    UInt32(graph.len()),
                    DeviceKind.dsp,
                    cpu.arch,
                    Vendor.qualcomm,
                    BackendId.unknown,
                    cpu.caps.add(CapabilitySet.DSP),
                    spaces,
                )
            )


def _is_max_gpu_backend(backend: BackendId) -> Bool:
    return (
        backend == BackendId.cuda
        or backend == BackendId.rocm
        or backend == BackendId.level_zero
        or backend == BackendId.metal
    )


def _build_table(
    graph: DeviceGraph,
    mut registry: KernelRegistry,
    cost: CostModel,
    gpu_backend: Bool,
) -> DispatchTable:
    var table = DispatchTable()
    var cpu = graph.first_cpu()

    # Metadatos CPU registrados en el KernelRegistry; solo se inserta el slot
    # si el dispositivo posee las capacidades requeridas.
    registry.register(
        KernelSpec(
            OpId.map_f32,
            CapabilitySet(0),
            2_000,
            BackendId.cpu_simd,
            Tier.cpu_simd,
        )
    )
    registry.register(
        KernelSpec(
            OpId.reduce_f32,
            CapabilitySet(0),
            4_000,
            BackendId.cpu_simd,
            Tier.cpu_simd,
        )
    )
    registry.register(
        KernelSpec(
            OpId.crc32c,
            CapabilitySet(0),
            1_000,
            BackendId.cpu_simd,
            Tier.cpu_simd,
        )
    )
    registry.register(
        KernelSpec(
            OpId.crc,
            CapabilitySet(0),
            1_000,
            BackendId.cpu_simd,
            Tier.cpu_simd,
        )
    )

    for op in [OpId.map_f32, OpId.reduce_f32, OpId.crc32c, OpId.crc]:
        var spec = registry.find_for(op, BackendId.cpu_simd)
        if registry.supports(spec, cpu.caps):
            table.add(
                DispatchSlot(
                    op, Tier.cpu_simd, BackendId.cpu_simd, 0, spec.wcet_ns, True
                )
            )

    if gpu_backend and graph.has_kind(DeviceKind.gpu):
        var gpu = graph.preferred(DeviceKind.gpu)
        if _is_max_gpu_backend(gpu.backend):
            var gspec = KernelSpec(
                OpId.map_f32,
                CapabilitySet(CapabilitySet.GPU_COMPUTE),
                8_000,
                gpu.backend,
                Tier.accelerator,
            )
            registry.register(gspec)
            if registry.supports(gspec, gpu.caps):
                table.add(
                    DispatchSlot(
                        OpId.map_f32,
                        Tier.accelerator,
                        gpu.backend,
                        cost.break_even_elements(4),
                        gspec.wcet_ns,
                        True,
                    )
                )
            var rspec = KernelSpec(
                OpId.reduce_f32,
                CapabilitySet(CapabilitySet.GPU_COMPUTE),
                12_000,
                gpu.backend,
                Tier.accelerator,
            )
            registry.register(rspec)
            if registry.supports(rspec, gpu.caps):
                table.add(
                    DispatchSlot(
                        OpId.reduce_f32,
                        Tier.accelerator,
                        gpu.backend,
                        cost.break_even_elements(4),
                        rspec.wcet_ns,
                        True,
                    )
                )

    if gpu_backend and graph.has_kind(DeviceKind.accelerator):
        var acc = graph.preferred(DeviceKind.accelerator)
        var ispec = KernelSpec(
            OpId.infer,
            CapabilitySet(0),
            50_000,
            acc.backend,
            Tier.accelerator,
        )
        registry.register(ispec)
        if registry.supports(ispec, acc.caps):
            table.add(
                DispatchSlot(
                    OpId.infer,
                    Tier.accelerator,
                    acc.backend,
                    0,
                    ispec.wcet_ns,
                    True,
                )
            )
    elif gpu_backend and graph.has_kind(DeviceKind.gpu):
        var gpu = graph.preferred(DeviceKind.gpu)
        if _is_max_gpu_backend(gpu.backend):
            var ispec = KernelSpec(
                OpId.infer,
                CapabilitySet(0),
                50_000,
                gpu.backend,
                Tier.accelerator,
            )
            registry.register(ispec)
            if registry.supports(ispec, gpu.caps):
                table.add(
                    DispatchSlot(
                        OpId.infer,
                        Tier.accelerator,
                        gpu.backend,
                        0,
                        ispec.wcet_ns,
                        True,
                    )
                )

    table.freeze()
    return table^


@fieldwise_init
struct Runtime(Copyable, Movable, GpuCalibrator):
    """Runtime inmutable tras `discover()`: grafo, tabla y modelo de coste."""

    var graph: DeviceGraph
    var table: DispatchTable
    var cost: CostModel
    var os: OS
    var crypto: CryptoPlan
    var sha: ShaPlan
    var registry: KernelRegistry
    var telemetry: Telemetry
    var gpu_backend: Bool
    var ready: Bool

    def measure_gpu(
        self, host_src: ImmPointer[Float32, MutUntrackedOrigin]
    ) -> GpuMeasure:
        """El componente Mojo no ejecuta kernels GPU; medición no disponible."""
        _ = host_src
        return GpuMeasure(
            available=False,
            accel_bw=self.cost.accel_bw_mb_s,
            link_bw=self.cost.link_mb_s,
            launch_us=self.cost.launch_us,
            sync_us=self.cost.sync_us,
        )

    @staticmethod
    def _assemble(gpu_backend: Bool) -> Runtime:
        var cpu = _discover_cpu()
        var topo = Topology.probe()
        cpu.l1_cache_bytes = topo.l1d_bytes
        cpu.l2_cache_bytes = topo.l2_bytes
        cpu.l3_cache_bytes = topo.l3_bytes
        cpu.memory_bytes = topo.memory_bytes
        cpu.numa_nodes = topo.numa_nodes
        if topo.hybrid:
            cpu.caps = cpu.caps.add(CapabilitySet.HYBRID_CORES)
        var zc = ZeroCopyInfo.probe()
        if zc.dma_buf_available:
            cpu.caps = cpu.caps.add(CapabilitySet.DMA_BUF)
            cpu.mem_spaces = cpu.mem_spaces | MemorySpaceMask.DMABUF
        if zc.unified_available:
            cpu.caps = cpu.caps.add(CapabilitySet.UNIFIED_MEM)
            cpu.mem_spaces = cpu.mem_spaces | MemorySpaceMask.MANAGED

        var uring = read_text_or_empty("/proc/sys/kernel/io_uring_disabled")
        if uring.byte_length() > 0 and uring.startswith("0"):
            cpu.caps = cpu.caps.add(CapabilitySet.IO_URING)

        var graph = DeviceGraph()
        graph.add(cpu)
        _probe_accelerators(graph, cpu, topo)

        var os = OS.linux
        comptime if CompilationTarget.is_macos():
            os = OS.macos
        var crypto = CryptoPlan.from_caps(cpu.caps)
        var sha = ShaPlan.from_caps(cpu.caps)
        var cost = CostModel.calibrated()
        var registry = KernelRegistry()
        var table = _build_table(graph, registry, cost, gpu_backend)
        return Runtime(
            graph=graph^,
            table=table^,
            cost=cost,
            os=os,
            crypto=crypto,
            sha=sha,
            registry=registry^,
            telemetry=Telemetry(),
            gpu_backend=gpu_backend,
            ready=True,
        )

    def _apply_cost(mut self, empirical: CostModel, gpu_backend: Bool):
        var new_registry = KernelRegistry()
        var new_table = _build_table(
            self.graph, new_registry, empirical, gpu_backend
        )
        self.cost = empirical
        self.table = new_table^
        self.registry = new_registry^

    @staticmethod
    def discover(calibrate: Bool = False, gpu_backend: Bool = False) -> Runtime:
        """Descubre hardware y congela el plan (sin backend GPU por defecto)."""
        var rt = Runtime._assemble(gpu_backend)
        if calibrate:
            var empirical = CostModel.measure_empirical(rt)
            rt._apply_cost(empirical, gpu_backend)
        return rt^

    @staticmethod
    def discover_with_gpu[P: GpuCalibrator](
        mut provider: P, gpu_backend: Bool, calibrate: Bool = False
    ) -> Runtime:
        """Variante de modo conjunto: calibra con el proveedor GPU dado."""
        var rt = Runtime._assemble(gpu_backend)
        if calibrate:
            var empirical = CostModel.measure_empirical(provider)
            rt._apply_cost(empirical, gpu_backend)
        return rt^

    def refresh(mut self):
        var fresh = Runtime.discover(False, self.gpu_backend)
        self.graph = fresh.graph.copy()
        self.table = fresh.table.copy()
        self.cost = fresh.cost
        self.os = fresh.os
        self.crypto = fresh.crypto
        self.sha = fresh.sha
        self.registry = fresh.registry.copy()
        self.gpu_backend = fresh.gpu_backend
        self.ready = fresh.ready

    def quarantine_device(mut self, dev_id: UInt32) -> Bool:
        """Aísla un dispositivo tras un fallo: `healthy=False` y slots apagados.

        No aborta la aplicación; devuelve True si el dispositivo existía.
        """
        var backend = self.graph.backend_of(dev_id)
        var found = self.graph.quarantine(dev_id)
        if found:
            if backend == BackendId.unknown:
                _ = self.table.quarantine_tier(Tier.accelerator)
            else:
                _ = self.table.quarantine_backend(backend)
            if (
                backend == BackendId.cuda
                or backend == BackendId.rocm
                or backend == BackendId.level_zero
                or backend == BackendId.metal
            ):
                self.gpu_backend = False
        return found

    def diagnose(self) -> String:
        var out = String("tux-framework 0.1\n")
        out += "  os={}\n".format(self.os)
        out += "  crypto={}\n".format(self.crypto.backend)
        out += "  sha={}\n".format(self.sha.path)
        out += "  kernels={}\n".format(self.registry.len())
        out += "  gpu_backend={}\n".format(self.gpu_backend)
        out += "  devices={}\n".format(self.graph.len())
        for i in range(self.graph.len()):
            var dev = self.graph.get(i)
            out += "  [{}] kind={} backend={} simd={}B caps=0x{}\n".format(
                i,
                dev.kind,
                dev.backend,
                dev.simd_bytes,
                dev.caps.bits,
            )
        return out
