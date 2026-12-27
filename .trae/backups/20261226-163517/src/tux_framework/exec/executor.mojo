"""Planificador asíncrono determinista de ultra baja latencia (`tux_framework.exec`).

- **Cero asignación dinámica:** `TaskRingBuffer` contiene 64 `TaskSlot` en un
  `Array` fijo alineado a línea de caché (64 B en Linux/otras ISA, 128 B en
  Apple Silicon), con máscaras de 64 bits y selección O(1) vía
  `llvm.cttz.i64`/`llvm.ctpop.i64`.
- **Jerarquía por máscaras:** `active_mask`, `ready_mask`, `cancel_mask` y
  `rt_mask`; las tareas realtime se atienden antes que las best-effort y la
  cancelación cooperativa tiene prioridad sobre la ejecución.
- **Espera adaptativa:** micro-spin con `cpu_relax()` y, si el presupuesto lo
  permite, aparcamiento en `Reactor` (`io_uring`/`epoll`/`kqueue`).
- **Watchdog WCET:** `deadline_cycles` por tarea; al vencer se marca `fault`
  con `wcet_exceeded` (realtime) o `timeout` (normal). Los fallos de dispositivo
  disparan `Runtime.quarantine_device`.
- **Modo `constant_time`:** desactiva la reordenación por prioridad (FIFO
  determinista) y el aparcamiento para preservar `p99-p50 < 1 %`.
- **Confina `__async`/`__await`:** la frontera única es `coro_ops.mojo`
  (marcada `[FRONTERA DE MIGRACIÓN]`); este archivo consume su API sin declarar
  tokens de sintaxis de corrutina. CI (`check_traceability.py`) vigila ambas
  familias (`__async`/`__await`/`Coroutine` y futuro `async`/`await`), la
  frontera y la ausencia de sintaxis mixta; `tools/ci/migrate_async_tokens.py`
  automatiza la migración cuando Structured Async sea estable, sin cambiar este
  planificador ni la API pública.
"""

from std.collections import Array
from std.memory import MutPointer
from std.origin import MutUnsafeUntrackedOrigin
from std.sys.info import CompilationTarget
from std.sys.intrinsics import llvm_intrinsic
from std.time import perf_counter_ns

from contracts.capabilities import CapabilitySet
from contracts.errors import HalError, HalErrorKind
from tux_framework.core.runtime import Runtime
from tux_framework.exec.event import Event
from tux_framework.exec.graph import CommandGraph
from tux_framework.exec.reactor import (
    PARK_SLICE_NS,
    SPIN_BUDGET_CYCLES,
    Reactor,
    ReactorKind,
    cpu_relax,
    read_hw_cycles,
)
from tux_framework.rt.fastclock import TscClock, pin_to_cpu
from tux_framework.rt.policy import RtClass, detect_kernel_rt, plan_cores, select_cpu

comptime MAX_INFLIGHT_TASKS: Int = 64
comptime SLOT_ALIGN: Int = 128 if CompilationTarget.is_macos() else 64
comptime TASK_RING_BYTES: Int = MAX_INFLIGHT_TASKS * SLOT_ALIGN
comptime _SLOT_FLAG_INLINE_PENDING: UInt8 = 1


@inline(.always)
def first_set_bit(mask: UInt64) -> Int:
    """Índice del bit menos significativo activo (`cttz.i64`); `mask != 0`."""
    return Int(
        llvm_intrinsic["llvm.cttz.i64", UInt64, has_side_effect=False](
            mask, True
        )
    )


@inline(.always)
def popcount64(mask: UInt64) -> Int:
    """Número de bits activos de una máscara (`ctpop.i64`, 1 ciclo)."""
    return Int(
        llvm_intrinsic["llvm.ctpop.i64", UInt64, has_side_effect=False](mask)
    )


enum TaskState(Equatable, ImplicitlyCopyable, Writable):
    """Estado de una ranura del anillo de tareas."""

    case free
    case pending
    case ready
    case completed
    case cancelled
    case fault


enum TaskPriority(Equatable, ImplicitlyCopyable, Writable):
    """Prioridad de planificación: tiempo real (prioritaria) o normal."""

    case normal
    case realtime


enum TaskKind(Equatable, ImplicitlyCopyable, Writable):
    """Operación que ejecuta una ranura."""

    case none
    case event_wait
    case graph_replay
    case noop


