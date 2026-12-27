"""Primitivas de espera corrutina deterministas (`tux_framework.exec`).

`__async`/`__await` quedan confinados a este módulo y a `executor.mojo`; el
resto del framework usa las fachadas estables (`HalExecutor`, `Stream`,
`Event`, `Task`, `CommandGraph`) o los wrappers síncronos `await_event`,
`await_join` y `await_race`.

Protocolo de espera de 3 etapas (sin jitter ni espera activa prolongada):
1. comprobación instantánea del evento;
2. micro-spin acotado con `cpu_relax()` y presupuesto de ciclos;
3. suspensión cooperativa al reactor del kernel (park por rebanadas).

**Limitaciones del ABI de corrutinas en Mojo 1.3 (verificadas):**
- `__await` superficializa el error de una corrutina `raises` como `Error`
  genérico, lo que impide propagar `HalError` tipado;
- los parámetros y locales struct/`Array` y los escalares `Int32`/`UInt64`
  en una función con `__await` (o que la invoca) no se traducen a LLVM IR.

Por eso las corrutinas `__async` de este módulo aceptan **solo escalares
`Int`/`Bool`** (palabras de eventos vía `event_word`/`event_words` y el
`Reactor` como `Int`), no mutan estado a través de la suspensión ni lanzan:
devuelven un `Int` codificado (índice de éxito o error negativo). Los runners
escalares `run_await_event`/`run_await_join`/`run_await_race` ejecutan las
corrutinas con `__await` y decodifican a `AwaitOutcome` (con `TaskResult`);
las fachadas `await_event`/`await_join`/`await_race` conservan la API estable
con `Event`, `Array[Event, N]` y `MutPointer[Reactor]`, aplican el mismo
protocolo y lanzan `HalError` tipado.

**Preparación para Structured Async estable (Mojo futuro):** este archivo es la
única frontera de corrutinas del framework (`executor.mojo` sólo documenta y
consume la API). La migración es mecánica y está automatizada:
1. Ejecutar `python3 tools/ci/migrate_async_tokens.py --to-stable` (sustituye
   `__async`→`async` y `__await`→`await` sólo en código; respeta docstrings y
   comentarios) y validar con `--check --to-stable`. La operación inversa es
   `--to-unstable` y admite `--dry-run`.
2. Si el ABI estable elimina las actuales limitaciones, las primitivas pueden
   volver a aceptar `Event`/`Array[Event, N]` y propagar `HalError` tipado
   directamente; los runners y las fachadas públicas no cambian y las pruebas
   `test_executor`, `test_async`, `test_executor_jitter` y `bench_async` son el
   contrato de regresión.
3. `tools/ci/check_traceability.py` ya vigila ambas familias de tokens
   (inestables y estables), la frontera única (`[FRONTERA DE MIGRACIÓN]`) y la
   ausencia de sintaxis mixta; al estabilizar se actualizan su allowlist/patrones
   y esta documentación en el mismo cambio.
"""

from std.atomic import Atomic, Ordering
from std.collections import Array
from std.memory import ImmPointer, MutPointer
from std.origin import MutUnsafeUntrackedOrigin

from contracts.errors import HalError, HalErrorKind
from tux_framework.exec.event import Event
from tux_framework.exec.executor import TaskResult
from tux_framework.exec.reactor import (
    PARK_SLICE_NS,
    SPIN_BUDGET_CYCLES,
    Reactor,
    cpu_relax,
    read_hw_cycles,
)

comptime SPIN_BUDGET: UInt64 = SPIN_BUDGET_CYCLES


@fieldwise_init
struct AwaitOutcome(Copyable, Movable, ImplicitlyCopyable):
    """Resultado tipado de una espera corrutina: éxito, índice y código."""

    var ok: Bool
    var index: Int
    var code: TaskResult


# Codificación escalar del resultado para el ABI de corrutinas: las funciones
# `__async` devuelven `Int` (>= 0: índice de éxito; < 0: error codificado).
comptime _ERR_BASE: Int = -1000


