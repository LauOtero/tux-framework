"""Lógica de inicialización de la GPU nativa en el componente Mojo."""

from tux_framework.gpu.hw import NativeGpuCaps, probe_native_gpu


@fieldwise_init
struct GpuInitPlan(Copyable, Movable, ImplicitlyCopyable):
    """Plan de inicialización GPU nativo: ruta SIMD y delegación de offload."""

    var caps: NativeGpuCaps
    var use_native_simd: Bool
    var offload_delegated: Bool
    var block_elems: Int


def init_native_gpu() -> GpuInitPlan:
    """Determina la ruta de aceleración nativa del componente Mojo.

    - La ruta SIMD nativa (`use_native_simd`) siempre está disponible.
    - Si el objetivo declara acelerador (`caps.accelerator_present`), el
      offload a GPU se delega en un backend externo (p. ej. `tux-framework-gpu`).
    - `block_elems` es el número de `Float32` por vector SIMD nativo.
    """
    var caps = probe_native_gpu()
    var per_vector = caps.simd_bytes // 4
    if per_vector < 1:
        per_vector = 1
    return GpuInitPlan(
        caps=caps,
        use_native_simd=True,
        offload_delegated=caps.accelerator_present,
        block_elems=per_vector,
    )
