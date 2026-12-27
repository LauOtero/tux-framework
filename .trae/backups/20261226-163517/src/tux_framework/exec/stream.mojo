"""Stream lógico de ejecución y captura de grafos.

Incluye la ruta síncrona histórica (`enqueue_graph`/`submit_graph`) y la ruta
asíncrona sobre `HalExecutor` (`submit_graph_async`/`wait_graph_async`) que
permite solapar grafos en el anillo determinista (DMA/Cómputo/CRC) y devuelve
`Task[Int]` al completar.
"""

from std.memory import MutPointer
from std.origin import MutUnsafeUntrackedOrigin

from contracts.errors import HalError, HalErrorKind
from tux_framework.core.runtime import Runtime
from tux_framework.exec.event import Event
from tux_framework.exec.executor import HalExecutor
from tux_framework.exec.graph import CommandGraph
from tux_framework.exec.task import Task


struct Stream(Copyable, Movable, ImplicitlyCopyable):
    var device_id: Int32
    var pending: Int

    def __init__(out self, device_id: Int32 = -1):
        self.device_id = device_id
        self.pending = 0

    def enqueue_event(mut self) -> Event:
        self.pending += 1
        return Event.completed()

    def wait(self, ev: Event) -> None:
        _ = ev

    def synchronize(mut self) -> None:
        self.pending = 0

    def capture(mut self) -> CommandGraph:
        """Crea un grafo vacío asociado a este stream."""
        return CommandGraph(self.device_id)

    def enqueue_graph(
        mut self, mut graph: CommandGraph, rt: Runtime
    ) raises HalError -> Event:
        """Reproduce `graph` de forma síncrona y devuelve un evento completado."""
        self.pending += 1
        _ = graph.replay(rt)
        return Event.completed()

    def submit_graph(
        mut self, mut graph: CommandGraph, rt: Runtime
    ) raises HalError -> Task[Int]:
        """Reproduce `graph` y devuelve una tarea completada con el nº de nodos."""
        self.pending += 1
        var done = graph.replay(rt)
        return Task.completed(done)

    def cancel(mut self) -> Bool:
        """Descarta operaciones pendientes del stream (estado consistente)."""
        guard self.pending > 0 else:
            return False
        self.pending = 0
        return True

    def submit_graph_async(
        mut self,
        mut graph: CommandGraph,
        mut exec: HalExecutor,
        budget_ns: UInt32 = 0,
        realtime: Bool = false,
    ) raises HalError -> Int:
        """Encola `graph` en `HalExecutor` y devuelve el índice de ranura.

        El llamador debe mantener `graph` vivo hasta `wait_graph_async`.
        """
        var ptr = MutPointer(to=graph).unsafe_origin_cast[
            MutUnsafeUntrackedOrigin
        ]()
        var slot = exec.submit_graph_replay(
            ptr, Event.completed(), self.device_id, budget_ns, realtime
        )
        guard slot >= 0 else:
            raise HalError(
                kind=HalErrorKind.out_of_memory,
                detail="anillo de tareas lleno (64)",
                device=self.device_id,
            )
        self.pending += 1
        return slot

    def wait_graph_async(
        mut self,
        slot: Int,
        mut rt: Runtime,
        mut exec: HalExecutor,
        timeout_ns: UInt64 = 0,
    ) raises HalError -> Task[Int]:
        """Espera la ranura encolada por `submit_graph_async` y la libera."""
        var nodes = Int(exec.wait_slot(slot, rt, timeout_ns))
        _ = exec.reap(slot)
        if self.pending > 0:
            self.pending -= 1
        return Task.completed(nodes)