def _decode_error(raw: Int) -> TaskResult:
    var tag = -raw + _ERR_BASE
    if tag == 1:
        return TaskResult.timeout
    if tag == 2:
        return TaskResult.wcet_exceeded
    if tag == 3:
        return TaskResult.device_fault
    if tag == 4:
        return TaskResult.kat_failed
    if tag == 5:
        return TaskResult.invalid_argument
    if tag == 6:
        return TaskResult.not_found
    if tag == 7:
        return TaskResult.not_supported
    if tag == 8:
        return TaskResult.out_of_memory
    if tag == 9:
        return TaskResult.plugin_load_failed
    if tag == 10:
        return TaskResult.cancelled
    if tag == 11:
        return TaskResult.error
    return TaskResult.error


def _decode_outcome(raw: Int) -> AwaitOutcome:
    if raw >= 0:
        return AwaitOutcome(True, raw, TaskResult.ok)
    return AwaitOutcome(False, -1, _decode_error(raw))


@inline(.never)
def _flag_ready(flag_addr: Int, ready_now: Bool) -> Bool:
    """Consulta un evento por dirección atómica o bandera inline capturada.

    No construye un `Event` local (los structs locales dentro del frame de una
    corrutina rompen la traducción LLVM en Mojo 1.3).
    """
    if flag_addr != 0:
        var p = MutPointer[UInt32, MutUnsafeUntrackedOrigin](
            unsafe_from_address=flag_addr
        )
        return Atomic.load[ordering=Ordering.acquire](p.as_imm()) != UInt32(0)
    return ready_now


@inline(.never)
def _word_ready(word: Int) -> Bool:
    """Estado listo del evento codificado en un escalar `Int`."""
    if word < 0:
        return True
    if word > 0:
        return _flag_ready(word, False)
    return False


def event_word(ev: Event) -> Int:
    """Codifica un `Event` en un escalar `Int` para corrutinas.

    `> 0` dirección de flag atómico, `-1` inline completado, `0` inline pendiente.
    """
    if ev.flag_addr() != 0:
        return ev.flag_addr()
    if ev.query():
        return -1
    return 0


def event_words[N: Int](events: Array[Event, N]) -> Array[Int, N]:
    """Comprime `Array[Event, N]` en una tabla escalar para corrutinas.

    Codificación por evento: `> 0` dirección de flag atómico, `-1` evento
    inline ya completado, `0` evento inline pendiente.
    """
    var words = Array[Int, N](fill=0)
    for i in range(N):
        if events[i].flag_addr() != 0:
            words[i] = events[i].flag_addr()
        elif events[i].query():
            words[i] = -1
        else:
            words[i] = 0
    return words^


@inline(.never)
def _first_ready_word(base: Int, count: Int) -> UInt64:
    """Índice+1 del primer evento listo en la tabla; 0 si ninguno lo está."""
    var p = ImmPointer[Int, MutUnsafeUntrackedOrigin](unsafe_from_address=base)
    for i in range(count):
        if _word_ready(p.unsafe_offset(i)[]):
            return UInt64(i) + UInt64(1)
    return UInt64(0)


@inline(.never)
def _all_words_ready(base: Int, count: Int) -> Bool:
    """`True` si todos los eventos de la tabla están listos."""
    var p = ImmPointer[Int, MutUnsafeUntrackedOrigin](unsafe_from_address=base)
    for i in range(count):
        if not _word_ready(p.unsafe_offset(i)[]):
            return False
    return True


@inline(.never)
def _park_at(reactor_addr: Int, slice_ns: UInt64) -> None:
    """Aparca el hilo en el reactor referenciado por `reactor_addr`."""
    var rp = MutPointer[Reactor, MutUnsafeUntrackedOrigin](
        unsafe_from_address=reactor_addr
    )
    rp[].park_ns(slice_ns)


# ---------------------------------------------------------------------------
# Primitivas corrutina (solo escalares; no lanzan)
# [FRONTERA DE MIGRACIÓN] Único bloque con `__async`/`__await` del framework.
# Migración a Structured Async estable: `__async`→`async`, `__await`→`await`.
# ---------------------------------------------------------------------------
__async def _suspend_to_reactor(reactor_addr: Int, slice_ns: Int) -> None:
    """Punto de suspensión cooperativa: aparca el hilo en el reactor."""
    _park_at(reactor_addr, UInt64(slice_ns))


