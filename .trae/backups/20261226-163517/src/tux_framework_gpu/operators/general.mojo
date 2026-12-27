"""Operadores generales sobre el estado GPU MAX.

Separados de los kernels por arquitectura (`kernels` /
`kernels.arch`) y de la capa HAL Mojo: aquí viven sólo las operaciones
generales (mapa, reducción, fusión linear, buffers residentes) que actúan sobre
un `GpuState` ya creado. Todas degradan devolviendo `False`/`None`.
"""

from std.collections.optional import Optional
from std.memory import ImmPointer, MutPointer, Pointer
from std.origin import MutUntrackedOrigin
from std.sys.info import has_accelerator

from max.gpu.host import DeviceBuffer

from contracts.errors import HalError, HalErrorKind
from operators.buffer import DeviceTensor
from operators.plan import plan_map, plan_reduce
from runtime.state import GpuState


def gpu_available() -> Bool:
    """Comprueba que existe acelerador y contexto MAX utilizable."""
    comptime if has_accelerator():
        try:
            var ctx = GpuState.create()
            ctx.ctx.synchronize()
            return True
        except:
            return False
    return False


def _scale_on_state(
    state: GpuState,
    src: ImmPointer[Float32, _],
    dst: MutPointer[Float32, _],
    n: Int,
    factor: Float32,
) -> Bool:
    try:
        var d_src = state.ctx.enqueue_create_buffer[.float32](n)
        var d_dst = state.ctx.enqueue_create_buffer[.float32](n)
        var plan = plan_map(n)
        state.ctx.enqueue_copy(d_src, src)
        state.ctx.enqueue_function(
            state.map_mul,
            d_src,
            d_dst,
            Int32(n),
            factor,
            grid_dim=plan.grid,
            block_dim=plan.block,
        )
        state.ctx.enqueue_copy(dst, d_dst)
        state.ctx.synchronize()
        return True
    except:
        return False


def scale_on_state(
    state: GpuState,
    src: ImmPointer[Float32, _],
    dst: MutPointer[Float32, _],
    n: Int,
    factor: Float32,
) -> Bool:
    """`dst = src * factor` sobre un estado GPU existente."""
    comptime if has_accelerator():
        if n <= 0:
            return n == 0
        if n > Int(Int32.max):
            return False
        return _scale_on_state(state, src, dst, n, factor)
    return False


def scale_f32(
    src: ImmPointer[Float32, _],
    dst: MutPointer[Float32, _],
    n: Int,
    factor: Float32,
) -> Bool:
    """Ruta autocontenida `dst = src * factor` (crea estado si hace falta)."""
    comptime if has_accelerator():
        if n <= 0:
            return n == 0
        if n > Int(Int32.max):
            return False
        try:
            var state = GpuState.create()
            return _scale_on_state(state, src, dst, n, factor)
        except:
            return False
    return False


def scale_f32_zero_copy(
    state: GpuState,
    src: MutPointer[Float32, MutUntrackedOrigin],
    dst: MutPointer[Float32, MutUntrackedOrigin],
    n: Int,
    factor: Float32,
) -> Bool:
    """`dst = src * factor` envolviendo memoria compartida sin copias.

    Los punteros deben provenir de `DmaBufAllocator`/`UnifiedAppleAllocator`
    (base alineada a página y asignación viva durante la llamada). Si el
    dispositivo no soporta el envolvimiento o la alineación no es válida,
    devuelve `False` para degradar.
    """
    comptime if has_accelerator():
        if n <= 0:
            return n == 0
        if n > Int(Int32.max):
            return False
        try:
            var d_src = state.ctx.wrap_host_memory[.float32](src, n)
            var d_dst = state.ctx.wrap_host_memory[.float32](dst, n)
            var plan = plan_map(n)
            state.ctx.enqueue_function(
                state.map_mul,
                d_src,
                d_dst,
                Int32(n),
                factor,
                grid_dim=plan.grid,
                block_dim=plan.block,
            )
            state.ctx.synchronize()
            return True
        except:
            return False
    return False


def _reduce_device(
    state: GpuState, src_db: DeviceBuffer[.float32], n: Int
) raises -> Float32:
    var plan = plan_reduce(n)
    var d_part = state.ctx.enqueue_create_buffer[.float32](plan.chunks)
    var d_out = state.ctx.enqueue_create_buffer[.float32](1)
    state.ctx.enqueue_function(
        state.reduce_partial,
        src_db,
        d_part,
        Int32(n),
        Int32(plan.block),
        grid_dim=plan.grid,
        block_dim=plan.block,
    )
    state.ctx.enqueue_function(
        state.reduce_final,
        d_part,
        d_out,
        Int32(plan.chunks),
        grid_dim=1,
        block_dim=plan.block,
    )
    var total: Float32 = 0.0
    state.ctx.enqueue_copy(Pointer(to=total), d_out)
    state.ctx.synchronize()
    return total


