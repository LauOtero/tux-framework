"""Backend CPU SIMD y kernels software de referencia."""

from std.memory import ImmPointer, MutPointer

from tux_framework.dispatch.specialization import scale_f32_dispatch


@inline(.always)
def scale_f32(
    src: ImmPointer[Float32, _],
    dst: MutPointer[Float32, _],
    n: Int,
    factor: Float32 = 2.0,
):
    scale_f32_dispatch(src, dst, n, factor)


def scale_f32_scalar(
    src: ImmPointer[Float32, _],
    dst: MutPointer[Float32, _],
    n: Int,
    factor: Float32,
):
    for i in range(n):
        dst.unsafe_store(i, src.unsafe_load(i) * factor)


def sum_f32(src: ImmPointer[Float32, _], n: Int) -> Float32:
    var acc = Float32(0)
    for i in range(n):
        acc += src.unsafe_load(i)
    return acc


def crc32c(
    src: ImmPointer[UInt8, _],
    n: Int,
    init: UInt32 = 0xFFFFFFFF,
    xorout: UInt32 = 0xFFFFFFFF,
) -> UInt32:
    """CRC-32C (Castagnoli, polinomio reflejado 0x82F63B78), ruta bitwise.

    Implementación sin ramas dependientes del contenido para servir de
    oráculo determinista en las pruebas de tiempo constante.
    """
    var crc = init
    for i in range(n):
        crc = crc ^ UInt32(src.unsafe_load(i))
        for _ in range(8):
            var mask = UInt32(0) - (crc & UInt32(1))
            crc = (crc >> UInt32(1)) ^ (UInt32(0x82F63B78) & mask)
    return crc ^ xorout