__async def await_event_deterministic(
    word: Int,
    device_id: Int,
    budget_cycles: Int,
    is_realtime: Bool,
    reactor_addr: Int,
) -> Int:
    """Espera un evento con las 3 etapas; devuelve 0 o error codificado.

    `word` es la codificación escalar de `event_word`/`event_words`. Bucle
    único: comprobación instantánea, micro-spin con `cpu_relax()` hasta
    `SPIN_BUDGET_CYCLES` y park cooperativo por rebanadas. En `realtime` no se
    aparca y el vencimiento se reporta como `wcet_exceeded`; en modo normal el
    de la fase de park es `timeout`. Presupuesto 0 = sin límite.
    """
    if _word_ready(word):
        return 0
    var budget = UInt64(budget_cycles)
    var start = read_hw_cycles()
    while not _word_ready(word):
        var elapsed = read_hw_cycles() - start
        if budget != UInt64(0) and elapsed > budget:
            if is_realtime:
                return -1002
            return -1001
        if is_realtime or elapsed < SPIN_BUDGET_CYCLES:
            cpu_relax()
        else:
            __await _suspend_to_reactor(reactor_addr, Int(PARK_SLICE_NS))
    return 0


__async def await_join_array[N: Int](
    words_addr: Int,
    device_id: Int,
    budget_cycles: Int,
    is_realtime: Bool,
    reactor_addr: Int,
) -> Int:
    """Espera a todos los `N` eventos de la tabla escalar (sin asignación).

    El presupuesto es global para el conjunto (un único deadline).
    """
    if N <= 0:
        return -1005
    var budget = UInt64(budget_cycles)
    var start = read_hw_cycles()
    while not _all_words_ready(words_addr, N):
        var elapsed = read_hw_cycles() - start
        if budget != UInt64(0) and elapsed > budget:
            if is_realtime:
                return -1002
            return -1001
        if is_realtime or elapsed < SPIN_BUDGET_CYCLES:
            cpu_relax()
        else:
            __await _suspend_to_reactor(reactor_addr, Int(PARK_SLICE_NS))
    return 0


__async def await_race_array[N: Int](
    words_addr: Int,
    device_id: Int,
    budget_cycles: Int,
    is_realtime: Bool,
    reactor_addr: Int,
) -> Int:
    """Devuelve el índice del primer evento listo o error codificado."""
    if N <= 0:
        return -1005
    var budget = UInt64(budget_cycles)
    var start = read_hw_cycles()
    while _first_ready_word(words_addr, N) == UInt64(0):
        var elapsed = read_hw_cycles() - start
        if budget != UInt64(0) and elapsed > budget:
            if is_realtime:
                return -1002
            return -1001
        if is_realtime or elapsed < SPIN_BUDGET_CYCLES:
            cpu_relax()
        else:
            __await _suspend_to_reactor(reactor_addr, Int(PARK_SLICE_NS))
    return Int(_first_ready_word(words_addr, N)) - 1


# ---------------------------------------------------------------------------
# Runners escalares (invocan las corrutinas con `__await`; solo escalares)
# ---------------------------------------------------------------------------
def run_await_event(
    word: Int,
    device_id: Int,
    budget_cycles: Int,
    is_realtime: Bool,
    reactor_addr: Int,
) -> AwaitOutcome:
    """Ejecuta `await_event_deterministic` y decodifica el resultado tipado."""
    var op = await_event_deterministic(
        word, device_id, budget_cycles, is_realtime, reactor_addr
    )
    return _decode_outcome(__await op^)


def run_await_join[N: Int](
    words_addr: Int,
    device_id: Int,
    budget_cycles: Int,
    is_realtime: Bool,
    reactor_addr: Int,
) -> AwaitOutcome:
    """Ejecuta `await_join_array[N]` y decodifica el resultado tipado."""
    var op = await_join_array[N](
        words_addr, device_id, budget_cycles, is_realtime, reactor_addr
    )
    return _decode_outcome(__await op^)


def run_await_race[N: Int](
    words_addr: Int,
    device_id: Int,
    budget_cycles: Int,
    is_realtime: Bool,
    reactor_addr: Int,
) -> AwaitOutcome:
    """Ejecuta `await_race_array[N]` y decodifica el resultado tipado."""
    var op = await_race_array[N](
        words_addr, device_id, budget_cycles, is_realtime, reactor_addr
    )
    return _decode_outcome(__await op^)


