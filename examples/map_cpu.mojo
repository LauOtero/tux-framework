"""Ejemplo: transformación transparente en CPU (con offload si es rentable)."""

import tux_framework.api.hal as hal


def main() raises:
    var rt = hal.discover()
    print(hal.diagnose(rt))

    var src: List[Float32] = [1.0, 2.0, 3.0, 4.0, 5.0, 6.0, 7.0, 8.0]
    var dst = List[Float32](length=len(src), fill=0.0)

    hal.scale_f32(rt, src.unsafe_ptr(), dst.unsafe_ptr(), len(src), 2.0)

    print("dst[0] =", dst[0])
    print("dst[7] =", dst[7])
    print("suma   =", hal.reduce_f32(rt, src.unsafe_ptr(), len(src)))
