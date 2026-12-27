"""Selección `comptime` del perfil de arquitectura GPU activo.

En Mojo 1.3.0 las primitivas GPU se exponen en `max.gpu` (no existe `std.gpu`)
y el objetivo activo se consulta con `default_accelerator()`. Este módulo elige
el perfil de `arch/<vendor>.mojo` sin ramas de ISA en runtime.
"""

from max.gpu.host import default_accelerator

from kernels.arch import amd, apple, nvidia

comptime DEFAULT_BLOCK_SIZE: Int = 256


def active_vendor() -> String:
    """Vendor GPU del objetivo de compilación."""
    comptime if default_accelerator().is_nvidia_gpu():
        return nvidia.vendor_name()
    elif default_accelerator().is_amd_gpu():
        return amd.vendor_name()
    elif default_accelerator().is_apple_gpu():
        return apple.vendor_name()
    return "generic"


def active_block_size() -> Int:
    """Tamaño de bloque de hilos del perfil activo."""
    comptime if default_accelerator().is_nvidia_gpu():
        return nvidia.block_size()
    elif default_accelerator().is_amd_gpu():
        return amd.block_size()
    elif default_accelerator().is_apple_gpu():
        return apple.block_size()
    return DEFAULT_BLOCK_SIZE


def active_profile() -> String:
    """Nombre del perfil activo (diagnóstico)."""
    comptime if default_accelerator().is_nvidia_gpu():
        return nvidia.profile_name()
    elif default_accelerator().is_amd_gpu():
        return amd.profile_name()
    elif default_accelerator().is_apple_gpu():
        return apple.profile_name()
    return "generic-block256"