# ---------------------------------------------------------------------------
# Wrappers síncronos estables (API con Event/Array/MutPointer; lanzan HalError)
# ---------------------------------------------------------------------------
def _wait_flag_sync(
    flag_addr: Int,
    ready_now: Bool,
    device_id: Int32,
    budget_cycles: UInt64,
    is_realtime: Bool,
    reactor: MutPointer[Reactor, MutUnsafeUntrackedOrigin],
) raises HalError:
    """Protocolo de espera de 3 etapas sin corrutina (fachada síncrona)."""
    if _flag_ready(flag_addr, ready_now):
        return
    var start = read_hw_cycles()
    while True:
        if _flag_ready(flag_addr, ready_now):
            return
        var elapsed = read_hw_cycles() - start
        if budget_cycles != UInt64(0) and elapsed > budget_cycles:
            raise HalError(
                kind=HalErrorKind.wcet_exceeded,
                detail="presupuesto WCET excedido esperando evento",
                device=device_id,
            )
        if not is_realtime and elapsed >= SPIN_BUDGET:
            break
        cpu_relax()
    while not _flag_ready(flag_addr, ready_now):
        var elapsed = read_hw_cycles() - start
        if budget_cycles != UInt64(0) and elapsed > budget_cycles:
            raise HalError(
                kind=HalErrorKind.timeout,
                detail="timeout en reactor esperando evento",
                device=device_id,
            )
        _park_at(Int(reactor), PARK_SLICE_NS)


def _wait_race_sync[N: Int](
    events: Array[Event, N],
    device_id: Int32,
    budget_cycles: UInt64,
    is_realtime: Bool,
    reactor: MutPointer[Reactor, MutUnsafeUntrackedOrigin],
) raises HalError -> Int:
    """Espera especulativa al primer evento listo (fachada síncrona)."""
    for i in range(N):
        if events[i].query():
            return i
    var start = read_hw_cycles()
    while True:
        for i in range(N):
            if events[i].query():
                return i
        var elapsed = read_hw_cycles() - start
        if budget_cycles != UInt64(0) and elapsed > budget_cycles:
            raise HalError(
                kind=HalErrorKind.wcet_exceeded,
                detail="presupuesto WCET excedido en race",
                device=device_id,
            )
        if not is_realtime and elapsed >= SPIN_BUDGET:
            break
        cpu_relax()
    while True:
        for i in range(N):
            if events[i].query():
                return i
        var elapsed = read_hw_cycles() - start
        if budget_cycles != UInt64(0) and elapsed > budget_cycles:
            raise HalError(
                kind=HalErrorKind.timeout,
                detail="timeout en reactor esperando race",
                device=device_id,
            )
        _park_at(Int(reactor), PARK_SLICE_NS)


def await_event(
    ev: Event,
    device_id: Int32,
    budget_cycles: UInt64,
    is_realtime: Bool,
    reactor: MutPointer[Reactor, MutUnsafeUntrackedOrigin],
) raises HalError -> Bool:
    """Versión síncrona de `await_event_deterministic` (lanza `HalError`)."""
    _wait_flag_sync(
        ev.flag_addr(),
        ev.query(),
        device_id,
        budget_cycles,
        is_realtime,
        reactor,
    )
    return True


def await_join[N: Int](
    events: Array[Event, N],
    device_id: Int32,
    budget_cycles: UInt64,
    is_realtime: Bool,
    reactor: MutPointer[Reactor, MutUnsafeUntrackedOrigin],
) raises HalError -> Bool:
    """Versión síncrona de `await_join_array` (lanza `HalError`)."""
    if N <= 0:
        raise HalError(
            kind=HalErrorKind.invalid_argument,
            detail="await_join requiere N > 0",
            device=device_id,
        )
    for i in range(N):
        _wait_flag_sync(
            events[i].flag_addr(),
            events[i].query(),
            device_id,
            budget_cycles,
            is_realtime,
            reactor,
        )
    return True


def await_race[N: Int](
    events: Array[Event, N],
    device_id: Int32,
    budget_cycles: UInt64,
    is_realtime: Bool,
    reactor: MutPointer[Reactor, MutUnsafeUntrackedOrigin],
) raises HalError -> Int:
    """Versión síncrona de `await_race_array` (lanza `HalError`)."""
    if N <= 0:
        raise HalError(
            kind=HalErrorKind.invalid_argument,
            detail="await_race requiere N > 0",
            device=device_id,
        )
    return _wait_race_sync(
        events, device_id, budget_cycles, is_realtime, reactor
    )
