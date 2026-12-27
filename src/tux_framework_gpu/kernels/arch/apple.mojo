"""Perfil de kernels para Apple Silicon (Metal).

En Apple Silicon los threadgroups son más pequeños; se usa `BLOCK_SIZE = 128`
(4 warps/simdgroups). Constantes usadas por `runtime.state` para instanciar
los kernels MAX genéricos.
"""

comptime BLOCK_SIZE: Int = 128


def vendor_name() -> String:
    return "apple"


def block_size() -> Int:
    return BLOCK_SIZE


def profile_name() -> String:
    return "apple-simdgroup128"
