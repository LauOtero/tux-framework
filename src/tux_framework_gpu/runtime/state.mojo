"""Contexto GPU MAX persistente y kernels precompilados.

`GpuState` encapsula un único `DeviceContext` y los kernels compilados una sola
vez con la geometría del perfil de arquitectura activo (`kernels.arch`).
Los kernels son deterministas y no dependen del planificador.
"""

from std.memory import MutPointer, unsafe_stack_allocation
from std.origin import MutUntrackedOrigin
from std.sys.info import has_accelerator

from max.gpu import WARP_SIZE
from max.gpu.host import DeviceContext, default_accelerator

from kernels.arch import active_block_size, active_profile, active_vendor
from kernels.generic import (
    fused_linear_kernel,
    generic_map_kernel,
    op_mul,
    reduce_final_kernel,
    reduce_partial_kernel,
)

comptime _TARGET = default_accelerator()
comptime BLOCK_SIZE: Int = active_block_size()
comptime NUM_WARPS: Int = BLOCK_SIZE // WARP_SIZE

comptime _MAP_MUL = generic_map_kernel[.float32, op_mul]
comptime MapMulFn = type_of(
    DeviceContext[_TARGET]().compile_function[_MAP_MUL]()
)
comptime ReducePartialFn = type_of(
    DeviceContext[_TARGET]().compile_function[reduce_partial_kernel[BLOCK_SIZE]]()
)
comptime ReduceFinalFn = type_of(
    DeviceContext[_TARGET]().compile_function[reduce_final_kernel[BLOCK_SIZE]]()
)
comptime FusedLinearFn = type_of(
    DeviceContext[_TARGET]().compile_function[fused_linear_kernel]()
)


def gpu_profile_name() -> String:
    """Identificador legible del perfil de kernels activo."""
    return active_vendor() + ":" + active_profile()


struct GpuState(Copyable, Movable):
    """Contexto GPU persistente con kernels precompilados una única vez."""

    var ctx: DeviceContext[_TARGET]
    var map_mul: MapMulFn
    var reduce_partial: ReducePartialFn
    var reduce_final: ReduceFinalFn
    var fused_linear: FusedLinearFn

    def __init__(
        out self,
        ctx: DeviceContext[_TARGET],
        map_mul: MapMulFn,
        reduce_partial: ReducePartialFn,
        reduce_final: ReduceFinalFn,
        fused_linear: FusedLinearFn,
    ):
        self.ctx = ctx
        self.map_mul = map_mul
        self.reduce_partial = reduce_partial
        self.reduce_final = reduce_final
        self.fused_linear = fused_linear

    @staticmethod
    def create() raises -> GpuState:
        """Crea el contexto y compila los kernels en una sola pasada."""
        comptime if has_accelerator():
            var ctx = DeviceContext[_TARGET]()
            ctx.synchronize()
            return GpuState(
                ctx=ctx,
                map_mul=ctx.compile_function[_MAP_MUL](),
                reduce_partial=ctx.compile_function[
                    reduce_partial_kernel[BLOCK_SIZE]
                ](),
                reduce_final=ctx.compile_function[
                    reduce_final_kernel[BLOCK_SIZE]
                ](),
                fused_linear=ctx.compile_function[fused_linear_kernel](),
            )
        else:
            raise Error("sin acelerador configurado para GpuState")
