---
name: mojo-tux-framework-async
description: Motor asincrono determinista de tux-framework con Reactor, HalExecutor, coro_ops confinadas, Stream, Event atomico, Task y CommandGraph. Usala al modelar esperas, tareas con resultado, sincronizacion o replay de comandos.
---

# Motor asíncrono determinista (`tux_framework.exec`)

Todo vive en `src/tux_framework/exec/` (`-I src` + `-I src/tux_framework_common`). Cero
asignación dinámica en caliente; anillo fijo de 64 ranuras alineadas
(`@align(64)` Linux/ARM/RISC-V/LoongArch, `@align(128)` Apple Silicon; 4/8 KiB).
Objetivo: submit ≤ 15 ns/op y jitter `p99−p50 < 1 %`.

## Piezas

| Módulo | API principal |
|---|---|
| `exec/reactor.mojo` | `read_hw_cycles` (RDTSC/CNTVCT/RDCYCLE), `cpu_relax` (PAUSE/YIELD/Zihintpause), `SPIN_BUDGET_CYCLES=4000`, `PARK_SLICE_NS=50_000`, `ReactorKind` (`busy`/`epoll`/`io_uring`/`kqueue`), `Reactor.create(caps, allow_io_uring=True)` (`io_uring` SQPOLL → `epoll`+`eventfd` Linux; `kqueue` `EVFILT_USER` macOS; `busy` portable), `notify`, `park_ns`, `poll_fd`, `wait_flag(addr, timeout_ns, clk, allow_park=...)`, `describe` |
| `exec/executor.mojo` | `trait Executor`, `HalExecutor.create(rt)`, `submit_event_wait(ev, device_id, budget_ns, realtime)`, `submit_graph_replay(ptr_graph, ev, device_id, budget_ns, realtime)`, `submit_noop`, `poll_once(rt) -> Int`, `poll_all`, `wait_slot(slot, rt, timeout_ns=0) raises HalError -> Int64`, `cancel_slot`, `reap`, `shutdown`, `active_count`/`pending_count`/`ready_count`, `state_of`/`result_of`/`result_code_of`/`is_ready`, `set_constant_time`, `reactor_kind`, `realtime_cpu_hint`, `numa_node_hint`, `device_numa_node`, `TaskState`/`TaskPriority`/`TaskKind`/`TaskResult`, `TaskSlot`/`TaskRingBuffer`, `MAX_INFLIGHT_TASKS=64`, `SLOT_ALIGN`, `TASK_RING_BYTES`, `first_set_bit` (`cttz.i64`), `popcount64` (`ctpop.i64`), `replay_graph_exec` |
| `exec/coro_ops.mojo` | Único bloque con `__async`/`__await` (marcado `[FRONTERA DE MIGRACIÓN]`): `await_event_deterministic`, `await_join_array[N]`, `await_race_array[N]` (escalares, devuelven `Int`); `event_word`/`event_words[N]`; `AwaitOutcome` (`ok`, `index`, `code`); runners `run_await_event`/`run_await_join`/`run_await_race`; fachadas síncronas estables `await_event`, `await_join[N]`, `await_race[N]` (toman `Event`/`Array[Event, N]`/`MutPointer[Reactor]`, lanzan `HalError` tipado) |
| `exec/event.mojo` | `Event`: inline o bandera atómica (`from_atomic_addr`, `flag_addr`, `is_atomic`, `Atomic.load[acquire]`/`store[release]`), `query`, `wait`, `record`, `signal`, `completed`, `pending` |
| `exec/task.mojo` | `Task[T]` (`T: Copyable & Defaultable & Deinitable`): `ready`, `wait() raises HalError`, `cancel`, `completed(v)`, `pending(v)`; `wait()` no listo lanza `timeout` |
| `exec/stream.mojo` | Ruta síncrona (`enqueue_event`, `wait`, `synchronize`, `capture`, `enqueue_graph`, `submit_graph`, `cancel`) y asíncrona (`submit_graph_async(graph, exec, budget_ns=0, realtime=False) -> Int`, `wait_graph_async(slot, rt, exec, timeout_ns=0) raises HalError -> Task[Int]`) |
| `exec/graph.mojo` | `CommandGraph(device_id)` 32 nodos (`MAX_GRAPH_NODES`): `record(CommandNode)`, `record_command`, `count`, `prepare`, `replay(rt)`, `cancel` |
| `exec/queue.mojo` | `MpmcQueue` (Vyukov, memoria externa: `init_memory(region, capacity)`), `SeqLock` (`read_begin`/`read_retry`/`write_begin`/`write_end`), `SnapshotAB` (`SNAPSHOT_HDR_BYTES=16`, `write`/`read_begin`/`read_retry`) |

