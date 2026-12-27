"""Kernel Specialization Cache: `comptime match` + `@inline(policy)`."""

from std.algorithm.functional import vectorize
from std.builtin.inline_level import InlineLevel
from std.memory import ImmPointer, MutPointer
from std.sys.info import simd_width_of


@inline(policy)
def scale_impl[
    policy: InlineLevel,
    width: Int,
    unroll: Int,
](
    src: ImmPointer[Float32, _],
    dst: MutPointer[Float32, _],
    n: Int,
    factor: Float32,
):
    guard n > 0 else:
        return
    def _body[w: Int](i: Int) {imm dst, imm src, factor}:
        var f = SIMD[DType.float32, w](factor)
        dst.unsafe_store[width=w](i, src.unsafe_load[width=w](i) * f)
    vectorize[width, unroll_factor=unroll](n, _body)


def scale_f32_dispatch(
    src: ImmPointer[Float32, _],
    dst: MutPointer[Float32, _],
    n: Int,
    factor: Float32,
):
    """Selecciona en compilación el brazo especializado para el ancho real."""
    comptime width = simd_width_of[DType.float32]()
    comptime match width:
        case 16:
            scale_impl[.always, 16, 2](src, dst, n, factor)
        case 8:
            scale_impl[.always, 8, 4](src, dst, n, factor)
        case 4:
            scale_impl[.always, 4, 4](src, dst, n, factor)
        case _:
            scale_impl[.always, 1, 1](src, dst, n, factor)