enum TaskResult(Equatable, ImplicitlyCopyable, Writable):
    """Código de resultado tipado de una tarea."""

    case ok
    case timeout
    case wcet_exceeded
    case device_fault
    case kat_failed
    case invalid_argument
    case not_found
    case not_supported
    case out_of_memory
    case plugin_load_failed
    case cancelled
    case error


def _result_from_error(kind: HalErrorKind) -> TaskResult:
    match kind:
        case .not_found:
            return TaskResult.not_found
        case .not_supported:
            return TaskResult.not_supported
        case .out_of_memory:
            return TaskResult.out_of_memory
        case .invalid_argument:
            return TaskResult.invalid_argument
        case .device_fault:
            return TaskResult.device_fault
        case .kat_failed:
            return TaskResult.kat_failed
        case .wcet_exceeded:
            return TaskResult.wcet_exceeded
        case .timeout:
            return TaskResult.timeout
        case .plugin_load_failed:
            return TaskResult.plugin_load_failed


def _error_kind_from_result(result: TaskResult) -> HalErrorKind:
    match result:
        case .ok:
            return HalErrorKind.invalid_argument
        case .timeout:
            return HalErrorKind.timeout
        case .wcet_exceeded:
            return HalErrorKind.wcet_exceeded
        case .device_fault:
            return HalErrorKind.device_fault
        case .kat_failed:
            return HalErrorKind.kat_failed
        case .invalid_argument:
            return HalErrorKind.invalid_argument
        case .not_found:
            return HalErrorKind.not_found
        case .not_supported:
            return HalErrorKind.not_supported
        case .out_of_memory:
            return HalErrorKind.out_of_memory
        case .plugin_load_failed:
            return HalErrorKind.plugin_load_failed
        case .cancelled:
            return HalErrorKind.timeout
        case .error:
            return HalErrorKind.device_fault


@fieldwise_init
@align(SLOT_ALIGN)
struct TaskSlot(Copyable, Movable, ImplicitlyCopyable):
    """Ranura de 64/128 B: estado de la tarea, watchdog y lecho de datos."""

    var device_id: Int32
    var state: TaskState
    var priority: TaskPriority
    var kind: TaskKind
    var flags: UInt8
    var start_cycles: UInt64
    var deadline_cycles: UInt64
    var event_ptr: Int
    var coro_frame: Int
    var aux: UInt64
    var result: Int64
    var result_code: TaskResult


def _free_slot() -> TaskSlot:
    return TaskSlot(
        device_id=Int32(-1),
        state=TaskState.free,
        priority=TaskPriority.normal,
        kind=TaskKind.none,
        flags=UInt8(0),
        start_cycles=UInt64(0),
        deadline_cycles=UInt64(0),
        event_ptr=0,
        coro_frame=0,
        aux=UInt64(0),
        result=Int64(0),
        result_code=TaskResult.ok,
    )


@align(SLOT_ALIGN)
struct TaskRingBuffer(Copyable, Movable):
    """Anillo intrusivo fijo de `MAX_INFLIGHT_TASKS` ranuras alineadas."""

    var slots: Array[TaskSlot, MAX_INFLIGHT_TASKS]

    def __init__(out self):
        self.slots = Array[TaskSlot, MAX_INFLIGHT_TASKS](fill=_free_slot())


trait Executor:
    """Contrato del planificador determinista de tux_framework."""

    def submit_event_wait(
        mut self,
        ev: Event,
        device_id: Int32,
        budget_ns: UInt32,
        realtime: Bool,
    ) -> Int:
        ...

    def submit_graph_replay(
        mut self,
        graph: MutPointer[CommandGraph, MutUnsafeUntrackedOrigin],
        gate: Event,
        device_id: Int32,
        budget_ns: UInt32,
        realtime: Bool,
    ) -> Int:
        ...

    def poll_once(mut self, mut rt: Runtime) -> Int:
        ...

    def pending_count(self) -> Int:
        ...

    def cancel_slot(mut self, slot: Int) -> Bool:
        ...


