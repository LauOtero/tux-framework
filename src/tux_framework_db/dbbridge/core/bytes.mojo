"""Copias de bytes vectorizadas (SIMD) para el núcleo portable de DBBridge.

Los kernels usan ``vectorize`` con el ancho nativo de ``UInt8`` del target
(SSE/AVX en x86_64, NEON en arm64) y delegan la cola en iteraciones escalares.
"""

from std.algorithm.functional import vectorize
from std.memory import MutPointer
from std.sys.info import simd_width_of


@inline(.always)
def copy_bytes_into(
    dst: MutPointer[UInt8, _], src: Pointer[UInt8, _], n: Int
) -> None:
    """Copia ``n`` bytes de ``src`` a ``dst`` con vectorización SIMD.

    Args:
        dst: Destino con capacidad para al menos ``n`` bytes.
        src: Origen con al menos ``n`` bytes legibles.
        n: Número de bytes a copiar.
    """
    if n == 0:
        return

    @inline(.always)
    def body[width: Int](i: Int) {src, dst}:
        # SAFETY: vectorize genera i + width <= n para bloques vectoriales y
        # delega la cola en iteraciones escalares con width == 1.
        var chunk = src.unsafe_load[width=width](i)
        dst.unsafe_store(i, chunk)

    vectorize[simd_width_of[DType.uint8](), unroll_factor=4](n, body)


@inline(.always)
def copy_bytes_to_list(src: Pointer[UInt8, _], n: Int) -> List[UInt8]:
    """Copia ``n`` bytes desde un puntero a un ``List[UInt8]`` nuevo.

    Args:
        src: Origen con al menos ``n`` bytes legibles.
        n: Número de bytes a copiar.

    Returns:
        Lista propia con los bytes copiados.
    """
    var out = List[UInt8](unsafe_uninit_length=n)
    if n == 0:
        return out^
    copy_bytes_into(out.unsafe_ptr(), src, n)
    return out^


@inline(.always)
def copy_span_to_list(value: Span[UInt8, _]) -> List[UInt8]:
    """Copia un ``Span[UInt8]`` a un ``List[UInt8]`` nuevo.

    Args:
        value: Bytes a copiar.

    Returns:
        Lista propia con los bytes copiados.
    """
    var n = len(value)
    if n == 0:
        return List[UInt8]()
    return copy_bytes_to_list(value.unsafe_ptr(), n)
