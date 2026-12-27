"""Ejemplo: workload grande que puede delegarse en GPU vía MAX 26.8."""

import tux_framework.api.hal as hal


def main() raises:
    var rt = hal.discover()
    print("gpu disponible:", hal.has_gpu(rt))

    comptime n = 65536
    var src = List[Float32](length=n, fill=1.5)
    var dst = List[Float32](length=n, fill=0.0)

    hal.scale_f32(rt, src.unsafe_ptr(), dst.unsafe_ptr(), n, 3.0)
    print("dst[0] =", dst[0])
    print("dst[n-1] =", dst[n - 1])
