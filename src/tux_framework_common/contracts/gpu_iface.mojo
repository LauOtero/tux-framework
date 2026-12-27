"""Contratos comunes entre el componente Mojo (`tux-framework`) y el backend GPU MAX.

Define únicamente tipos y traits runtime-agnósticos: este módulo no importa
`max.*` ni depende del runtime de Mojo. Ello permite que:

- `tux-framework` (capa HAL Mojo) dependa de estas interfaces sin arrastrar MAX.
- `tux-framework-gpu` (inferencia/aceleración MAX) implemente los traits sin
  importar `tux-framework`, evitando acoplamientos circulares.
"""

from std.collections.optional import Optional
from std.memory import ImmPointer, MutPointer
from std.origin import MutUntrackedOrigin


@fieldwise_init
struct GpuMeasure(Copyable, Movable, ImplicitlyCopyable):
    """Medición empírica de enlace, lanzamiento y ancho de banda GPU."""

    var available: Bool
    var accel_bw: Int
    var link_bw: Int
    var launch_us: Int
    var sync_us: Int


trait GpuCalibrator:
    """Proveedor de mediciones GPU para `CostModel.measure_empirical`."""

    def measure_gpu(
        self, host_src: ImmPointer[Float32, MutUntrackedOrigin]
    ) -> GpuMeasure:
        ...


trait GpuBackend:
    """Backend GPU de operaciones elementales consumido por la capa HAL.

    Todas las operaciones degradan devolviendo `False`/`None` (nunca abortan)
    cuando el contexto no está disponible o la operación falla.
    """

    def gpu_available(self) -> Bool:
        """True si el backend tiene un contexto GPU utilizable."""
        ...

    def offload_scale_f32(
        self,
        src: ImmPointer[Float32, MutUntrackedOrigin],
        dst: MutPointer[Float32, MutUntrackedOrigin],
        n: Int,
        factor: Float32,
    ) -> Bool:
        """`dst = src * factor` en GPU; False para degradar a CPU."""
        ...

    def offload_reduce_f32(
        self,
        src: ImmPointer[Float32, MutUntrackedOrigin],
        n: Int,
    ) -> Optional[Float32]:
        """Suma determinista en GPU; None para degradar a CPU."""
        ...

    def offload_fuse_linear_f32(
        self,
        src: ImmPointer[Float32, MutUntrackedOrigin],
        dst: MutPointer[Float32, MutUntrackedOrigin],
        n: Int,
        scale: Float32,
        bias: Float32,
    ) -> Bool:
        """`dst = src * scale + bias` fusionado en GPU; False para degradar."""
        ...

trait GpuProvider(GpuCalibrator, GpuBackend):
    """Backend GPU completo para el modo conjunto (operaciones + calibración)."""

    pass
