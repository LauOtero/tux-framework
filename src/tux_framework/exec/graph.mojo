"""Grafo de comandos ejecutable sin malloc (Fase IV-B).

`CommandGraph` almacena hasta `MAX_GRAPH_NODES` nodos en un `Array` fijo y los
reproduce de forma determinista en orden FIFO. Los slots de dispatch se
resuelven una sola vez (`prepare`) y `replay` los reutiliza sin revalidar
capacidades ni consultar el sistema.
"""

from std.collections import Array
from std.memory import ImmPointer, MutPointer
from std.origin import MutUntrackedOrigin

from contracts.config import Config
from contracts.domain import BackendId
from contracts.errors import HalError, HalErrorKind
from tux_framework.core.runtime import Runtime
from tux_framework.dispatch.table import DispatchSlot, OpId, Tier

import tux_framework.backend.cpu_simd as cpu_simd

comptime MAX_GRAPH_NODES = 32


@fieldwise_init
struct CommandNode(Copyable, Movable, ImplicitlyCopyable):
    """Nodo de comando con direcciones de memoria y parámetro escalar."""

    var op: OpId
    var src_addr: UInt64
    var dst_addr: UInt64
    var count: Int
    var scalar_arg: Float32


def _default_node() -> CommandNode:
    return CommandNode(OpId.generic, 0, 0, 0, 0.0)


def _default_slot() -> DispatchSlot:
    return DispatchSlot(
        OpId.generic, Tier.software, BackendId.software, 0, 0, False
    )


@inline(.always)
def _f32_ptr(addr: UInt64) -> MutPointer[Float32, MutUntrackedOrigin]:
    return MutPointer[Float32, MutUntrackedOrigin](
        unsafe_from_address=Int(addr)
    )


@inline(.always)
def _u8_ptr(addr: UInt64) -> MutPointer[UInt8, MutUntrackedOrigin]:
    return MutPointer[UInt8, MutUntrackedOrigin](unsafe_from_address=Int(addr))


struct CommandGraph(Movable):
    """Secuencia grabada de nodos con despacho pre-resuelto y replay FIFO."""

    var device_id: Int32
    var _nodes: Array[CommandNode, MAX_GRAPH_NODES]
    var _slots: Array[DispatchSlot, MAX_GRAPH_NODES]
    var _len: Int
    var _prepared: Bool

    def __init__(out self, device_id: Int32 = -1):
        self.device_id = device_id
        self._nodes = Array[CommandNode, MAX_GRAPH_NODES](fill=_default_node())
        self._slots = Array[DispatchSlot, MAX_GRAPH_NODES](
            fill=_default_slot()
        )
        self._len = 0
        self._prepared = False

    def record(mut self, node: CommandNode) raises HalError:
        """Añade un nodo al final del grafo (capacidad fija de 32)."""
        guard node.count >= 0 else:
            raise HalError(
                kind=HalErrorKind.invalid_argument,
                detail="count negativo en nodo de grafo",
                device=self.device_id,
            )
        guard self._len < MAX_GRAPH_NODES else:
            raise HalError(
                kind=HalErrorKind.out_of_memory,
                detail="grafo lleno (32 nodos)",
                device=self.device_id,
            )
        self._nodes[self._len] = node
        self._len += 1
        self._prepared = False

    def count(self) -> Int:
        return self._len

    def node(self, index: Int) raises HalError -> CommandNode:
        guard index >= 0 and index < self._len else:
            raise HalError(
                kind=HalErrorKind.invalid_argument,
                detail="índice de nodo fuera de rango",
                device=self.device_id,
            )
        return self._nodes[index]

    def is_prepared(self) -> Bool:
        return self._prepared

    def prepare(mut self, rt: Runtime):
        """Resuelve los slots de dispatch una sola vez (sin asignaciones)."""
        if self._prepared:
            return
        for i in range(self._len):
            self._slots[i] = rt.table.resolve_with_config(
                self._nodes[i].op, self._nodes[i].count, Config.auto()
            )
        self._prepared = True

    def cancel(mut self) -> Bool:
        """Descarta los nodos pendientes; deja el grafo reutilizable."""
        if self._len == 0:
            return False
        self._len = 0
        self._prepared = False
        return True

    def _execute_node(self, rt: Runtime, slot: DispatchSlot, n: CommandNode) raises HalError:
        if n.count == 0:
            return
        match n.op:
            case .map_f32:
                guard n.src_addr != 0 and n.dst_addr != 0 else:
                    raise HalError(
                        kind=HalErrorKind.invalid_argument,
                        detail="map_f32 requiere src_addr y dst_addr",
                        device=self.device_id,
                    )
                # El replay del grafo es determinista en CPU: el offload GPU se
                # delega en `tux_framework_gpu` (el componente Mojo no importa MAX).
                var src = _f32_ptr(n.src_addr)
                var dst = _f32_ptr(n.dst_addr)
                cpu_simd.scale_f32(src, dst, n.count, n.scalar_arg)
            case .reduce_f32:
                guard n.src_addr != 0 and n.dst_addr != 0 else:
                    raise HalError(
                        kind=HalErrorKind.invalid_argument,
                        detail="reduce_f32 requiere src_addr y dst_addr",
                        device=self.device_id,
                    )
                var src = _f32_ptr(n.src_addr)
                var total = cpu_simd.sum_f32(src, n.count)
                _f32_ptr(n.dst_addr).unsafe_store(0, total)
            case .crc32c:
                guard n.src_addr != 0 and n.dst_addr != 0 else:
                    raise HalError(
                        kind=HalErrorKind.invalid_argument,
                        detail="crc32c requiere src_addr y dst_addr",
                        device=self.device_id,
                    )
                var data = _u8_ptr(n.src_addr)
                var crc = cpu_simd.crc32c(data, n.count)
                var out = MutPointer[UInt32, MutUntrackedOrigin](
                    unsafe_from_address=Int(n.dst_addr)
                )
                out.unsafe_store(0, crc)
            case .crc:
                guard n.src_addr != 0 and n.dst_addr != 0 else:
                    raise HalError(
                        kind=HalErrorKind.invalid_argument,
                        detail="crc requiere src_addr y dst_addr",
                        device=self.device_id,
                    )
                var data = _u8_ptr(n.src_addr)
                var crc = cpu_simd.crc32c(data, n.count)
                var out = MutPointer[UInt32, MutUntrackedOrigin](
                    unsafe_from_address=Int(n.dst_addr)
                )
                out.unsafe_store(0, crc)
            case .infer:
                raise HalError(
                    kind=HalErrorKind.not_supported,
                    detail="OpId.infer no se ejecuta en CommandGraph",
                    device=self.device_id,
                )
            case .generic:
                # `generic` se comporta como mapa Float32 con parámetro escalar.
                guard n.src_addr != 0 and n.dst_addr != 0 else:
                    raise HalError(
                        kind=HalErrorKind.invalid_argument,
                        detail="generic requiere src_addr y dst_addr",
                        device=self.device_id,
                    )
                var src = _f32_ptr(n.src_addr)
                var dst = _f32_ptr(n.dst_addr)
                cpu_simd.scale_f32(src, dst, n.count, n.scalar_arg)

    def replay(mut self, rt: Runtime) raises HalError -> Int:
        """Reproduce el grafo en orden FIFO sobre los slots pre-resueltos."""
        self.prepare(rt)
        for i in range(self._len):
            self._execute_node(rt, self._slots[i], self._nodes[i])
        return self._len
