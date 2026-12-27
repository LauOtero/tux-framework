"""Fusión de operaciones element-wise (F1): un solo bucle `vectorize`.

`fuse_map2` compone dos transformaciones escalares por parámetro sobre vectores
SIMD y recorre la memoria una única vez, eliminando pasadas intermedias.
Las operaciones se pasan como funciones paramétricas `[w: Int](SIMD[dtype, w],
arg) -> SIMD[dtype, w]`; las closures capturan punteros como `imm`.
"""

from std.algorithm.functional import vectorize
from std.memory import ImmPointer, MutPointer
from std.origin import MutUntrackedOrigin
from std.sys.info import simd_width_of

from contracts.gpu_iface import GpuBackend


def fuse_map2[
    dtype: DType,
    F1: def[w: Int](
        v: SIMD[dtype, w], a: Scalar[dtype]
    ) -> SIMD[dtype, w],
    F2: def[w: Int](
        v: SIMD[dtype, w], b: Scalar[dtype]
    ) -> SIMD[dtype, w],
](
    src: ImmPointer[Scalar[dtype], _],
    dst: MutPointer[Scalar[dtype], _],
    n: Int,
    a: Scalar[dtype],
    b: Scalar[dtype],
    f1: F1,
    f2: F2,
):
    """Aplica `dst[i] = f2(f1(src[i], a), b)` en un único recorrido SIMD."""
    guard n > 0 else:
        return
    comptime width = simd_width_of[dtype]()
    def _fused[w: Int](i: Int) {imm src, imm dst, a, b, imm f1, imm f2}:
        var v = src.unsafe_load[width=w](i)
        dst.unsafe_store[width=w](i, f2[w](f1[w](v, a), b))
    vectorize[width, unroll_factor=4](n, _fused)


@inline(.always)
def op_scale_f32[w: Int](
    v: SIMD[DType.float32, w], factor: Float32
) -> SIMD[DType.float32, w]:
    return v * SIMD[DType.float32, w](factor)


@inline(.always)
def op_bias_f32[w: Int](
    v: SIMD[DType.float32, w], bias: Float32
) -> SIMD[DType.float32, w]:
    return v + SIMD[DType.float32, w](bias)


def fuse_scale_bias(
    src: ImmPointer[Float32, _],
    dst: MutPointer[Float32, _],
    n: Int,
    scale: Float32,
    bias: Float32,
):
    """Atajo CPU: `dst = src * scale + bias` fusionado."""
    fuse_map2[.float32](
        src, dst, n, scale, bias, op_scale_f32, op_bias_f32
    )


def fuse_scale_bias_gpu[G: GpuBackend](
    mut gpu: G,
    src: ImmPointer[Float32, _],
    dst: MutPointer[Float32, _],
    n: Int,
    scale: Float32,
    bias: Float32,
) -> Bool:
    """Ruta GPU fusionada `dst = src * scale + bias` vía backend común.

    Esta capa no depende de MAX: el backend concreto (p. ej. `tux-framework-gpu`)
    implementa `GpuBackend` y degrada devolviendo `False`.
    """
    return gpu.offload_fuse_linear_f32(
        src.unsafe_origin_cast[MutUntrackedOrigin](),
        dst.unsafe_origin_cast[MutUntrackedOrigin](),
        n,
        scale,
        bias,
    )
