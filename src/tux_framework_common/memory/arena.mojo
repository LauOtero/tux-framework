"""Arena bump determinista con alineación para descriptores y buffers DMA.

Compartida entre los componentes Mojo y MAX: solo depende de `std` y de los
tipos comunes (`MemorySpace`, `HalError`, `Buffer`).
"""

from std.math import align_up, max
from std.memory import Allocation, Layout, MutPointer, alloc, dealloc
from std.origin import MutUntrackedOrigin
from std.sys.info import size_of

from contracts.domain import MemorySpace
from contracts.errors import HalError, HalErrorKind
from memory.buffer import Buffer


trait Allocator:
    """Contrato mínimo de asignación de memoria del framework."""

    def allocate(
        mut self, bytes: Int, align: Int
    ) raises HalError -> MutPointer[UInt8, MutUntrackedOrigin]:
        ...

    def deallocate(self, ptr: MutPointer[UInt8, MutUntrackedOrigin]) -> None:
        ...


struct ArenaAllocator(Allocator, Movable):
    """Arena bump sobre un `Allocation` propio; sin malloc en rutas críticas."""

    var _storage: Allocation[UInt8, alignment=.of_bytes[64]()]
    var _base: MutPointer[UInt8, MutUntrackedOrigin]
    var _capacity: Int
    var _offset: Int
    var _align: Int

    def __init__(out self, capacity: Int, alignment: Int = 64):
        # La base se alinea a 64 B para evitar cache-line splits y cumplir el
        # contrato de la arena; `_align` acota además cada asignación.
        self._storage = alloc(
            Layout[UInt8, alignment=.of_bytes[64]()](length=capacity)
        )
        self._base = self._storage.unsafe_ptr().unsafe_origin_cast[
            MutUntrackedOrigin
        ]()
        self._capacity = capacity
        self._offset = 0
        self._align = max(alignment, 64)

    def __init__(out self, *, deinit move: Self):
        self._storage = move._storage^
        self._base = move._base
        self._capacity = move._capacity
        self._offset = move._offset
        self._align = move._align

    def __deinit__(deinit self):
        dealloc(self._storage^)

    def allocate(
        mut self, bytes: Int, align: Int
    ) raises HalError -> MutPointer[UInt8, MutUntrackedOrigin]:
        guard bytes >= 0 else:
            raise HalError(
                kind=HalErrorKind.invalid_argument,
                detail="bytes negativo en arena",
                device=-1,
            )
        var a = max(align, self._align)
        var next = align_up(self._offset, a)
        guard next + bytes <= self._capacity else:
            raise HalError(
                kind=HalErrorKind.out_of_memory,
                detail="arena agotada",
                device=-1,
            )
        self._offset = next + bytes
        return self._base.unsafe_offset(next)

    def deallocate(self, ptr: MutPointer[UInt8, MutUntrackedOrigin]) -> None:
        # Arena bump: la liberación es colectiva al destruir la arena.
        pass

    def allocate_buffer[
        dtype: DType, space: MemorySpace
    ](mut self, len: Int) raises HalError -> Buffer[dtype, space]:
        var bytes = len * size_of[dtype]()
        var raw = self.allocate(bytes, self._align)
        var typed = raw.unsafe_bitcast[Scalar[dtype]]()
        return Buffer[dtype, space](typed, len, 0)

    def reset(mut self):
        """Reinicia el puntero de bump para reutilizar la reserva."""
        self._offset = 0

    def allocate_unchecked(
        mut self, bytes: Int, align: Int
    ) -> MutPointer[UInt8, MutUntrackedOrigin]:
        """Reserva sin comprobación de capacidad (llamador ya dimensionó la arena)."""
        var a = max(align, self._align)
        var next = align_up(self._offset, a)
        self._offset = next + bytes
        return self._base.unsafe_offset(next)

    def used_bytes(self) -> Int:
        return self._offset

    def capacity_bytes(self) -> Int:
        return self._capacity
