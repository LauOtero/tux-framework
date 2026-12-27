"""Benchmark de offload GPU (MAX) frente a CPU para `scale_f32` (modo conjunto)."""

from std.time import perf_counter_ns

import tux_framework.api.hal as hal
from tux_framework.backend import cpu_simd
from facade import create_session, gpu_available, scale_f32


def main() raises:
    var gpu = create_session()
    var rt = hal.discover_with_gpu(gpu, calibrate=False)
    var n = 1 << 20
    var src = List[Float32](length=n, fill=1.0)
    var dst = List[Float32](length=n, fill=0.0)

    if not gpu_available():
        print("bench_offload: sin GPU utilizable; se omite la comparativa")
        return

    # Calentamiento
    _ = scale_f32(src.unsafe_ptr(), dst.unsafe_ptr(), n, 2.0)
    cpu_simd.scale_f32(src.unsafe_ptr(), dst.unsafe_ptr(), n, 2.0)

    var t0 = Int(perf_counter_ns())
    var gpu_ok = scale_f32(src.unsafe_ptr(), dst.unsafe_ptr(), n, 2.0)
    var t1 = Int(perf_counter_ns())

    var t2 = Int(perf_counter_ns())
    cpu_simd.scale_f32(src.unsafe_ptr(), dst.unsafe_ptr(), n, 2.0)
    var t3 = Int(perf_counter_ns())

    print("gpu_ok={} gpu={} ns cpu={} ns".format(gpu_ok, t1 - t0, t3 - t2))
    if gpu_ok and (t1 - t0) < (t3 - t2):
        print("offload rentable para n = {}".format(n))
    else:
        print("offload no rentable o degradado para n = {}".format(n))

    # Ruta transparente combinada de la fachada HAL
    var t4 = Int(perf_counter_ns())
    hal.scale_f32_gpu(rt, gpu, src.unsafe_ptr(), dst.unsafe_ptr(), n, 2.0)
    var t5 = Int(perf_counter_ns())
    print("hal.scale_f32_gpu: {} ns".format(t5 - t4))
