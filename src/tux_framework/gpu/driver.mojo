"""Controlador de la ruta nativa Mojo (`NativeGpuDriver`).

Coordina la inicialización (`gpu/init`), los kernels nativos (`gpu/kernels`) y
la planificación de offload. En Mojo 1.3.0 la ejecución de kernels en GPU se
delega en `tux-framework-gpu` (MAX); este controlador garantiza la ruta nativa
determinista (SIMD CPU) y la degradación sin dependencias de MAX.
"""

from std.memory import ImmPointer, MutPointer

from tux_framework.gpu.hw import NativeGpuCaps
from tux_framework.gpu.init import GpuInitPlan, init_native_gpu
from tux_framework.gpu.kernels import (
    native_fuse_linear_f32,
    native_reduce_f32,
    native_scale_f32,
)


struct NativeGpuDriver(Copyable, Movable):
    """Controlador de la aceleración nativa disponible en el componente Mojo."""

    var plan: GpuInitPlan

    def __init__(out self, plan: GpuInitPlan):
        self.plan = plan

    @staticmethod
    def create() -> NativeGpuDriver:
        return NativeGpuDriver(init_native_gpu())

    def caps(self) -> NativeGpuCaps:
        return self.plan.caps

    def accelerator_detected(self) -> Bool:
        """True si el objetivo declara acelerador (offload delegable a `tux-framework-gpu`)."""
        return self.plan.offload_delegated

    def vector_elems(self) -> Int:
        """Número de `Float32` por vector SIMD nativo."""
        return self.plan.block_elems

    def scale_f32(
        self,
        src: ImmPointer[Float32, _],
        dst: MutPointer[Float32, _],
        n: Int,
        factor: Float32,
    ) -> Bool:
        """Ejecuta la ruta nativa SIMD de escalado."""
        native_scale_f32(src, dst, n, factor)
        return True

    def fuse_linear_f32(
        self,
        src: ImmPointer[Float32, _],
        dst: MutPointer[Float32, _],
        n: Int,
        scale: Float32,
        bias: Float32,
    ) -> Bool:
        """Ejecuta la ruta nativa SIMD fusionada `scale + bias`."""
        native_fuse_linear_f32(src, dst, n, scale, bias)
        return True

    def reduce_f32(self, src: ImmPointer[Float32, _], n: Int) -> Float32:
        """Ejecuta la reducción determinista nativa."""
        return native_reduce_f32(src, n)
