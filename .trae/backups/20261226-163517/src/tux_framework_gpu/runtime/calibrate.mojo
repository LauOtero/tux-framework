"""Medición empírica GPU para la calibración del modelo de coste.

Micro-benchmark acotado (< 2 ms) de sincronización, enlace host→device,
lanzamiento de kernel `map_mul` y copia device→device. Devuelve un `GpuMeasure`
(runtime-agnóstico) que `CostModel.measure_empirical` consume sin conocer MAX.
"""

from std.math import max
from std.memory import ImmPointer
from std.time import perf_counter_ns

from contracts.gpu_iface import GpuMeasure
from operators.plan import plan_map
from runtime.state import GpuState


def measure_gpu_empirical(
    state: GpuState, h_src: ImmPointer[Float32, _]
) raises -> GpuMeasure:
    """Mide latencias y anchos de banda reales del contexto GPU."""
    comptime N_GPU = 16384  # 64 KiB
    var d_src = state.ctx.enqueue_create_buffer[.float32](N_GPU)
    var d_dst = state.ctx.enqueue_create_buffer[.float32](N_GPU)
    state.ctx.enqueue_copy(d_src, h_src)
    state.ctx.synchronize()

    var s0 = perf_counter_ns()
    for _ in range(4):
        state.ctx.synchronize()
    var sync_ns = max((perf_counter_ns() - s0) // 4, 1)

    var l0 = perf_counter_ns()
    state.ctx.enqueue_copy(d_src, h_src)
    state.ctx.synchronize()
    var link_ns = max(perf_counter_ns() - l0, 1)
    var link_bw = Int(
        (UInt64(N_GPU) * UInt64(4) * UInt64(1000)) // UInt64(link_ns)
    )

    var plan = plan_map(N_GPU)
    var k0 = perf_counter_ns()
    state.ctx.enqueue_function(
        state.map_mul,
        d_src,
        d_dst,
        Int32(N_GPU),
        Float32(2.0),
        grid_dim=plan.grid,
        block_dim=plan.block,
    )
    state.ctx.synchronize()
    var kern_ns = max(perf_counter_ns() - k0, 1)
    var sync_us = max(Int(sync_ns // 1000), 1)
    var total_us = max(Int(kern_ns // 1000), 1)
    var launch_us = max(total_us - sync_us, 1)

    var a0 = perf_counter_ns()
    state.ctx.enqueue_copy(d_dst, d_src)
    state.ctx.synchronize()
    var accel_ns = max(perf_counter_ns() - a0, 1)
    var accel_bw = Int(
        (UInt64(N_GPU) * UInt64(4) * UInt64(1000)) // UInt64(accel_ns)
    )
    return GpuMeasure(
        available=True,
        accel_bw=accel_bw,
        link_bw=link_bw,
        launch_us=launch_us,
        sync_us=sync_us,
    )