## Uso verificado

```mojo
from std.collections import Array
from std.memory import MutPointer, unsafe_stack_allocation
from std.origin import MutUnsafeUntrackedOrigin
from std.testing import assert_equal, assert_true

from contracts.capabilities import CapabilitySet
from tux_framework.core.runtime import Runtime
from tux_framework.dispatch.table import OpId
from tux_framework.exec.event import Event
from tux_framework.exec.executor import HalExecutor, TaskResult, replay_graph_exec
from tux_framework.exec.graph import CommandGraph, CommandNode
from tux_framework.exec.reactor import Reactor

def ejemplo() raises:
    var rt = Runtime.discover()
    var ex = HalExecutor.create(rt)
    var s = ex.submit_noop()
    assert_equal(ex.poll_once(rt), s)           # ejecuta una ranura
    _ = ex.wait_slot(s, rt)                     # espera hasta completar
    assert_true(ex.reap(s))

    ex.set_constant_time(True)                  # FIFO determinista sin park
    var flag = unsafe_stack_allocation[1, UInt32]()
    flag.unsafe_store(0, UInt32(0))
    var addr = Int(flag)
    var ev = Event.from_atomic_addr(addr)
    var w = ex.submit_event_wait(ev, Int32(-1), UInt32(0), False)
    assert_equal(ex.poll_once(rt), -1)          # sigue pendiente
    var sig = Event.from_atomic_addr(addr)      # variable local, no rvalue
    sig.signal()
    assert_equal(ex.poll_once(rt), w)

    var a = unsafe_stack_allocation[8, Float32]()
    var b = unsafe_stack_allocation[8, Float32]()
    var graph = CommandGraph(0)
    graph.record(CommandNode(OpId.map_f32, UInt64(Int(a)), UInt64(Int(b)), 8, 2.0))
    var nodes = replay_graph_exec(graph, rt, ex)   # 1
```

- `submit_event_wait` acepta `Event.completed()`/`Event.pending()` o atómico;
  `budget_ns > 0` activa el watchdog: en realtime vence con `wcet_exceeded`, en
  normal con `timeout`; si la tarea tiene `device_id >= 0` y falla, se llama a
  `rt.quarantine_device(UInt32(device_id))`.
- `poll_once` procesa una ranura; `wait_slot` itera `poll_once` hasta completar,
  cancelar o vencer; `reap` libera la ranura.
- `Stream.submit_graph_async`/`wait_graph_async` conectan `CommandGraph` con el
  anillo (`wait_graph_async` libera con `reap` y devuelve `Task.completed(nodes)`).
- `Event` atómico: `signal()` hace `Atomic.store[release]`; la espera usa
  `Atomic.load[acquire]`, sin bloqueos ocultos.

### Esperas y corrutinas

Fachadas estables (sin exponer sintaxis de corrutina):

```mojo
from std.memory import MutPointer
from std.origin import MutUnsafeUntrackedOrigin
from tux_framework.exec.coro_ops import await_event, await_join, await_race, run_await_event, event_word

def esperas(ev: Event, r: Reactor) raises:
    var rp = MutPointer(to=r).unsafe_origin_cast[MutUnsafeUntrackedOrigin]()
    var done = await_event(ev, Int32(-1), UInt64(0), False, rp)   # Bool
    var evs = Array[Event, 2](fill=ev)
    _ = await_join(evs, Int32(-1), UInt64(0), False, rp)          # Bool
    var idx = await_race(evs, Int32(-1), UInt64(0), False, rp)    # Int

    # Primitiva corrutina + runner (tabla escalar, devuelve AwaitOutcome)
    var out = run_await_event(event_word(ev), -1, 0, False, Int(rp))
    print(out.ok, out.index, out.code)
```

Protocolo de 3 etapas: comprobación instantánea → micro-spin con `cpu_relax()`
hasta `SPIN_BUDGET_CYCLES` → park en el `Reactor` (`PARK_SLICE_NS`) cuando
`is_realtime == False`; con `is_realtime == True` se mantiene el spin hasta
agotar `budget_cycles` (`wcet_exceeded` en la fachada síncrona; `timeout` cuando
se agota el presupuesto en park). `event_word(ev)`: `> 0` dirección de flag
atómico, `-1` inline completado, `0` inline pendiente.

## Restricciones del ABI de corrutinas de Mojo 1.3 (verificadas)

- `__await` **aplana errores** a `Error`: las corrutinas internas no son
  `raises`; devuelven `Int` codificado (`>= 0` éxito; `-1001` timeout, `-1002`
  wcet, `-1005` invalid_argument) y `_decode_outcome` lo convierte en
  `AwaitOutcome`.
