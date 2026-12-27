"""Vista tipada de buffer con espacio de memoria en tipo (type-state).

Compartido entre los componentes Mojo y MAX. `Buffer[dtype, space]` es una
vista no propietaria sobre memoria del usuario o del asignador (arena, pool,
zero-copy). Los buffers residentes en dispositivo los gestiona `tux-framework-gpu`
(`DeviceTensor`), de modo que esta capa común no depende del runtime MAX.
El espacio `MemorySpace.device` se admite como etiqueta de tipo para
descriptores que referencian memoria de dispositivo propiedad del backend.
"""

from std.algorithm.functional import vectorize
from std.collections.optional import Optional
from std.memory import ImmPointer, MutPointer
from std.origin import MutUntrackedOrigin
from std.sys.info import simd_width_of

from contracts.domain import MemorySpace


struct Buffer[dtype: DType, space: MemorySpace](Movable):
    """Buffer tipado; el espacio de memoria es parámetro de compilación."""

    var _ptr: MutPointer[Scalar[Self.dtype], MutUntrackedOrigin]
    var _len: Int
    var _version: UInt32

    def __init__(
        out self,
        ptr: MutPointer[Scalar[Self.dtype], MutUntrackedOrigin],
        len: Int,
        version: UInt32 = 0,
    ):
        self._ptr = ptr
        self._len = len
        self._version = version

    @inline(.always)
    def unsafe_ptr(self) -> MutPointer[Scalar[Self.dtype], MutUntrackedOrigin]:
        return self._ptr

    @inline(.always)
    def len(self) -> Int:
        return self._len

    @inline(.always)
    def memory_space(self) -> MemorySpace:
        return Self.space

    @inline(.always)
    def version(self) -> UInt32:
        return self._version

    def bump_version(mut self):
        self._version += 1

    @inline(.always)
    def is_device(self) -> Bool:
        return Self.space == MemorySpace.device

    @inline(.always)
    def is_shared_memory(self) -> Bool:
        """True para vistas sobre memoria compartida CPU/GPU (DMA-BUF/UMA)."""
        return (
            Self.space == MemorySpace.dmabuf
            or Self.space == MemorySpace.managed
        )

    @inline(.always)
    def has_device_buffer(self) -> Bool:
        """La vista común no encapsula recursos de dispositivo (ver `DeviceTensor`)."""
        return False

    def copy_from(self, src: ImmPointer[Scalar[Self.dtype], _]):
        """Copia `len` elementos con cargas/almacenes vectoriales."""
        comptime assert Self.space != MemorySpace.device, (
            "use el buffer de dispositivo de tux-framework-gpu para MemorySpace.device"
        )
        guard self._len > 0 else:
            return
        var dst = self._ptr
        comptime w = simd_width_of[Scalar[Self.dtype]]()
        comptime if w > 1:
            def _body[width: Int](i: Int) {imm dst, imm src}:
                dst.unsafe_store[width=width](
                    i, src.unsafe_load[width=width](i)
                )
            vectorize[w, unroll_factor=4](self._len, _body)
        else:
            for i in range(self._len):
                dst.unsafe_store(i, src.unsafe_load(i))

    def fill(self, value: Scalar[Self.dtype]):
        """Rellena `len` elementos con un splat SIMD."""
        comptime assert Self.space != MemorySpace.device, (
            "use fill_device del buffer de dispositivo para MemorySpace.device"
        )
        guard self._len > 0 else:
            return
        var dst = self._ptr
        comptime w = simd_width_of[Scalar[Self.dtype]]()
        comptime if w > 1:
            def _body[width: Int](i: Int) {imm dst, value}:
                dst.unsafe_store[width=width](
                    i, SIMD[Self.dtype, width](value)
                )
            vectorize[w, unroll_factor=4](self._len, _body)
        else:
            for i in range(self._len):
                dst.unsafe_store(i, value)
