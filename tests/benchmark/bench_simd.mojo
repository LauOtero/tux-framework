"""Benchmark del KSC SIMD frente a la ruta escalar."""

from std.time import perf_counter_ns

from tux_framework.backend.cpu_simd import scale_f32_scalar
from tux_framework.dispatch.specialization import scale_f32_dispatch


def main():
    var n = 1 << 18
    var src = List[Float32](length=n, fill=1.0)
    var dst = List[Float32](length=n, fill=0.0)
    var reps = 20

    # Calentamiento
    scale_f32_dispatch(src.unsafe_ptr(), dst.unsafe_ptr(), n, 2.0)
    scale_f32_scalar(src.unsafe_ptr(), dst.unsafe_ptr(), n, 2.0)

    var t0 = Int(perf_counter_ns())
    for _ in range(reps):
        scale_f32_dispatch(src.unsafe_ptr(), dst.unsafe_ptr(), n, 2.0)
    var t1 = Int(perf_counter_ns())
    var vec_ns = t1 - t0

    var t2 = Int(perf_counter_ns())
    for _ in range(reps):
        scale_f32_scalar(src.unsafe_ptr(), dst.unsafe_ptr(), n, 2.0)
    var t3 = Int(perf_counter_ns())
    var scalar_ns = t3 - t2

    var total_bytes = (n * 4 * 2) * reps
    var vec_gbps = Float64(total_bytes) / Float64(vec_ns)
    var scalar_gbps = Float64(total_bytes) / Float64(scalar_ns)
    print("scale_f32 KSC    : {} ns -> {} GB/s".format(vec_ns, vec_gbps))
    print("scale_f32 escalar: {} ns -> {} GB/s".format(scalar_ns, scalar_gbps))
    if vec_ns > 0:
        print("speedup = {}x".format(Float64(scalar_ns) / Float64(vec_ns)))
    print("checksum = {}".format(dst[0] + dst[n - 1]))
