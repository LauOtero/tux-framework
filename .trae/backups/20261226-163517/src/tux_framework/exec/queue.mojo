"""Primitivas de concurrencia lock-free y seqlock (`tux_framework.exec`).

Todas operan sobre memoria provista por el llamador (tipicamente
`ArenaAllocator`), sin asignación dinámica ni syscalls en el camino caliente.
La memoria se interpreta como palabras `UInt64` con `Atomic.load/store` y
`compare_exchange` (ordering acquire/release/relaxed).

- `MpmcQueue`: cola MPMC acotada (algoritmo de Vyukov, celdas con secuencia);
  el anillo SPSC del framework es `tux_framework.ipc.shm_channel` (no se duplica).
- `SeqLock`: seqlock de escritor único y lectores optimistas.
- `SnapshotAB`: doble búfer A/B publicado con seqlock para recarga en caliente.
"""

from std.atomic import Atomic, Ordering
from std.collections.optional import Optional
from std.memory import ImmPointer, MutPointer
from std.origin import MutUntrackedOrigin

from contracts.errors import HalError, HalErrorKind


@inline(.always)
def _is_pow2(v: Int) -> Bool:
    return v > 0 and (v & (v - 1)) == 0


# ---------------------------------------------------------------------------
# Cola MPMC acotada (Vyukov, sin locks)
# ---------------------------------------------------------------------------
@fieldwise_init
struct MpmcQueue(Copyable, Movable):
    """Cola MPMC sin locks sobre `[head, tail, (seq, data)*capacity]`."""

    var base: MutPointer[UInt64, MutUntrackedOrigin]
    var capacity: Int
    var mask: Int

    @staticmethod
    def init_memory(region: MutPointer[UInt64, _], capacity: Int) raises HalError -> MpmcQueue:
        guard _is_pow2(capacity) else:
            raise HalError(
                kind=HalErrorKind.invalid_argument,
                detail="capacidad MPMC debe ser potencia de 2",
                device=-1,
            )
        var base = region.unsafe_origin_cast[MutUntrackedOrigin]()
        base.unsafe_store(0, UInt64(0))
        base.unsafe_store(1, UInt64(0))
        for i in range(capacity):
            base.unsafe_store(2 + i * 2, UInt64(i))
            base.unsafe_store(3 + i * 2, UInt64(0))
        return MpmcQueue(base, capacity, capacity - 1)

    def capacity_elems(self) -> Int:
        return self.capacity

    def push(mut self, value: UInt64) -> Bool:
        while True:
            var tail = Atomic.load[ordering=Ordering.relaxed](
                self.base.unsafe_offset(1).as_imm()
            )
            var idx = Int(tail & UInt64(self.mask))
            var seq_ptr = self.base.unsafe_offset(2 + idx * 2)
            var seq = Atomic.load[ordering=Ordering.acquire](seq_ptr.as_imm())
            if seq == tail:
                var expected = tail
                if Atomic.compare_exchange[
                    success_ordering=Ordering.relaxed,
                    failure_ordering=Ordering.relaxed,
                ](
                    self.base.unsafe_offset(1),
                    expected,
                    tail + UInt64(1),
                ):
                    self.base.unsafe_store(3 + idx * 2, value)
                    Atomic.store[ordering=Ordering.release](
                        seq_ptr, tail + UInt64(1)
                    )
                    return True
            elif seq < tail:
                return False

    def pop(mut self) -> Optional[UInt64]:
        while True:
            var head = Atomic.load[ordering=Ordering.relaxed](self.base.as_imm())
            var idx = Int(head & UInt64(self.mask))
            var seq_ptr = self.base.unsafe_offset(2 + idx * 2)
            var seq = Atomic.load[ordering=Ordering.acquire](seq_ptr.as_imm())
            var want = head + UInt64(1)
            if seq == want:
                var expected = head
                if Atomic.compare_exchange[
                    success_ordering=Ordering.relaxed,
                    failure_ordering=Ordering.relaxed,
                ](self.base, expected, head + UInt64(1)):
                    var value = self.base.unsafe_load(3 + idx * 2)
                    Atomic.store[ordering=Ordering.release](
                        seq_ptr, head + UInt64(self.capacity)
                    )
                    return Optional[UInt64](value)
            elif seq < want:
                return None


