"""Pool intrusivo de buffers reutilizables (F4), sin malloc en operación.

`BufferPool` pre-asigna un bloque contiguo de `num_slots` slots de tamaño fijo
(alineados a 64 B en Linux y 128 B en Apple Silicon) y gestiona los huecos con
una pila de índices `Array[Int16, MAX_POOL_SLOTS]`. `acquire()` y `release()`
son O(1) deterministas, sin llamadas al sistema ni fragmentación.
"""

from std.collections import Array
from std.collections.optional import Optional
from std.math import align_up
from std.memory import Allocation, Layout, MutPointer, alloc, dealloc
from std.origin import MutUntrackedOrigin
from std.sys.info import CompilationTarget, size_of

from contracts.domain import MemorySpace
from contracts.errors import HalError, HalErrorKind
from memory.buffer import Buffer

comptime MAX_POOL_SLOTS = 64
comptime POOL_ALIGN = 128 if CompilationTarget.is_macos() else 64


struct BufferPool(Movable):
    """Pool de slots fijos con pila intrusiva de índices libres."""

    var _storage: Allocation[UInt8, alignment=.of_bytes[POOL_ALIGN]()]
    var _base: MutPointer[UInt8, MutUntrackedOrigin]
    var _slot_bytes: Int
    var _stride: Int
    var _num_slots: Int
    var _top: Int
    var _free: Array[Int16, MAX_POOL_SLOTS]

    def __init__(
        out self, slot_bytes: Int, num_slots: Int = MAX_POOL_SLOTS
    ) raises HalError:
        guard slot_bytes > 0 else:
            raise HalError(
                kind=HalErrorKind.invalid_argument,
                detail="slot_bytes inválido en BufferPool",
                device=-1,
            )
        guard num_slots > 0 and num_slots <= MAX_POOL_SLOTS else:
            raise HalError(
                kind=HalErrorKind.invalid_argument,
                detail="num_slots fuera de rango en BufferPool",
                device=-1,
            )
        var stride = align_up(slot_bytes, POOL_ALIGN)
        var total = stride * num_slots
        self._storage = alloc(
            Layout[UInt8, alignment=.of_bytes[POOL_ALIGN]()](length=total)
        )
        self._base = self._storage.unsafe_ptr().unsafe_origin_cast[
            MutUntrackedOrigin
        ]()
        self._slot_bytes = slot_bytes
        self._stride = stride
        self._num_slots = num_slots
        self._top = num_slots
        self._free = Array[Int16, MAX_POOL_SLOTS](fill=Int16(0))
        # Pila: el índice 0 se adquiere primero (orden determinista FIFO).
        for i in range(num_slots):
            self._free[i] = Int16(num_slots - 1 - i)

    def __init__(out self, *, deinit move: Self):
        self._storage = move._storage^
        self._base = move._base
        self._slot_bytes = move._slot_bytes
        self._stride = move._stride
        self._num_slots = move._num_slots
        self._top = move._top
        self._free = move._free.copy()

    def __deinit__(deinit self):
        dealloc(self._storage^)

    @inline(.always)
    def slot_bytes(self) -> Int:
        return self._slot_bytes

    @inline(.always)
    def slot_stride(self) -> Int:
        return self._stride

    @inline(.always)
    def num_slots(self) -> Int:
        return self._num_slots

    @inline(.always)
    def available(self) -> Int:
        return self._top

    @inline(.always)
    def in_use(self) -> Int:
        return self._num_slots - self._top

    @inline(.always)
    def alignment(self) -> Int:
        return POOL_ALIGN

    @inline(.always)
    def capacity_bytes(self) -> Int:
        return self._stride * self._num_slots

    def try_acquire(
        mut self,
    ) -> Optional[MutPointer[UInt8, MutUntrackedOrigin]]:
        """Reserva un slot en O(1); devuelve `None` si está agotado."""
        guard self._top > 0 else:
            return None
        self._top -= 1
        var index = Int(self._free[self._top])
        return Optional[MutPointer[UInt8, MutUntrackedOrigin]](
            self._base.unsafe_offset(index * self._stride)
        )

    def acquire(
        mut self,
    ) raises HalError -> MutPointer[UInt8, MutUntrackedOrigin]:
        """Reserva un slot; lanza `out_of_memory` si no quedan huecos."""
        guard self._top > 0 else:
            raise HalError(
                kind=HalErrorKind.out_of_memory,
                detail="BufferPool agotado",
                device=-1,
            )
        self._top -= 1
        var index = Int(self._free[self._top])
        return self._base.unsafe_offset(index * self._stride)

    def acquire_buffer[
        dtype: DType, space: MemorySpace
    ](mut self, len: Int) raises HalError -> Buffer[dtype, space]:
        """Reserva un slot y lo expone como `Buffer[dtype, space]`."""
        guard len >= 0 and len * size_of[dtype]() <= self._slot_bytes else:
            raise HalError(
                kind=HalErrorKind.invalid_argument,
                detail="la vista supera el tamaño del slot del pool",
                device=-1,
            )
        var raw = self.acquire()
        var typed = raw.unsafe_bitcast[Scalar[dtype]]()
        return Buffer[dtype, space](typed, len, 0)

    def release(
        mut self, ptr: MutPointer[UInt8, MutUntrackedOrigin]
    ) -> Bool:
        """Devuelve un slot al pool en O(1); `False` si no le pertenece."""
        var offset = Int(ptr) - Int(self._base)
        if offset < 0 or offset % self._stride != 0:
            return False
        var index = offset // self._stride
        if index >= self._num_slots:
            return False
        if self._top >= self._num_slots:
            return False
        self._free[self._top] = Int16(index)
        self._top += 1
        return True

    def release_buffer[dtype: DType, space: MemorySpace](
        mut self, buf: Buffer[dtype, space]
    ) -> Bool:
        """Devuelve al pool el slot subyacente a un `Buffer`."""
        return self.release(buf.unsafe_ptr().unsafe_bitcast[UInt8]())

    def reset(mut self):
        """Restablece todos los slots como libres."""
        self._top = self._num_slots
        for i in range(self._num_slots):
            self._free[i] = Int16(self._num_slots - 1 - i)

    def prefault(mut self):
        """Toca el primer byte de cada slot para eliminar page faults en caliente."""
        for i in range(self._num_slots):
            self._base.unsafe_store(i * self._stride, UInt8(0))
