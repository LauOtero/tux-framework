"""Perfil de kernels para GPUs NVIDIA (CUDA).

Constantes de geometría de lanzamiento y nombre de perfil usados por
`runtime.state` para instanciar los kernels MAX genéricos.
"""

comptime BLOCK_SIZE: Int = 256


def vendor_name() -> String:
    return "nvidia"


def block_size() -> Int:
    return BLOCK_SIZE


def profile_name() -> String:
    return "nvidia-warp256"