# ---------------------------------------------------------------------------
# Seqlock de escritor único y lectores optimistas
# ---------------------------------------------------------------------------
@fieldwise_init
struct SeqLock(Copyable, Movable):
    """Seqlock de secuencia de 64 bits (par = consistente, impar = escritura)."""

    var seq: MutPointer[UInt64, MutUntrackedOrigin]

    @staticmethod
    def init_memory(region: MutPointer[UInt64, _]) -> SeqLock:
        var base = region.unsafe_origin_cast[MutUntrackedOrigin]()
        base.unsafe_store(0, UInt64(0))
        return SeqLock(base)

    def read_begin(self) -> UInt64:
        """Espera a que no haya escritura activa y devuelve la secuencia."""
        while True:
            var s = Atomic.load[ordering=Ordering.acquire](self.seq.as_imm())
            if (s & UInt64(1)) == 0:
                return s

    def read_retry(self, token: UInt64) -> Bool:
        """True si la secuencia cambió (el lector debe reintentar)."""
        return Atomic.load[ordering=Ordering.acquire](self.seq.as_imm()) != token

    def write_begin(self) -> UInt64:
        """Publica inicio de escritura (secuencia impar); devuelve el token."""
        var s = Atomic.load[ordering=Ordering.relaxed](self.seq.as_imm())
        var odd = s + UInt64(1)
        Atomic.store[ordering=Ordering.release](self.seq, odd)
        return odd

    def write_end(self, token: UInt64):
        """Publica fin de escritura (secuencia par) con release."""
        Atomic.store[ordering=Ordering.release](self.seq, token + UInt64(1))

    def sequence(self) -> UInt64:
        return Atomic.load[ordering=Ordering.acquire](self.seq.as_imm())


# ---------------------------------------------------------------------------
# Snapshot A/B (recarga en caliente sin parar lectores)
# ---------------------------------------------------------------------------
comptime SNAPSHOT_HDR_BYTES: Int = 16


@fieldwise_init
struct SnapshotAB(Copyable, Movable):
    """Doble búfer A/B: cabecera `[seq, active]` + dos búferes contiguos."""

    var base: MutPointer[UInt8, MutUntrackedOrigin]
    var buf_bytes: Int

    @staticmethod
    def init_memory(
        region: MutPointer[UInt8, _], buf_bytes: Int
    ) -> SnapshotAB:
        """Inicializa el snapshot sobre una región `[seq][active][A][B]`.

        `region` debe reservar al menos `SNAPSHOT_HDR_BYTES + 2 * buf_bytes`
        bytes; no se conoce el tamaño de la región y no hay comprobación.
        """
        var base = region.unsafe_origin_cast[MutUntrackedOrigin]()
        for i in range(SNAPSHOT_HDR_BYTES):
            base.unsafe_store(i, UInt8(0))
        return SnapshotAB(base, buf_bytes)

    def _seq_ptr(self) -> MutPointer[UInt64, MutUntrackedOrigin]:
        return self.base.unsafe_bitcast[UInt64]()

    def _active_ptr(self) -> MutPointer[UInt64, MutUntrackedOrigin]:
        return self.base.unsafe_offset(8).unsafe_bitcast[UInt64]()

    def active_index(self) -> Int:
        return Int(
            Atomic.load[ordering=Ordering.acquire](
                self._active_ptr().as_imm()
            )
        )

    def buffer_ptr(self, index: Int) -> ImmPointer[UInt8, MutUntrackedOrigin]:
        guard index == 0 or index == 1 else:
            return self.base.as_imm()
        return self.base.as_imm().unsafe_offset(
            SNAPSHOT_HDR_BYTES + index * self.buf_bytes
        )

    def write(self, data: ImmPointer[UInt8, _], size: Int) raises HalError:
        """Copia `size` bytes al búfer inactivo y lo publica con seqlock."""
        guard size >= 0 and size <= self.buf_bytes else:
            raise HalError(
                kind=HalErrorKind.invalid_argument,
                detail="tamaño supera el búfer del snapshot",
                device=-1,
            )
        var seq_ptr = self._seq_ptr()
        var seq = Atomic.load[ordering=Ordering.relaxed](seq_ptr.as_imm())
        Atomic.store[ordering=Ordering.release](seq_ptr, seq + UInt64(1))
        var cur = Atomic.load[ordering=Ordering.relaxed](
            self._active_ptr().as_imm()
        )
        var next = Int(cur) ^ 1
        var dst = self.base.unsafe_offset(
            SNAPSHOT_HDR_BYTES + next * self.buf_bytes
        )
        var i = 0
        while i + 8 <= size:
            dst.unsafe_store[width=8, alignment=1](
                i, data.unsafe_load[width=8, alignment=1](i)
            )
            i += 8
        while i < size:
            dst.unsafe_store(i, data.unsafe_load(i))
            i += 1
        Atomic.store[ordering=Ordering.release](
            self._active_ptr(), UInt64(next)
        )
        Atomic.store[ordering=Ordering.release](seq_ptr, seq + UInt64(2))

    def read_begin(self) -> UInt64:
        """Secuencia de lectura optimista compatible con `SeqLock`."""
        var seq_ptr = self._seq_ptr()
        while True:
            var s = Atomic.load[ordering=Ordering.acquire](seq_ptr.as_imm())
            if (s & UInt64(1)) == 0:
                return s

    def read_retry(self, token: UInt64) -> Bool:
        return (
            Atomic.load[ordering=Ordering.acquire](self._seq_ptr().as_imm())
            != token
        )
