"""Kernels nativos (SIMD) del componente Mojo para la ruta sin MAX.

Implementan la aceleración disponible sin `max.*`: operaciones elementales y
reducción determinista con `vectorize` y `simd_width_of`.
"""

from std.algorithm.functional import vectorize
from std.memory import ImmPointer, MutPointer
from std.sys.info import simd_width_of

from tux_framework.backend.cpu_simd import sum_f32
from tux_framework.dispatch.specialization import scale_f32_dispatch


@inline(.always)
def native_scale_f32(
    src: ImmPointer[Float32, _],
    dst: MutPointer[Float32, _],
    n: Int,
    factor: Float32,
):
    """Kernel nativo SIMD `dst[i] = src[i] * factor` (un solo pase)."""
    scale_f32_dispatch(src, dst, n, factor)


def native_fuse_linear_f32(
    src: ImmPointer[Float32, _],
    dst: MutPointer[Float32, _],
    n: Int,
    scale: Float32,
    bias: Float32,
):
    """Kernel nativo SIMD de una pasada: `dst[i] = src[i] * scale + bias`."""
    guard n > 0 else:
        return
    comptime w = simd_width_of[DType.float32]()
    def _body[width: Int](i: Int) {imm src, imm dst, scale, bias}:
        var v = src.unsafe_load[width=width](i)
        dst.unsafe_store[width=width](
            i,
            v * SIMD[DType.float32, width](scale)
            + SIMD[DType.float32, width](bias),
        )
    vectorize[w, unroll_factor=4](n, _body)


def native_reduce_f32(src: ImmPointer[Float32, _], n: Int) -> Float32:
    """Reducción determinista de suma (orden fijo, sin atomics)."""
    if n <= 0:
        return Float32(0)
    return sum_f32(src, n)
