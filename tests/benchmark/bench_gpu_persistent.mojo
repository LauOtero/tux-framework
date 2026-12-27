"""Benchmark de GPU persistente: staging host, cadena en dispositivo y reduce."""

from std.time import perf_counter_ns

import tux_framework.api.hal as hal
from tux_framework.backend import cpu_simd
from facade import (
    alloc_device_tensor,
    copy_from_device,
    copy_to_device,
    create_session,
    map_f32_device,
    scale_f32,
    reduce_f32_device,
    synchronize_device,
)


def main() raises:
    var gpu = create_session()
    var rt = hal.discover_with_gpu(gpu, calibrate=False)
    var n = 1 << 20
    var src = List[Float32](length=n, fill=1.0)
    var dst = List[Float32](length=n, fill=0.0)
    for i in range(n):
        src[i] = Float32(i % 97) * 0.25

    # Calentamiento (inicializa contexto GPU y compila kernels una vez).
    hal.scale_f32_gpu(rt, gpu, src.unsafe_ptr(), dst.unsafe_ptr(), n, 2.0)
    cpu_simd.scale_f32(src.unsafe_ptr(), dst.unsafe_ptr(), n, 2.0)

    var t0 = Int(perf_counter_ns())
    hal.scale_f32_gpu(rt, gpu, src.unsafe_ptr(), dst.unsafe_ptr(), n, 2.0)
    var t1 = Int(perf_counter_ns())
    _ = scale_f32(src.unsafe_ptr(), dst.unsafe_ptr(), n, 2.0)
    var t2 = Int(perf_counter_ns())
    cpu_simd.scale_f32(src.unsafe_ptr(), dst.unsafe_ptr(), n, 2.0)
    var t3 = Int(perf_counter_ns())
    print(
        "map host staging: persistente={} ns legacy_ctx={} ns cpu={} ns".format(
            t1 - t0, t2 - t1, t3 - t2
        )
    )

    var sum = hal.reduce_f32_gpu(rt, gpu, src.unsafe_ptr(), n)
    var t4 = Int(perf_counter_ns())
    var sum2 = hal.reduce_f32_gpu(rt, gpu, src.unsafe_ptr(), n)
    var t5 = Int(perf_counter_ns())
    _ = cpu_simd.sum_f32(src.unsafe_ptr(), n)
    var t6 = Int(perf_counter_ns())
    var cpu_sum = cpu_simd.sum_f32(src.unsafe_ptr(), n)
    var t7 = Int(perf_counter_ns())
    print(
        "reduce: gpu={} ns cpu={} ns gpu_vs_cpu_rel={}".format(
            t5 - t4, t7 - t6, sum - cpu_sum
        )
    )

    if not gpu.available():
        print("sin contexto GPU: no se mide la cadena en dispositivo")
        return

    var n_ops = 8
    var buf_a = alloc_device_tensor[.float32](gpu, n)
    var buf_b = alloc_device_tensor[.float32](gpu, n)

    var c0 = Int(perf_counter_ns())
    copy_to_device(gpu, buf_a, src.unsafe_ptr())
    for op in range(n_ops):
        if op % 2 == 0:
            map_f32_device(gpu, buf_a, buf_b, 2.0)
        else:
            map_f32_device(gpu, buf_b, buf_a, 0.5)
    copy_from_device(gpu, buf_a, dst.unsafe_ptr())
    synchronize_device(gpu)
    var c1 = Int(perf_counter_ns())

    var h0 = Int(perf_counter_ns())
    for _ in range(n_ops):
        hal.scale_f32_gpu(rt, gpu, src.unsafe_ptr(), dst.unsafe_ptr(), n, 2.0)
    var h1 = Int(perf_counter_ns())

    print(
        "cadena {} ops: dispositivo={} ns ({}/op) staging_host={} ns ({}/op)".format(
            n_ops,
            c1 - c0,
            (c1 - c0) // n_ops,
            h1 - h0,
            (h1 - h0) // n_ops,
        )
    )
    print("reduce_device={} reduce_host_gpu={} reduce={}".format(
        reduce_f32_device(gpu, buf_a), sum2, sum
    ))
