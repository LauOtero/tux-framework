"""Interfaces de hardware para la aceleración GPU nativa de `tux-framework`.

En Mojo 1.3.0 no existe `std.gpu`: las primitivas GPU se exponen en `max.gpu`
(componente `tux-framework-gpu`). Este módulo describe lo que el componente Mojo
detecta y puede usar por sí mismo sin importar `max.*`: presencia de
acelerador configurado en el objetivo, ancho SIMD nativo, línea de caché y
espacios de memoria.
"""

from std.sys.info import CompilationTarget, has_accelerator, simd_width_of

from contracts.capabilities import CapabilitySet, DeviceDescriptor, empty_device
from contracts.domain import (
    Arch,
    BackendId,
    DeviceKind,
    MemorySpaceMask,
    MicroArch,
    Vendor,
)


@fieldwise_init
struct NativeGpuCaps(Copyable, Movable, ImplicitlyCopyable):
    """Capacidades GPU visibles desde el componente Mojo (sin MAX)."""

    var accelerator_present: Bool
    var simd_bytes: Int
    var cache_line: Int
    var arch: Arch
    var backend_hint: BackendId
    var memory_spaces: UInt32


def _native_arch() -> Arch:
    comptime if CompilationTarget.is_x86():
        return Arch.x86_64
    elif CompilationTarget.is_arm():
        return Arch.arm64
    elif CompilationTarget.is_riscv():
        return Arch.riscv64
    return Arch.unknown


def _hinted_backend() -> BackendId:
    """Backend GPU esperado para la plataforma (pista, no sondado)."""
    comptime if CompilationTarget.is_macos():
        return BackendId.metal
    return BackendId.level_zero


def _native_cache_line() -> Int:
    comptime if CompilationTarget.is_macos():
        return 128
    return 64


def _native_memory_spaces() -> UInt32:
    var spaces = MemorySpaceMask.DEVICE | MemorySpaceMask.MANAGED
    comptime if CompilationTarget.is_macos():
        spaces = spaces | MemorySpaceMask.SHARED_VIRTUAL
    return spaces


def probe_native_gpu() -> NativeGpuCaps:
    """Sondea las capacidades nativas de aceleración del objetivo compilado."""
    return NativeGpuCaps(
        accelerator_present=has_accelerator(),
        simd_bytes=simd_width_of[DType.uint8](),
        cache_line=_native_cache_line(),
        arch=_native_arch(),
        backend_hint=_hinted_backend(),
        memory_spaces=_native_memory_spaces(),
    )


def native_gpu_descriptor(id: UInt32 = 0) -> DeviceDescriptor:
    """Construye un `DeviceDescriptor` GPU a partir de las capacidades nativas."""
    var caps = probe_native_gpu()
    var desc = empty_device()
    desc.id = id
    desc.kind = DeviceKind.gpu
    desc.arch = caps.arch
    desc.vendor = Vendor.unknown
    desc.uarch = MicroArch.generic
    desc.backend = caps.backend_hint
    desc.caps = CapabilitySet(0).add(CapabilitySet.GPU_COMPUTE)
    desc.simd_bytes = caps.simd_bytes
    desc.cache_line = caps.cache_line
    desc.mem_spaces = caps.memory_spaces
    desc.healthy = caps.accelerator_present
    return desc
