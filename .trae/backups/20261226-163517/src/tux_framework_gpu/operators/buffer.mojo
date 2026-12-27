"""Tensor residente en dispositivo (RAII sobre `DeviceBuffer` de MAX).

Sustituye a la variante de dispositivo que tenía `memory.buffer`: el
tipo común `Buffer[dtype, space]` ya no conoce MAX, y este tipo exclusivo de
MAX encapsula el recurso del dispositivo con liberación RAII.
"""

from std.memory import ImmPointer, MutPointer

from max.gpu.host import DeviceBuffer


struct DeviceTensor[dtype: DType](Movable):
    """Buffer tipado residente en VRAM/UMA gestionado por el contexto MAX."""

    var _buf: DeviceBuffer[Self.dtype]
    var _len: Int

    def __init__(out self, buf: DeviceBuffer[Self.dtype], len: Int):
        self._buf = buf
        self._len = len

    @inline(.always)
    def len(self) -> Int:
        return self._len

    @inline(.always)
    def is_device(self) -> Bool:
        return True

    @inline(.always)
    def has_device_buffer(self) -> Bool:
        return True

    @inline(.always)
    def handle(self) -> DeviceBuffer[Self.dtype]:
        """Handle subyacente de MAX (uso por `operators.general`)."""
        return self._buf

    def fill(self, value: Scalar[Self.dtype]) raises:
        """Rellena el tensor residente con `value`."""
        self._buf.enqueue_fill(value)

    def copy_from_host(self, src: ImmPointer[Scalar[Self.dtype], _]) raises:
        """Copia asincrónica host→dispositivo."""
        self._buf.enqueue_copy_from(src)

    def copy_to_host(self, dst: MutPointer[Scalar[Self.dtype], _]) raises:
        """Copia asincrónica dispositivo→host."""
        self._buf.enqueue_copy_to(dst)

    def synchronize(self) raises:
        """Sincroniza el stream del contexto que posee el tensor."""
        self._buf.context().synchronize()