def reduce_on_state(
    state: GpuState, src: ImmPointer[Float32, _], n: Int
) -> Optional[Float32]:
    """Suma determinista en GPU sobre un estado existente."""
    comptime if has_accelerator():
        if n <= 0 or n > Int(Int32.max):
            return None
        try:
            var d_src = state.ctx.enqueue_create_buffer[.float32](n)
            state.ctx.enqueue_copy(d_src, src)
            return Optional[Float32](_reduce_device(state, d_src, n))
        except:
            return None
    return None


def reduce_f32(src: ImmPointer[Float32, _], n: Int) -> Optional[Float32]:
    """Ruta autocontenida de reducción en GPU (crea estado si hace falta)."""
    comptime if has_accelerator():
        if n <= 0 or n > Int(Int32.max):
            return None
        try:
            var state = GpuState.create()
            var d_src = state.ctx.enqueue_create_buffer[.float32](n)
            state.ctx.enqueue_copy(d_src, src)
            return Optional[Float32](_reduce_device(state, d_src, n))
        except:
            return None
    return None


def _fuse_linear_on_state(
    state: GpuState,
    src: ImmPointer[Float32, _],
    dst: MutPointer[Float32, _],
    n: Int,
    scale: Float32,
    bias: Float32,
) -> Bool:
    try:
        var d_src = state.ctx.enqueue_create_buffer[.float32](n)
        var d_dst = state.ctx.enqueue_create_buffer[.float32](n)
        var plan = plan_map(n)
        state.ctx.enqueue_copy(d_src, src)
        state.ctx.enqueue_function(
            state.fused_linear,
            d_src,
            d_dst,
            Int32(n),
            scale,
            bias,
            grid_dim=plan.grid,
            block_dim=plan.block,
        )
        state.ctx.enqueue_copy(dst, d_dst)
        state.ctx.synchronize()
        return True
    except:
        return False


def fuse_linear_on_state(
    state: GpuState,
    src: ImmPointer[Float32, _],
    dst: MutPointer[Float32, _],
    n: Int,
    scale: Float32,
    bias: Float32,
) -> Bool:
    """`dst = src * scale + bias` fusionado en un único kernel GPU."""
    comptime if has_accelerator():
        if n <= 0:
            return n == 0
        if n > Int(Int32.max):
            return False
        return _fuse_linear_on_state(state, src, dst, n, scale, bias)
    return False


def fuse_linear_f32(
    src: ImmPointer[Float32, _],
    dst: MutPointer[Float32, _],
    n: Int,
    scale: Float32,
    bias: Float32,
) -> Bool:
    """Ruta GPU autocontenida `dst = src * scale + bias` (degradable)."""
    comptime if has_accelerator():
        if n <= 0:
            return n == 0
        if n > Int(Int32.max):
            return False
        try:
            var state = GpuState.create()
            return _fuse_linear_on_state(state, src, dst, n, scale, bias)
        except:
            return False
    return False


def make_device_tensor[
    dtype: DType
](state: GpuState, n: Int) raises HalError -> DeviceTensor[dtype]:
    """Reserva un `DeviceTensor[dtype]` persistente en el contexto dado."""
    guard n >= 0 else:
        raise HalError(
            kind=HalErrorKind.invalid_argument,
            detail="n negativo en make_device_tensor",
            device=-1,
        )
    comptime if has_accelerator():
        try:
            var db = state.ctx.enqueue_create_buffer[dtype](n)
            return DeviceTensor[dtype](db, n)
        except e:
            raise HalError(
                kind=HalErrorKind.out_of_memory,
                detail=String(e),
                device=-1,
            )
    raise HalError(
        kind=HalErrorKind.not_supported,
        detail="sin acelerador configurado",
        device=-1,
    )


def map_buffer(
    state: GpuState,
    src: DeviceTensor[.float32],
    dst: DeviceTensor[.float32],
    factor: Float32,
) -> Bool:
    """Encola `dst = src * factor` sobre tensores residentes (sin sincronizar)."""
    comptime if has_accelerator():
        var n = src.len()
        if n <= 0 or n != dst.len() or n > Int(Int32.max):
            return False
        var plan = plan_map(n)
        try:
            state.ctx.enqueue_function(
                state.map_mul,
                src.handle(),
                dst.handle(),
                Int32(n),
                factor,
                grid_dim=plan.grid,
                block_dim=plan.block,
            )
            return True
        except:
            return False
    return False


def reduce_buffer(
    state: GpuState, src: DeviceTensor[.float32]
) -> Optional[Float32]:
    """Reduce un tensor residente con los kernels precompilados."""
    comptime if has_accelerator():
        var n = src.len()
        if n <= 0 or n > Int(Int32.max):
            return None
        try:
            return Optional[Float32](_reduce_device(state, src.handle(), n))
        except:
            return None
    return None


def synchronize(state: GpuState) -> Bool:
    """Sincroniza el stream del contexto GPU."""
    comptime if has_accelerator():
        try:
            state.ctx.synchronize()
            return True
        except:
            return False
    return False