@fieldwise_init
struct HalExecutor(Executor, Movable):
    """Planificador determinista con anillo fijo, watchdog y reactor nativo."""

    var slots: TaskRingBuffer
    var reactor: Reactor
    var clock: TscClock
    var active_mask: UInt64
    var ready_mask: UInt64
    var cancel_mask: UInt64
    var rt_mask: UInt64
    var constant_time: Bool
    var faults: UInt32
    var realtime_cpu: Int
    var numa_node: Int

    @staticmethod
    def create(rt: Runtime) -> HalExecutor:
        """Crea el ejecutor con capacidades del runtime, reloj y reactor.

        Con `CapabilitySet.HYBRID_CORES` calcula el núcleo de alto rendimiento
        reservado a tiempo real (política `tux_framework.rt.policy`) y fija la
        afinidad del hilo en Linux; en macOS la afinidad no existe y se
        degrada de forma segura. `numa_node` registra la localidad del nodo
        CPU para staging/descriptores.
        """
        var dev = rt.graph.first_cpu()
        var caps = dev.caps
        var rt_cpu = -1
        if caps.has(CapabilitySet.HYBRID_CORES):
            var info = detect_kernel_rt()
            var plan = plan_cores(info)
            rt_cpu = Int(select_cpu(plan, RtClass.control_cycle))
            comptime if not CompilationTarget.is_macos():
                if rt_cpu >= 0:
                    try:
                        pin_to_cpu(rt_cpu)
                    except HalError:
                        rt_cpu = -1
        return HalExecutor(
            slots=TaskRingBuffer(),
            reactor=Reactor.create(caps),
            clock=TscClock.calibrate(200_000),
            active_mask=UInt64(0),
            ready_mask=UInt64(0),
            cancel_mask=UInt64(0),
            rt_mask=UInt64(0),
            constant_time=False,
            faults=UInt32(0),
            realtime_cpu=rt_cpu,
            numa_node=Int(dev.numa_node),
        )

    # ------------------------------------------------------------------
    # Configuración y consulta
    # ------------------------------------------------------------------
    def set_constant_time(mut self, enabled: Bool):
        """Activa/desactiva el modo determinista FIFO sin aparcamiento."""
        self.constant_time = enabled

    def constant_time_enabled(self) -> Bool:
        return self.constant_time

    def reactor_kind(self) -> ReactorKind:
        return self.reactor.kind

    def realtime_cpu_hint(self) -> Int:
        """Núcleo P reservado a tareas realtime (`NO_CPU` si no aplica)."""
        return self.realtime_cpu

    def numa_node_hint(self) -> Int:
        """Nodo NUMA del dispositivo CPU principal (localidad de staging)."""
        return self.numa_node

    def device_numa_node(self, rt: Runtime, device_id: Int32) -> Int:
        """Nodo NUMA del dispositivo `device_id` (o del nodo CPU por defecto)."""
        for i in range(rt.graph.len()):
            var dev = rt.graph.get(i)
            if dev.id == UInt32(device_id):
                return Int(dev.numa_node)
        return self.numa_node

    def active_count(self) -> Int:
        return popcount64(self.active_mask)

    def pending_count(self) -> Int:
        return self.active_count()

    def ready_count(self) -> Int:
        return popcount64(self.ready_mask | self.cancel_mask)

    def state_of(self, slot: Int) -> TaskState:
        if slot < 0 or slot >= MAX_INFLIGHT_TASKS:
            return TaskState.free
        return self.slots.slots[slot].state

    def result_of(self, slot: Int) -> Int64:
        if slot < 0 or slot >= MAX_INFLIGHT_TASKS:
            return Int64(0)
        return self.slots.slots[slot].result

    def result_code_of(self, slot: Int) -> TaskResult:
        if slot < 0 or slot >= MAX_INFLIGHT_TASKS:
            return TaskResult.invalid_argument
        return self.slots.slots[slot].result_code

    def is_ready(self, slot: Int) -> Bool:
        var st = self.state_of(slot)
        return (
            st == TaskState.completed
            or st == TaskState.cancelled
            or st == TaskState.fault
        )

    def _deadline_cycles(self, budget_ns: UInt32) -> UInt64:
        if budget_ns == 0:
            return UInt64(0)
        return self.clock.ns_to_cycles(UInt64(budget_ns))

    def _alloc_slot(
        mut self,
        device_id: Int32,
        budget_ns: UInt32,
        realtime: Bool,
        kind: TaskKind,
    ) -> Int:
        var free = ~self.active_mask
        if free == UInt64(0):
            return -1
        var idx = first_set_bit(free)
        var bit = UInt64(1) << UInt64(idx)
        var start = read_hw_cycles()
        var budget_cycles = self._deadline_cycles(budget_ns)
        var deadline = UInt64(0)
        if budget_cycles != UInt64(0):
            deadline = start + budget_cycles
        self.slots.slots[idx] = TaskSlot(
            device_id=device_id,
            state=TaskState.pending,
            priority=TaskPriority.realtime if realtime else TaskPriority.normal,
            kind=kind,
            flags=UInt8(0),
            start_cycles=start,
            deadline_cycles=deadline,
            event_ptr=0,
            coro_frame=0,
            aux=UInt64(0),
            result=Int64(0),
            result_code=TaskResult.ok,
        )
        self.active_mask |= bit
        if realtime:
            self.rt_mask |= bit
        else:
            self.rt_mask &= ~bit
        return idx

    # ------------------------------------------------------------------
    # Envío de tareas
    # ------------------------------------------------------------------
    def submit_event_wait(
        mut self,
        ev: Event,
        device_id: Int32,
        budget_ns: UInt32,
        realtime: Bool,
    ) -> Int:
        """Encola la espera de un evento (atómico o inline ya completado)."""
        var idx = self._alloc_slot(
            device_id, budget_ns, realtime, TaskKind.event_wait
        )
        if idx < 0:
            return -1
        var slot = self.slots.slots[idx]
        slot.event_ptr = ev.flag_addr()
        if ev.query():
            slot.state = TaskState.ready
            self.ready_mask |= UInt64(1) << UInt64(idx)
        elif ev.flag_addr() == 0:
            slot.flags |= _SLOT_FLAG_INLINE_PENDING
        self.slots.slots[idx] = slot
        return idx

    def submit_graph_replay(
        mut self,
        graph: MutPointer[CommandGraph, MutUnsafeUntrackedOrigin],
        gate: Event,
        device_id: Int32,
        budget_ns: UInt32,
        realtime: Bool,
    ) -> Int:
        """Encola la reproducción de un grafo (opcionalmente tras `gate`)."""
        var idx = self._alloc_slot(
            device_id, budget_ns, realtime, TaskKind.graph_replay
        )
        if idx < 0:
            return -1
        var slot = self.slots.slots[idx]
        slot.coro_frame = Int(graph)
        slot.event_ptr = gate.flag_addr()
        if gate.query():
            slot.state = TaskState.ready
            self.ready_mask |= UInt64(1) << UInt64(idx)
        elif gate.flag_addr() == 0:
            slot.flags |= _SLOT_FLAG_INLINE_PENDING
        self.slots.slots[idx] = slot
        return idx

    def submit_noop(
        mut self, device_id: Int32 = -1, budget_ns: UInt32 = 0
    ) -> Int:
        """Encola una tarea vacía ya lista (útil para benchmarks y tests)."""
        var idx = self._alloc_slot(
            device_id, budget_ns, False, TaskKind.noop
        )
        if idx < 0:
            return -1
        var slot = self.slots.slots[idx]
        slot.state = TaskState.ready
        self.slots.slots[idx] = slot
        self.ready_mask |= UInt64(1) << UInt64(idx)
        return idx

    def cancel_slot(mut self, slot: Int) -> Bool:
        """Solicita cancelación cooperativa de una tarea activa."""
        if slot < 0 or slot >= MAX_INFLIGHT_TASKS:
            return False
        var bit = UInt64(1) << UInt64(slot)
        if (self.active_mask & bit) == UInt64(0):
            return False
        var st = self.slots.slots[slot].state
        if (
            st == TaskState.completed
            or st == TaskState.cancelled
            or st == TaskState.fault
        ):
            return False
        self.cancel_mask |= bit
        return True

    def reap(mut self, slot: Int) -> Bool:
        """Libera la ranura si la tarea terminó (completed/cancelled/fault)."""
        if slot < 0 or slot >= MAX_INFLIGHT_TASKS:
            return False
        var bit = UInt64(1) << UInt64(slot)
        if (self.active_mask & bit) == UInt64(0):
            return False
        var st = self.slots.slots[slot].state
        if (
            st != TaskState.completed
            and st != TaskState.cancelled
            and st != TaskState.fault
        ):
            return False
        self.slots.slots[slot] = _free_slot()
        self.active_mask &= ~bit
        self.ready_mask &= ~bit
        self.cancel_mask &= ~bit
        self.rt_mask &= ~bit
        return True

    def shutdown(mut self) -> Int:
        """Cancela cooperativamente todas las tareas no terminales."""
        var count = 0
        var m = self.active_mask
        while m != UInt64(0):
            var s = first_set_bit(m)
            m &= m - UInt64(1)
            var st = self.slots.slots[s].state
            if (
                st == TaskState.completed
                or st == TaskState.cancelled
                or st == TaskState.fault
            ):
                continue
            self.cancel_mask |= UInt64(1) << UInt64(s)
            count += 1
        self.reactor.notify()
        return count

    # ------------------------------------------------------------------
    # Planificación y ejecución
    # ------------------------------------------------------------------
    def _refresh(mut self):
        """Actualiza `ready_mask` para eventos, gates y vencimientos WCET."""
        var now = read_hw_cycles()
        var m = self.active_mask
        while m != UInt64(0):
            var s = first_set_bit(m)
            m &= m - UInt64(1)
            var slot = self.slots.slots[s]
            if (
                slot.state == TaskState.completed
                or slot.state == TaskState.cancelled
                or slot.state == TaskState.fault
                or slot.state == TaskState.free
            ):
                continue
            var bit = UInt64(1) << UInt64(s)
            if slot.state == TaskState.pending:
                var signaled = False
                if slot.event_ptr != 0:
                    signaled = Event.from_atomic_addr(slot.event_ptr).query()
                elif (slot.flags & _SLOT_FLAG_INLINE_PENDING) == UInt8(0):
                    signaled = True
                if signaled:
                    slot.state = TaskState.ready
                    self.ready_mask |= bit
                    self.slots.slots[s] = slot
            if (
                slot.deadline_cycles != UInt64(0)
                and slot.state != TaskState.completed
                and slot.state != TaskState.cancelled
                and slot.state != TaskState.fault
                and now > slot.deadline_cycles
            ):
                slot.state = TaskState.fault
                if slot.priority == TaskPriority.realtime:
                    slot.result_code = TaskResult.wcet_exceeded
                else:
                    slot.result_code = TaskResult.timeout
                self.faults += UInt32(1)
                self.ready_mask |= bit
                self.slots.slots[s] = slot

    def poll_once(mut self, mut rt: Runtime) -> Int:
        """Ejecuta/retira una ranura lista en O(1); -1 si no hay trabajo."""
        self._refresh()
        var candidate: UInt64
        if self.constant_time:
            candidate = UInt64(0)
        else:
            candidate = (self.ready_mask | self.cancel_mask) & self.rt_mask
        if candidate == UInt64(0):
            candidate = self.ready_mask | self.cancel_mask
        if candidate == UInt64(0):
            return -1
        var slot_idx = first_set_bit(candidate)
        self._execute_slot(slot_idx, rt)
        return slot_idx

    def poll_all(mut self, mut rt: Runtime) -> Int:
        """Ejecuta todas las ranuras listas actuales; devuelve cuántas."""
        var count = 0
        while self.poll_once(rt) >= 0:
            count += 1
        return count

    def _execute_slot(mut self, slot_idx: Int, mut rt: Runtime):
        var slot = self.slots.slots[slot_idx]
        var bit = UInt64(1) << UInt64(slot_idx)
        if (self.cancel_mask & bit) != UInt64(0):
            slot.state = TaskState.cancelled
            slot.result_code = TaskResult.cancelled
            self.ready_mask &= ~bit
            self.cancel_mask &= ~bit
            self.slots.slots[slot_idx] = slot
            return
        if slot.state == TaskState.fault:
            self.ready_mask &= ~bit
            if slot.device_id >= 0:
                _ = rt.quarantine_device(UInt32(slot.device_id))
            self.slots.slots[slot_idx] = slot
            return
        if slot.kind == TaskKind.event_wait:
            if slot.state == TaskState.ready:
                slot.state = TaskState.completed
                slot.result = Int64(1)
                slot.result_code = TaskResult.ok
            self.ready_mask &= ~bit
        elif slot.kind == TaskKind.graph_replay:
            if slot.state == TaskState.ready:
                var graph = MutPointer[CommandGraph, MutUnsafeUntrackedOrigin](
                    unsafe_from_address=slot.coro_frame
                )
                try:
                    var nodes = graph[].replay(rt)
                    slot.result = Int64(nodes)
                    slot.state = TaskState.completed
                    slot.result_code = TaskResult.ok
                except HalError as err:
                    slot.state = TaskState.fault
                    slot.result_code = _result_from_error(err.kind)
                    self.faults += UInt32(1)
                    if slot.device_id >= 0:
                        _ = rt.quarantine_device(UInt32(slot.device_id))
            self.ready_mask &= ~bit
        elif slot.kind == TaskKind.noop:
            slot.state = TaskState.completed
            slot.result = Int64(0)
            slot.result_code = TaskResult.ok
            self.ready_mask &= ~bit
        self.slots.slots[slot_idx] = slot

    def wait_slot(
        mut self,
        slot: Int,
        mut rt: Runtime,
        timeout_ns: UInt64 = 0,
    ) raises HalError -> Int64:
        """Espera a que `slot` termine con spin-then-park y devuelve su resultado."""
        if slot < 0 or slot >= MAX_INFLIGHT_TASKS:
            raise HalError(
                kind=HalErrorKind.invalid_argument,
                detail="slot fuera de rango",
                device=-1,
            )
        var bit = UInt64(1) << UInt64(slot)
        if (self.active_mask & bit) == UInt64(0):
            raise HalError(
                kind=HalErrorKind.invalid_argument,
                detail="slot inactivo",
                device=-1,
            )
        var start_ns = UInt64(Int(perf_counter_ns()))
        var spin_start = read_hw_cycles()
        var parked = False
        while True:
            var st = self.slots.slots[slot].state
            if st == TaskState.completed:
                return self.slots.slots[slot].result
            if st == TaskState.cancelled:
                raise HalError(
                    kind=HalErrorKind.timeout,
                    detail="tarea cancelada",
                    device=self.slots.slots[slot].device_id,
                )
            if st == TaskState.fault:
                var res_code = self.slots.slots[slot].result_code
                raise HalError(
                    kind=_error_kind_from_result(res_code),
                    detail=String("tarea en fallo: ") + String(res_code),
                    device=self.slots.slots[slot].device_id,
                )
            _ = self.poll_once(rt)
            # Releer tras ejecutar una ranura lista.
            st = self.slots.slots[slot].state
            if st == TaskState.completed:
                return self.slots.slots[slot].result
            if st == TaskState.fault:
                var res_code2 = self.slots.slots[slot].result_code
                raise HalError(
                    kind=_error_kind_from_result(res_code2),
                    detail=String("tarea en fallo: ") + String(res_code2),
                    device=self.slots.slots[slot].device_id,
                )
            if st == TaskState.cancelled:
                raise HalError(
                    kind=HalErrorKind.timeout,
                    detail="tarea cancelada",
                    device=self.slots.slots[slot].device_id,
                )
            var now_ns = UInt64(Int(perf_counter_ns()))
            if timeout_ns > 0 and now_ns - start_ns >= timeout_ns:
                raise HalError(
                    kind=HalErrorKind.timeout,
                    detail="timeout esperando tarea",
                    device=self.slots.slots[slot].device_id,
                )
            var cyc = read_hw_cycles()
            if not parked and cyc - spin_start < SPIN_BUDGET_CYCLES:
                cpu_relax()
                continue
            parked = True
            if self.constant_time:
                cpu_relax()
                continue
            var slice_ns = PARK_SLICE_NS
            if timeout_ns > 0:
                var remain = timeout_ns - (now_ns - start_ns)
                if remain < slice_ns:
                    slice_ns = remain
            if slice_ns > 0:
                self.reactor.park_ns(slice_ns)


def replay_graph_exec(
    mut graph: CommandGraph,
    mut rt: Runtime,
    mut exec: HalExecutor,
    budget_ns: UInt32 = 0,
    realtime: Bool = False,
    timeout_ns: UInt64 = 0,
) raises HalError -> Int:
    """Reproduce `graph` a través de `HalExecutor` (watchdog y reactor)."""
    var ptr = MutPointer(to=graph).unsafe_origin_cast[
        MutUnsafeUntrackedOrigin
    ]()
    var slot = exec.submit_graph_replay(
        ptr, Event.completed(), Int32(-1), budget_ns, realtime
    )
    if slot < 0:
        raise HalError(
            kind=HalErrorKind.out_of_memory,
            detail="anillo de tareas lleno (64)",
            device=-1,
        )
    var nodes = Int(exec.wait_slot(slot, rt, timeout_ns))
    _ = exec.reap(slot)
    return nodes
