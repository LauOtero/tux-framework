"""Kernels MAX genéricos (arquitectura-agnósticos) para `tux-framework-gpu`.

Los kernels se definen una sola vez y se instancian con la geometría del perfil
de arquitectura activo (`kernels.arch`). Mantienen determinismo estricto: el
mapa aplica una operación escalar por elemento y la reducción usa suma por
bloque (warp shuffles + memoria compartida) en orden fijo, sin atomics.
"""

from std.memory import MutPointer, unsafe_stack_allocation
from std.memory.address_space import AddressSpace
from std.origin import MutUntrackedOrigin

from max.gpu import (
    WARP_SIZE,
    block_dim,
    block_idx,
    lane_id,
    thread_idx,
    warp_id,
)
from max.gpu.primitives import warp
from max.gpu.sync import barrier


@inline(.always)
def op_mul(x: Float32, y: Float32) -> Float32:
    return x * y


def fused_linear_kernel(
    src: MutPointer[Float32, MutUntrackedOrigin],
    dst: MutPointer[Float32, MutUntrackedOrigin],
    n: Int32,
    scale: Float32,
    bias: Float32,
):
    """Kernel GPU fusionado: `dst[i] = src[i] * scale + bias`."""
    var i = Int32(block_idx.x * block_dim.x + thread_idx.x)
    guard i < n else:
        return
    dst.unsafe_store(Int(i), src.unsafe_load(Int(i)) * scale + bias)


def generic_map_kernel[
    dtype: DType,
    op: def(Scalar[dtype], Scalar[dtype]) thin -> Scalar[dtype],
](
    src: MutPointer[Scalar[dtype], MutUntrackedOrigin],
    dst: MutPointer[Scalar[dtype], MutUntrackedOrigin],
    n: Int32,
    arg: Scalar[dtype],
):
    """Kernel genérico de mapa elementwise `dst[i] = op(src[i], arg)`."""
    var i = Int32(block_idx.x * block_dim.x + thread_idx.x)
    guard i < n else:
        return
    dst.unsafe_store(Int(i), op(src.unsafe_load(Int(i)), arg))


@inline(.always)
def block_sum[
    NUM_WARPS: Int,
](
    local: Float32,
    shared: MutPointer[
        Float32, MutUntrackedOrigin, address_space=AddressSpace.shared
    ],
) -> Float32:
    """Suma determinista de un bloque: warp shuffle + memoria compartida."""
    var wsum = warp.sum(SIMD[DType.float32, 1](local))
    if lane_id() == 0:
        shared.unsafe_store(Int(warp_id()), wsum)
    barrier()
    var val = Float32(0)
    if Int(thread_idx.x) < NUM_WARPS:
        val = shared.unsafe_load(Int(thread_idx.x))
    if warp_id() == 0:
        return warp.sum(SIMD[DType.float32, 1](val))
    return Float32(0)


def reduce_partial_kernel[
    BLOCK: Int,
](
    src: MutPointer[Float32, MutUntrackedOrigin],
    partials: MutPointer[Float32, MutUntrackedOrigin],
    n: Int32,
    chunk: Int32,
):
    """Fase 1: cada bloque suma su chunk contiguo y escribe `partials[b]`."""
    comptime assert BLOCK % WARP_SIZE == 0
    var base = Int(block_idx.x) * Int(chunk)
    var end = min(base + Int(chunk), Int(n))
    var local = Float32(0)
    for i in range(base + Int(thread_idx.x), end, BLOCK):
        local += src.unsafe_load(i)
    var shared = unsafe_stack_allocation[
        BLOCK // WARP_SIZE, Float32, address_space=.shared
    ]()
    var total = block_sum[BLOCK // WARP_SIZE](local, shared)
    if thread_idx.x == 0:
        partials.unsafe_store(Int(block_idx.x), total)


def reduce_final_kernel[
    BLOCK: Int,
](
    partials: MutPointer[Float32, MutUntrackedOrigin],
    result: MutPointer[Float32, MutUntrackedOrigin],
    count: Int32,
):
    """Fase 2: un bloque reduce los parciales en orden fijo al escalar final."""
    comptime assert BLOCK % WARP_SIZE == 0
    var local = Float32(0)
    for i in range(Int(thread_idx.x), Int(count), BLOCK):
        local += partials.unsafe_load(i)
    var shared = unsafe_stack_allocation[
        BLOCK // WARP_SIZE, Float32, address_space=.shared
    ]()
    var total = block_sum[BLOCK // WARP_SIZE](local, shared)
    if thread_idx.x == 0:
        result.unsafe_store(0, total)
