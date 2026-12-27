"""Evento de sincronización entre streams y dispositivos.

`Event` admite dos respaldos:

- **Inline** (`_flag_addr == 0`): bandera booleana local, sin memoria externa
  (comportamiento histórico de tests/examples).
- **Atómico** (`Event.from_atomic_addr(addr)`): bandera `UInt32` en memoria
  compartida/pinned consultada con `Atomic.load(acquire)` y señalizada con
  `Atomic.store(release)`; es el mecanismo usado por el reactor, el planificador
  (`tux_framework.exec.executor`) y los drivers/irrupciones de aceleradores.
"""

from std.atomic import Atomic, Ordering
from std.memory import MutPointer
from std.origin import MutUnsafeUntrackedOrigin


struct Event(Copyable, Movable, ImplicitlyCopyable):
    """Evento de finalización consultable (inline o atómico externo)."""

    var _ready: Bool
    var _flag_addr: Int

    def __init__(out self, ready: Bool = False, flag_addr: Int = 0):
        self._ready = ready
        self._flag_addr = flag_addr

    @inline(.always)
    def query(self) -> Bool:
        if self._flag_addr != 0:
            var p = MutPointer[UInt32, MutUnsafeUntrackedOrigin](
                unsafe_from_address=self._flag_addr
            )
            return Atomic.load[ordering=Ordering.acquire](p.as_imm()) != UInt32(0)
        return self._ready

    def wait(self) -> None:
        """Compatibilidad síncrona: no bloquea (usar `HalExecutor`/reactor)."""
        _ = self._ready

    def record(mut self) -> None:
        if self._flag_addr != 0:
            var p = MutPointer[UInt32, MutUnsafeUntrackedOrigin](
                unsafe_from_address=self._flag_addr
            )
            Atomic.store[ordering=Ordering.release](p, UInt32(1))
            return
        self._ready = True

    def signal(mut self) -> None:
        self.record()

    @staticmethod
    def completed() -> Event:
        return Event(True, 0)

    @staticmethod
    def pending() -> Event:
        return Event(False, 0)

    @staticmethod
    def from_atomic_addr(flag_addr: Int) -> Event:
        """Evento respaldado por un `UInt32` atómico en `flag_addr`."""
        return Event(False, flag_addr)

    @inline(.always)
    def flag_addr(self) -> Int:
        """Dirección del flag atómico (0 si el evento es inline)."""
        return self._flag_addr

    @inline(.always)
    def is_atomic(self) -> Bool:
        return self._flag_addr != 0
