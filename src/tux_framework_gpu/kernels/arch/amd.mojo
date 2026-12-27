"""Perfil de kernels para GPUs AMD (ROCm/HIP).

Constantes de geometría de lanzamiento y nombre de perfil usados por
`runtime.state` para instanciar los kernels MAX genéricos.
"""

comptime BLOCK_SIZE: Int = 256


def vendor_name() -> String:
    return "amd"


def block_size() -> Int:
    return BLOCK_SIZE


def profile_name() -> String:
    return "amd-wave64-block256"