- Las funciones `__async` y sus llamadores ("coloreados") solo admiten
  parámetros/locales escalares `Int`/`Bool` (sin structs, `Array`, `Event`,
  `UInt32`/`UInt64` en firma ni estado mutable a través de la suspensión).
  Patrón: helpers `@inline(.never)` escalares, tablas `event_word`/
  `event_words`, `UInt64(...)` dentro del cuerpo.
- Un `Event` local dentro de la corrutina rompe la traducción LLVM: usar
  `_flag_ready(addr, ready)`, `_word_ready`, `Atomic.load`.
- El bucle de corrutina debe ser único (`while` con `if is_realtime or elapsed
  < SPIN_BUDGET_CYCLES: cpu_relax() else: __await ...`), sin `break` de estado.
- Las fachadas públicas `await_event`/`await_join`/`await_race` **no** usan
  `__await`: replican el protocolo con `_wait_flag_sync`/`_wait_race_sync` y
  lanzan `HalError` tipado. Los runners `run_await_*` sí consumen `__await`.

## Frontera de estabilidad y migración a Structured Async

- **Frontera única:** solo `src/tux_framework/exec/coro_ops.mojo` puede contener
  tokens de corrutina en código, todos tras la marca `[FRONTERA DE MIGRACIÓN]`.
  `src/tux_framework/exec/executor.mojo` no puede declarar ningún token (solo los
  documenta y consume la API).
- **Compuerta CI:** `tools/ci/check_traceability.py` (160 rutas) escanea solo
  código real (ignora docstrings/cadenas/comentarios), bloquea `__async`,
  `__await`, `Coroutine` y los futuros `async def`/`await` fuera de
  `exec/{executor,coro_ops}.mojo`, exige la marca, prohíbe sintaxis mixta y
  rechaza tokens en `executor.mojo`. Estado actual validado con
  `python3 tools/ci/migrate_async_tokens.py --check --to-unstable`.
- **Herramienta:** `python3 tools/ci/migrate_async_tokens.py --to-stable`
  (reversa `--to-unstable`, comprobación `--check`, simulación `--dry-run`,
  `--root <ruta>`); reescribe solo código y el ida/vuelta está verificado sin
  cambios de API.
- **Al estabilizarse `async`/`await`:** (1) `pixi run check` y
  `migrate_async_tokens.py --to-stable` + `--check --to-stable`; (2) solo si el
  nuevo ABI lo permite, simplificar primitivas para aceptar `Event`/`Array` y
  propagar `HalError`, sin cambiar runners/fachadas/API pública; (3) actualizar
  `check_traceability.py` y la documentación; (4) revalidar `pixi run check`,
  `pixi run test` (54 suites), `pixi run test-modes`, cross-compile IR y
  `bench_async`.
- **Contrato de regresión:** `tests/unit/test_executor.mojo`,
  `tests/unit/test_async.mojo`,
  `tests/constant_time/test_executor_jitter.mojo` y
  `tests/benchmark/bench_async.mojo` siguen en verde sin cambiar su API.

## Reglas al extender el motor

- No introduzcas hilos, sleeps ni bloqueos en estos tipos; las esperas van por
  `Reactor`/`HalExecutor`/`coro_ops`. Sin asignación dinámica en caliente.
- Conserva las constantes de layout (`SLOT_ALIGN`, `TASK_RING_BYTES`) y la
  alineación 64/128 B; verifícala con `size_of` en tests.
- Errores tipados (`HalError`, `TaskResult`); nunca `abort` salvo invariante.
- Todo cambio de sintaxis de corrutina pasa por `migrate_async_tokens.py`; toda
  ayuda debe seguir siendo consumible sin tocar `__await`.
- Mantén la compatibilidad con `tests/unit/test_executor.mojo`,
  `tests/unit/test_async.mojo` y `tests/integration/test_command_graph.mojo`.
- Si cambias la API pública, actualiza `src/tux_framework/__init__.mojo`,
  `docs/MANUAL-DESARROLLO-tux-framework.md` (§12.7),
  `docs/MANUAL-FUNCIONALIDADES-tux-framework.md` (§23.7),
  `docs/MODULARIZACION-tux-framework.md` (§8.5), `docs/guides/multiarch.md` (§7) y
  `.trae/rules/arquitectura-tux-framework.md`.
- Verifica: `pixi run check`, `pixi run test`, `pixi run test-modes` y
  `pixi run mojo run -I src/tux_framework_common -I src -I . tests/benchmark/bench_async.mojo`.
