# Informe técnico: implementación e integración del módulo `dbbridge` en tux-framework

**Subsistema:** `dbbridge` (DBBridge.mojo) + `threads` (threads.mojo) → tux-framework
**Versión analizada:** DBBridge `0.1.0` · threads `0.7.5` · tux-framework `0.1.0` · ABI de plugins `1`
**Base tecnológica:** Mojo 1.3.0 · MAX 26.8.0 · Pixi · Linux x86_64/ARM64 · macOS Apple Silicon
**Ámbito de ejecución del framework:** x86_64 · ARM64 (Linux / Apple Silicon) · RISC-V 64 · LoongArch64
**Fecha:** 2026-12-26
**Estado:** Informe de análisis estático, compatibilidad, correspondencia y plan de migración (sin cambios de código)
**Carácter:** Documento de referencia para la integración del módulo en el proyecto

---

## Índice

1. [Resumen ejecutivo](#1-resumen-ejecutivo)
2. [Alcance, método y fuentes](#2-alcance-método-y-fuentes)
3. [Arquitectura actual de `dbbridge/src`](#3-arquitectura-actual-de-dbbridgesrc)
4. [Capacidades nativas de tux-framework relevantes](#4-capacidades-nativas-de-tux-framework-relevantes)
5. [Análisis de compatibilidad](#5-análisis-de-compatibilidad)
6. [Matriz de sustitución y correspondencias](#6-matriz-de-sustitución-y-correspondencias)
7. [Arquitectura objetivo recomendada](#7-arquitectura-objetivo-recomendada)
8. [Plan de migración paso a paso](#8-plan-de-migración-paso-a-paso)
9. [Estimación de esfuerzo](#9-estimación-de-esfuerzo)
10. [Criterios de validación y pruebas](#10-criterios-de-validación-y-pruebas)
11. [Riesgos y mitigaciones](#11-riesgos-y-mitigaciones)
12. [Recomendaciones de implementación](#12-recomendaciones-de-implementación)
13. [Referencias](#13-referencias)
14. [Apéndices](#14-apéndices)

---

## 1. Resumen ejecutivo

### 1.1 Objeto del informe

Este informe evalúa la implementación del módulo `dbbridge` dentro del ecosistema
tux-framework. El punto de partida físico del workspace es:

- `dbbridge` → symlink a `/mnt/.../lib_mojo/databases/DBBridge.mojo` (DBAL sobre
  SQLite, PostgreSQL y MariaDB/MySQL).
- `dbbridge/src/threads` → symlink a `/mnt/.../lib_mojo/threads.mojo/src/threads`
  (biblioteca mínima de hilos POSIX para Mojo 1.3).

El informe analiza de forma exhaustiva:

1. **Todas las funcionalidades de `dbbridge/src/threads`** (7 módulos, 2 117 líneas)
   y determina cuáles tienen un equivalente nativo en tux-framework.
2. **Todas las funcionalidades restantes de `dbbridge`** (fachada, núcleo,
   detección FFI, pool portable, adaptadores y los tres drivers; 71 módulos,
   20 359 líneas) y determina su correspondencia, sustitución o conservación.
3. La **compatibilidad** técnica y de proceso entre ambos árboles.
4. Un **plan de migración por fases**, **estimación de esfuerzo relativo**,
   **criterios de validación**, **riesgos** y **recomendaciones** de
   implementación.

### 1.2 Conclusión de viabilidad

**La integración es viable, pero no como una sustitución masiva directa.**
tux-framework aporta piezas nativas muy valiosas para las rutas de memoria,
tiempo real, espera/reactor, diagnóstico, logging y errores; sin embargo, **no
existe en tux-framework un equivalente directo** para:

- creación y unión de hilos del sistema operativo (`ThreadHandle`, `spawn_n`,
  `ThreadGroup`, `parallel_for`);
- mutex y variables de condición (`Mutex`, `CondVar`);
- pools de trabajadores de larga vida (`WorkerPool`, `TypedPool`);
- contadores atómicos de trabajo (`AtomicCounter`) ni vistas alineadas de
  64 bits;
- planificación de callbacks arbitrarios (`HalExecutor` solo tiene `event_wait`,
  `graph_replay`, `noop` y es de un solo hilo, anillo fijo de 64 ranuras).

Por tanto, la estrategia recomendada es una **convergencia en dos direcciones**:

1. **Promover `threads`** como capa canónica de concurrencia de bajo nivel del
   framework (dentro de `tux_framework` o componente dedicado), adaptándola a las
   reglas de Mojo 1.3 y errores del proyecto, y reemplazando las piezas que sí
   tienen equivalente en tux-framework (`num_cpus`, afinidad de hilo actual,
   bandera 0/1 mediante `Event`, buffers temporales, etc.).
2. **Integrar `dbbridge`** como componente opcional (recomendado:
   `src/tux_framework_db/`), conservando su API pública y sus tipos de dominio
   (`DbError`, `Backend`, `Value`, `Params`, `Result`, `Row`), y sustituyendo las
   implementaciones duplicadas o especializadas por capacidades nativas:
   - copias SIMD y buffers → `Buffer.copy_from` / `ArenaAllocator` / `BufferPool`
     (scratch), `vectorize`;
   - temporización y cancelación → `Event`, `Reactor.wait_flag`/`park_ns`,
     `TscClock`, `Watchdog`;
   - métricas → `LatencyHistogram`, `Telemetry.begin_cycles`/`elapsed_cycles`
     (coste cero sin flag);
   - carga dinámica → patrón RAII `OwnedDLHandle` ya usado por
     `plugin_bridge`/`plugin.loader` y `sys/fs.path_exists`;
   - logging → `sys/log.Logger` con `would_emit`;
   - concurrencia de pool → `Mutex`/`CondVar` (capa promovida), `SeqLock`/
     `SnapshotAB` para snapshots, `MpmcQueue` para colas de índices, `Event`
     para parada;
   - deduplicación entre drivers (carga dinámica, mapeo de errores, validación
     de identificadores, guardas transaccionales, pool unificado).

### 1.3 Hallazgos principales

| # | Hallazgo | Impacto | Decisión recomendada |
|---|---|---|---|
| H1 | `threads` usa `@always_inline` (60 apariciones) y un seam `compat/` con `Cell = Atomic[Int64]` | `check_traceability.py` prohíbe `@always_inline` en `src/`; el seam es innecesario con Mojo 1.3 fijado | Normalizar a `@inline(.always)` y eliminar `compat/`; importar `std.atomic.Atomic[Int64]` directo |
| H2 | `dbbridge` y `threads` son symlinks externos y no están incorporados al árbol ni a `pixi.toml`/CI | Dependencia frágil; la integración real exige materializar fuentes y declarar dependencias | Crear componente opcional `src/tux_framework_db/` y mover `threads` a `src/tux_framework/threads/` (o subpaquete equivalente) |
| H3 | SQLite usa `external_call` y necesita enlace en compilación; `mojo run` (JIT) no materializa sus símbolos | `scripts/run-tests.sh` usa `mojo run` en la mayoría de suites; el interceptor Python `tools/mojo_link/mojo` no existe en tux-framework | Cambiar SQLite a `dlopen` como `libpq`/`libmariadb` (recomendado, esfuerzo M) o unificar flags de enlazado en scripts/MCP/AOT |
| H4 | `dbbridge` asigna dinámicamente en rutas calientes (`List`, `String`, `ArcPointer`, `List[Int64]` de timeout, `unsafe_alloc` en `postgres.pool`) | tux-framework exige cero asignación dinámica en rutas de runtime y `check_no_malloc` | Estrategia por fases: sustituir copias/buffers con `ArenaAllocator`/`Buffer`/`BufferPool`; documentar y acotar el resto; no afirmar cumplimiento pleno sin medición |
| H5 | `threads` no tiene equivalente en tux-framework para creación de hilos, mutex/condvar ni `parallel_for`/`WorkerPool` | Una sustitución ingenua rompería el modelo de concurrencia y las pruebas de estrés | Promover `threads` como capa canónica de hilos del framework; sólo sustituir piezas con semántica equivalente |
| H6 | `dbbridge` tiene tres motores con FFI, `dlopen`, errores, params, resultados y transacciones duplicados; `postgres/pool` es el único pool maduro y thread-safe | Mantenimiento y deuda altos; el pool portable actual no es multihilo | Consolidar en capas comunes sobre tux-framework; unificar pooling y adaptadores |
| H7 | `postgres/pool/pool.mojo` usa `perf_counter_ns`, `clock_gettime` + `pthread_cond_timedwait` y `unsafe_alloc[Int64](2)` por espera | Temporización no reutiliza `TscClock`/`Watchdog`; asignación en ruta de espera | Sustituir reloj y `timespec` por `TscClock`/`Watchdog` + `Array[Int64, 2]`; mantener `Mutex`/`CondVar` (no hay equivalente); añadir `LatencyHistogram` y `Logger` |
| H8 | La detección de motores (`ffi/detection.mojo`) usa `OwnedDLHandle`/`_Global` y duplica candidatas de `_dlopen.mojo`/`_ffi.mojo` | Lógica repetida y acoplamiento a sonames | Centralizar en una utilidad de carga dinámica única (evolución de `plugin.loader`/`plugin_bridge` o nuevo `sys/dynlib`) reutilizable por los tres drivers y por detección |
| H9 | `Connection`/`Transaction` de SQLite y MariaDB comparten `ArcPointer` sin exclusión mutua; PostgreSQL documenta «one connection, one thread» y sólo el pool sincroniza | Riesgo de carreras si se comparten copias entre hilos | Preservar contrato actual (una conexión = un hilo); para pool, usar `Lease`/ownership; evaluar bloqueo o documentar invariante; añadir pruebas de carrera |

### 1.4 Resumen de esfuerzo (escala S/M/L)

Conforme al estándar de esfuerzo relativo ya usado en `DBBridge.mojo/docs/INFORME_MEJORAS.md`,
no se emiten plazos temporales; se usa **S** (cambio acotado, 1–2 módulos),
**M** (varios módulos o contrato nuevo) y **L** (cambio arquitectónico/API).

| Bloque de trabajo | Esfuerzo | Riesgo |
|---|:---:|:---:|
| Promover `threads` a tux-framework (sintaxis 1.3, errores tipados, `__init__`, `BUILD.toml`, tests) | **M** | Medio |
| Sustituir piezas de `threads` con equivalente nativo (`num_cpus`, afinidad, `Event` en parada, buffers) | **S–M** | Bajo |
| Integrar `dbbridge` como componente opcional y dependencias Pixi/CI/include paths | **M–L** | Medio |
| Cambiar SQLite a `dlopen` y eliminar `tools/mojo_link` | **M** | Medio |
| Sustituir copias SIMD y buffers temporales (`Buffer`/`Arena`/`BufferPool`) | **M** | Bajo–Medio |
| Rehacer timeout/cancelación con `Event` + `Reactor` + `TscClock`/`Watchdog` | **M–L** | Medio–Alto |
| Refactorizar `postgres/pool` (timers, timespec, métricas, logging) y unificar pool portable | **L** | Alto |
| Deduplicar `dlopen`/FFI, errores, transacciones y validaciones entre drivers | **M** | Medio |
| Pruebas diferenciales, estrés, sanitizers, benchmarks, cross-compile y documentación | **M** | Medio |
| **Total relativo** | **~2 L + 5 M + 2 S** | **Medio–Alto** |

---

## 2. Alcance, método y fuentes

### 2.1 Alcance

- **Código analizado:** `dbbridge/src/` completo (78 archivos `.mojo`, 22 476 líneas
  contabilizadas con `wc -l`), sus documentos (`README.md`, `docs/ARCHITECTURE.md`,
  `docs/TESTING.md`, `docs/INFORME_MEJORAS.md`, `docs/analisis.md`), tests
  (`test/`), benchmark (`bench/`), herramientas (`tools/`) y manifiesto `pixi.toml`.
- **Código comparado:** `src/tux_framework/`, `src/tux_framework_common/`,
  `src/tux_framework_gpu/`, `BUILD.toml`, `__init__.mojo`, `pixi.toml`,
  `tools/ci/check_no_malloc.py`, `tools/ci/check_traceability.py`,
  `.trae/rules/{project,arquitectura-tuxhal}.md` y documentación de referencia
  (`docs/MODULARIZACION-TUX-FRAMEWORK.md`, `docs/MANUAL-FUNCIONALIDADES-TUX-FRAMEWORK.md`,
  `docs/CRYPTO-PERFORMANCE-REPORT.md`).
- **Fuera de alcance:** ejecución de cambios de código, compilación de
  DBBridge contra servidores reales en esta sesión (los resultados de la
  línea base se toman de `INFORME_MEJORAS.md` y `TESTING.md`; se documentan como
  evidencia previa, no se re-ejecutaron aquí).

### 2.2 Volumetría actual de `dbbridge/src`

| Paquete | Archivos `.mojo` | Líneas | Papel |
|---|---:|---:|---|
| `dbbridge/` (fachada, core, ffi, pool, drivers) | 21 | 4 439 | API pública común, `DbError`, dialecto, `Params/Result/Row`, detección, pool portable, adaptadores |
| `sqlite/` | 17 | 4 343 | Cliente nativo SQLite (enlace en compilación) |
| `postgres/` | 19 | 8 691 | Cliente nativo PostgreSQL (`libpq` dinámico) + COPY + pool thread-safe |
| `mariadb/` | 14 | 2 886 | Cliente nativo MariaDB/MySQL (`libmariadb` dinámico) |
| `threads/` | 7 | 2 117 | Hilos POSIX, atómicos, mutex/condvar, `parallel_for`, pools de trabajadores |
| **Total** | **78** | **22 476** | — |

> Los archivos están accesibles a través de los symlinks del workspace, pero su
> residencia física está fuera del proyecto tux-framework. El informe cita rutas
> lógicas `dbbridge/src/...` y, cuando aporta valor, la ruta lógica interna
> (`dbbridge/...`, `sqlite/...`, etc.).

### 2.3 Método

1. Lectura íntegra de los 7 módulos de `threads` y de su documentación
   (`README.md`, `docs/INFORME_ARQUITECTURA.md`, `CHANGELOG.md`, `pixi.toml`).
2. Inventario de los 71 módulos restantes de `dbbridge` mediante inventario
   estructurado por capas y lectura de puntos de integración críticos.
3. Inventario de capacidades relevantes de tux-framework con firmas exactas y
   restricciones de plataforma/concurrencia.
4. Contraste de reglas del proyecto (`.trae/rules/project.md`,
   `arquitectura-tuxhal.md`, CI y trazabilidad) para detectar incompatibilidades
   y requisitos de documentación/pruebas.
5. Elaboración de matrices de decisión (sustituir / adaptar / conservar /
   promover) y plan por fases con criterios de salida verificables.

### 2.4 Limitaciones del análisis

- Es un análisis **estático**: no incluye medición nueva con `perf`/`callgrind`
  ni ejecución diferencial contra servidores PostgreSQL/MariaDB en este entorno.
- Las estimaciones de esfuerzo son **relativas** (S/M/L) y no constituyen
  compromisos temporales.
- La línea base de pruebas y benchmark de DBBridge procede de
  `databases/DBBridge.mojo/docs/INFORME_MEJORAS.md` (fase final 7.6, fecha
  2026-12-26): `test-sqlite`, `test-mysql`, `test-postgres` (DSN local),
  `examples` y `doc-gate` en verde en ese entorno.
- tux-framework en este entorno se ejecutó en Linux x86_64 (Mojo 1.3.0,
  MAX 26.8.0); las validaciones macOS/ARM64/RISC-V/LoongArch son las declaradas
  por el proyecto y requieren re-ejecución en la fase de migración.

---

## 3. Arquitectura actual de `dbbridge/src`

### 3.1 Diagrama de capas actual

```mermaid
flowchart TB
    APP["Aplicación / ejemplos / bench"] --> DB["dbbridge (fachada)\nconnect · Connection · Transaction"]
    DB --> CORE["dbbridge/core\nBackend · Value · Params · Result · DbError · dialecto · EngineConfig"]
    DB --> DET["dbbridge/ffi/detection\ndlopen + DSN + DBBRIDGE_BACKEND"]
    DB --> ADP["dbbridge/drivers/{sqlite,postgres,mariadb}\nadaptadores (12 funciones c/u)"]
    ADP --> SQL["sqlite\nlibsqlite3 (external_call)"]
    ADP --> PG["postgres\nlibpq (dlopen + _Global)"]
    ADP --> MY["mariadb\nlibmariadb (dlopen + _Global)"]
    POOL["dbbridge/pool/Pool"] --> DB
    PGP["postgres/pool\nMutex/CondVar + Lease"] --> PG
    DB --> TH["threads\nAtomicCounter/Flag · Mutex/CondVar\nThreadHandle · parallel_for · WorkerPool/TypedPool"]
    PGP --> TH
    SQL --> LIBC["libc / libSystem\n(pthread, dlopen, syscalls)"]
    PG --> LIBC
    MY --> LIBC
    TH --> LIBC
```

### 3.2 Análisis exhaustivo de `dbbridge/src/threads`

`threads` es una biblioteca autocontenida (Mojo puro + símbolos POSIX de
`libc`/`libSystem` vía `external_call`, sin `dlopen`, sin C shims). Total:
7 archivos, 2 117 líneas. Su API pública se re-exporta en
`dbbridge/src/threads/__init__.mojo:17-57`.

#### 3.2.1 Tabla de módulos y superficies

| Archivo | Líneas | Responsabilidad | Símbolos públicos principales |
|---|---:|---|---|
| `__init__.mojo` | 57 | Barril de re-exportación y guía de lectura | Re-exporta todo lo siguiente |
| `ffi.mojo` | 59 | Vocabulario FFI mínimo | `OpaquePtr`, `I64Ptr`, `NULL`, `opaque_ptr(address)`, `i64_ptr(address)` |
| `atomic.mojo` | 461 | Atómicos sobre `std.atomic`, vistas sobre celdas de 64 bits | `atomic_fetch_add`, `atomic_load_relaxed`, `atomic_load_acquire`, `atomic_store_relaxed`, `atomic_store_release`, `atomic_fence_acquire`, `atomic_fence_release`, `AtomicCounter`, `AtomicFlag` |
| `thread.mojo` | 263 | Hilos OS, afinidad, consultas | `StartFn`, `ThreadHandle` (`spawn`, `join`, `detach`, `is_joinable`, `pin_to_cpu`), `pin_current_to_cpu`, `num_cpus`, `current_thread_id`, `yield_now` |
| `mutex.mojo` | 345 | Mutex y condvar sobre blobs opacos de 64 B | `MUTEX_BYTES`, `COND_BYTES`, `Mutex`, `MutexRef`, `CondVar`, `CondVarRef` |
| `parallel.mojo` | 375 | Reparto de índices y grupos de hilos | `WorkFn`, `TaskFn[T]`, `ThreadGroup`, `join_all`, `spawn_n`, `parallel_for` (opaca y tipada) |
| `pool.mojo` | 557 | Trabajadores de larga vida hasta parada cooperativa | `WorkerFn`, `PoolTaskFn[T]`, `WorkerPool`, `TypedPool[T, origin]` |

Además existe `threads.mojo/compat/threads_compat.mojo` (22 líneas, no en
`dbbridge/src/threads` pero necesario en el include path):
`comptime Cell = Atomic[Int64]` (seam por cadena de herramientas, declarado en
`compat/threads_compat.mojo:18`, usado en `atomic.mojo:84`).

#### 3.2.2 `ffi.mojo` — vocabulario de punteros

- `OpaquePtr = Pointer[UInt8, MutUnsafeUntrackedOrigin]` (`ffi.mojo:23`): el
  `void *` que cruza `pthread_create` y el contexto de `parallel_for`.
- `I64Ptr = Pointer[Int64, MutUnsafeUntrackedOrigin]` (`ffi.mojo:27`): celda de
  64 bits naturalmente alineada.
- `NULL: Int = 0` (`ffi.mojo:31`): `NULL` de C pasado como entero, porque
  `Pointer` no es anulable en Mojo 1.3.
- `opaque_ptr(address: Int)` y `i64_ptr(address: Int)` (`ffi.mojo:36-59`):
  reconstrucción desde dirección cruda, sin validación.

**Observaciones:** no hay equivalente nativo en tux-framework a este vocabulario
(es un detalle de interop con pthread); puede conservarse o normalizarse a
`MutPointer`/`ImmPointer` del framework en la promoción. Requiere alineación
natural y que la memoria sobreviva al uso (contrato explícito).

#### 3.2.3 `atomic.mojo` — atómicos como vistas

- **Funciones libres:** operan sobre `I64Ptr` reinterpretado como `Cell`
  (`std.atomic.Atomic[Int64]` vía `threads_compat`). `_cell` incluye
  `comptime assert size_of[Cell]() == size_of[Int64]()` y
  `align_of` (`atomic.mojo:115-122`).
  - `atomic_fetch_add` (secuencialmente consistente) `atomic.mojo:130`.
  - `atomic_load_relaxed`/`atomic_load_acquire` `atomic.mojo:145-170`.
  - `atomic_store_relaxed`/`atomic_store_release` `atomic.mojo:174-195`.
  - `atomic_fence_acquire`/`atomic_fence_release` `atomic.mojo:199-212`.
- **`AtomicCounter`** (`atomic.mojo:219-334`): vista copiable sobre celda de
  64 bits. Métodos `at(address)`, `at(ctx, slot)`, `alloc(initial=0)`,
  `unsafe_free()`, `address()`, `fetch_add(delta=1) -> Int64`, `load()`
  (acquire), `store(value)` (release). Uso canónico: reparto dinámico de
  índices de tarea.
- **`AtomicFlag`** (`atomic.mojo:341-461`): vista sobre celda de 64 bits con
  `set()` (release-store 1), `is_set()` (acquire-load != 0), `clear()`,
  `raw()`, `set_value(v)` (release-store arbitrario no nulo), `alloc()`,
  `unsafe_free()`, `address()`. Patrón release/acquire para publicación de
  datos; también bandera-como-código-de-error.

**Semántica y riesgos:** las funciones no verifican alineación ni validez;
es responsabilidad del llamador. `alloc()`/`unsafe_free()` usan heap del
runtime (`unsafe_alloc`), por lo que no son aptas para rutas de cero asignación
en caliente. `AtomicCounter.fetch_add` es punto de contención en tareas
diminutas (el README de threads reporta ~2,4 ns sin contención y 14–21 ns a
8 vías).

**Correspondencia con tux-framework (avance):**

- `std.atomic.Atomic` es la base que tux-framework ya usa en
  `src/tux_framework/exec/queue.mojo` y `exec/event.mojo`.
- `Event.from_atomic_addr` (`exec/event.mojo:62`) ofrece una bandera 0/1 sobre
  `UInt32` con `acquire/release`; cubre el uso booleano de `AtomicFlag` para
  nuevas interfaces, pero **no** el `set_value`/`raw` de 64 bits.
- No existe un contador atómico `fetch_add` en tux-framework; `MpmcQueue` no
  sustituye a `AtomicCounter` (es una cola de valores `UInt64`).

#### 3.2.4 `thread.mojo` — ciclo de vida de hilos y afinidad

- **`StartFn = def(OpaquePtr) thin -> OpaquePtr`** (`thread.mojo:42`):
  contrato de envío: función no capturadora y no lanzadora (pthread no tiene
  canal de excepciones).
- **`ThreadHandle(Movable)`** (`thread.mojo:51-196`): wrapper owner de
  `pthread_t` (`UInt64`); no es `Copyable`.
  - `spawn[start](arg) raises -> ThreadHandle` (`:71`): `pthread_create` con
    atributos NULL (joinable, pila por defecto).
  - `join(mut self) raises` (`:108`): idempotente; pone el id a 0 tras éxito.
  - `detach(mut self) raises` (`:128`): libera el hilo sin espera.
  - `is_joinable()` (`:147`).
  - `pin_to_cpu(cpu) raises` (`:155`): en Linux `pthread_setaffinity_np` con
    `cpu_set_t` de 128 bytes (1024 CPUs); en macOS **no-op documentado**.
- **`pin_current_to_cpu(cpu) raises`** (`:199`): afinidad del hilo actual;
  no re-exportado por `__init__.mojo` (deuda técnica reconocida).
- **`num_cpus() -> Int`** (`:228`): `sysconf(_SC_NPROCESSORS_ONLN)` con
  constantes 84 (Linux) y 58 (Darwin) seleccionadas por `comptime if`;
  devuelve al menos 1.
- **`current_thread_id() -> UInt64`** (`:249`): `pthread_self`.
- **`yield_now()`** (`:260`): `sched_yield`.

**Errores:** todos lanzan `Error` genérico con texto y código POSIX; no usan
`HalError` tipado.

**Correspondencia con tux-framework (avance):**

| Pieza de `thread` | Equivalente en tux-framework | Veredicto |
|---|---|---|
| `num_cpus` | `tux_framework.rt.sched.online_cpus()` (`rt/sched.mojo:127`) | Sustituible directo; ambos `sysconf`, mínimo 1 |
| `pin_current_to_cpu` | `tux_framework.rt.fastclock.pin_to_cpu(cpu) raises HalError` (`rt/fastclock.mojo:322`) | Sustituible con adaptación de error (macOS `not_supported` vs no-op) |
| `ThreadHandle.pin_to_cpu` | `pin_to_cpu` sólo pincha al hilo llamador; no al hilo objetivo | Sustituible parcialmente (pedir que el worker se auto-pinche); o ampliar tux-framework con `pin_thread(tid, cpu)` |
| `current_thread_id` | Sin equivalente público | Conservar/promover |
| `yield_now` | `exec.reactor.cpu_relax()` es hint de CPU (`PAUSE`/`YIELD`), no `sched_yield` | No equivalente semántico; conservar (o añadir wrapper) |
| `ThreadHandle` (`spawn/join/detach`) | Sin equivalente en tux-framework | Conservar/promover |

#### 3.2.5 `mutex.mojo` — mutex y condvar

- **Blobs opacos:** `MUTEX_BYTES = 64`, `COND_BYTES = 64` (`mutex.mojo:36-40`)
  cubren glibc/musl/macOS x86-64 y arm64. Se asignan con `unsafe_alloc[UInt8]`
  y se inicializan a cero; dirección estable entre movimientos.
- **`MutexRef`** (`:80-143`): vista copiable no propietaria; `at(address)`,
  `address()`, `lock()`, `unlock()`, `try_lock() -> Bool`,
  `with_lock[body: def(OpaquePtr) thin -> None](ctx)`.
- **`Mutex`** (`:149-228`): owner `Movable`; `__init__`/`__deinit__` con
  `pthread_mutex_init/destroy`; `address()`, `ref()`, `lock`, `unlock`,
  `try_lock`, `with_lock`.
- **`CondVarRef`** (`:235-276`): `at(address)`, `wait(mutex: MutexRef)`,
  `signal()`, `broadcast()`.
- **`CondVar`** (`:279-345`): owner `Movable`; `address()`, `ref()`, `wait`,
  `signal`, `broadcast`.
- **Decisión explícita:** no existe guard RAII de bloqueo, porque Mojo destruye
  valores en su último uso y un destructor que desbloquea produciría un bug
  silencioso; se usa `lock()`/`unlock()` explícito o `with_lock` con cuerpo
  `thin` no lanzador (`mutex.mojo:19-27`, `:131-143`).
- **Riesgos:** los retornos de `lock/unlock/wait/signal/broadcast` se ignoran;
  `wait` admite despertares espurios (contrato POSIX); no hay espera temporizada
  en la API (el pool de PostgreSQL la implementa directamente con
  `pthread_cond_timedwait` y `clock_gettime` en
  `postgres/pool/pool.mojo:213-255`).

**Correspondencia con tux-framework (avance):** no existe `Mutex`/`CondVar` en
tux-framework. `SeqLock` y `SnapshotAB` (`exec/queue.mojo`) no ofrecen exclusión
mutua general; `Reactor.wait_flag`/`park_ns` ofrecen espera/despertar pero no se
integran atómicamente con un mutex; `Event` atómico cubre banderas 0/1. **Veredicto:
conservar/promover; usar `SeqLock`/`SnapshotAB` sólo para datos de lectura
mayoritaria/snapshots, y `Event` para parada.**

#### 3.2.6 `parallel.mojo` — `parallel_for`, `spawn_n`, `ThreadGroup`

- **Tipos de tarea:** `WorkFn = def(Int, OpaquePtr) thin -> None` (`:112`) y
  `TaskFn[T: AnyType] = def(Int, mut T) thin -> None` (`:116`). Regla: `thin`
  y no lanzador; fallos al llamador vía celda de error en `ctx` con
  `AtomicFlag` (documentado y probado).
- **`ThreadGroup`** (`:131-200`): `Movable, Sized`; `List[ThreadHandle]`;
  `append`, `join_all` (intenta unir todos antes de relanzar el primer error),
  `pin_all` (hilo `i` a CPU `i % num_cpus()`; no-op en macOS).
- **`spawn_n[start](n, ctx, stride=0)`** (`:214-255`): lanza `n` hilos con
  `ctx + i * stride`; si falla a mitad, une lo ya iniciado antes de propagar.
- **`parallel_for` opaca** (`:277-335`): reparte `[0, n_tasks)` entre
  `min(n_tasks, num_workers o num_cpus())` hilos. Cabecera heap de 3 celdas de
  64 bits (`_PAR_CELLS = 3`, `:121-125`): contador, `n_tasks`, puntero de
  usuario. Cada worker toma índices con `AtomicCounter.fetch_add(1)` (cola
  dinámica, un RMW por tarea); el hilo llamador no ejecuta tareas y hace
  `join_all` antes de liberar la cabecera. `n_tasks <= 0` no hace nada.
- **`parallel_for` tipada** (`:345-375`): recibe `ref[origin] state: T` y lo
  pasa como `mut T` a cada tarea; el estado es argumento, vive durante toda la
  llamada y un enlace inmutable/temporal se rechaza; el erased `void *` se
  reconstruye en `_typed_worker` (`:338-343`).
- **Límites/notas:** no verifica seguridad de datos de `T`; `n_tasks` grandes
  con tareas triviales sufren contención en el contador; el `ctx` debe sobrevivir
  a la llamada (el join al final lo garantiza para el estado argumentado; el
  formulario opaco exige que el llamador mantenga vivo el puntero).

**Correspondencia con tux-framework (avance):** no hay primitiva de creación de
hilos ni `parallel_for` en tux-framework. `HalExecutor` es un planificador de un
solo hilo con anillo fijo de 64 ranuras y `TaskKind` cerrado (`none`,
`event_wait`, `graph_replay`, `noop`), no un pool de hilos. `max.algorithm.parallelize`
pertenece a MAX y está prohibido en el componente nativo
`tux-framework`/`tux_framework_common` por la regla de aislamiento. **Veredicto:
conservar/promover; no sustituir por `HalExecutor` ni `max.algorithm`.**

#### 3.2.7 `pool.mojo` — `WorkerPool` y `TypedPool`

- **Contratos:** `WorkerFn = def(Int, OpaquePtr, AtomicFlag) thin -> None`
  (`:129`) y `PoolTaskFn[T] = def(Int, mut T, AtomicFlag) thin -> None` (`:138`).
  La parada es cooperativa mediante la bandera atómica; no preempta un worker
  bloqueado en syscall (documentado: requiere mecanismo de despertar en el
  bloqueo).
- **Cabecera compartida:** `_POOL_CELLS = 3` (`:150-156`) en una única
  `unsafe_alloc[Int64]`: contador de índice, celda de parada, puntero de
  contexto; liberada sólo tras los joins.
- **`WorkerPool`** (`:176-364`): `start[work](n, ctx)` (`:205`, valida `n >= 1`)
  y sobrecarga `start(ctx)` con `num_cpus()` (`:253`); `num_workers`,
  `stop_flag()` (vista), `request_stop()` (release-store 1), `is_stopping()`,
  `join()`, `shutdown()` (`request_stop + join`), `pin_all()`;
  `__deinit__` hace stop + join + free (absorbe errores de join).
- **`TypedPool[T, origin]`** (`:385-557`): envuelve `WorkerPool` y guarda
  `Pointer[T, origin]`; el origen viaja en el tipo para impedir que `state` se
  destruya antes que el pool. Métodos delegados con los mismos nombres y
  firmas, más `state() -> ref[origin] T`.
- **Alcance deliberado:** no hay cola, planificador ni tipo de tarea: lo que el
  worker consume (canal, socket, FFI `next()`) es responsabilidad del llamador a
  través de `ctx`.
- **Riesgos conocidos:** un worker que no consulta la bandera cuelga `join()`;
  un worker bloqueado en syscall no ve la parada hasta retornar; si una libc
  futura tiene `pthread_mutex_t`/`pthread_cond_t` > 64 B, el blob fijo se
  desbordaría (cota documentada, sin comprobación de compilación).

**Correspondencia con tux-framework (avance):** sin equivalente directo.
`HalExecutor` no crea hilos ni soporta callbacks arbitrarios; `Reactor` es un
mecanismo de espera por hilo, no un pool. `Event` puede sustituir la bandera de
parada 0/1 de forma opcional; `rt.fastclock.pin_to_cpus`/`pin_to_cpu` y
`rt.policy` pueden enriquecer la afinidad/prioridad si se requiere tiempo real.
**Veredicto: conservar/promover; usar `Event` y `rt` como mejoras opcionales.**

#### 3.2.8 Pruebas y garantías de `threads`

- `threads.mojo/tests/test_threads.mojo`: **44** funciones `test_*` (spawn/join,
  detach, afinidad, atómicos, mutex, condvar, `parallel_for` opaco y tipado,
  patrón de celda de error, asignador bajo hilos, `WorkerPool`, `TypedPool`,
  estrés ligero), 1 062 líneas.
- `threads.mojo/tests/stress_threads.mojo` (448 líneas) y
  `tests/run_stress.sh`: barrido de 1/2/4/10/64 trabajadores, 50 pools
  arrancados/parados (alternando `shutdown()` y drop), 50 rondas de
  `parallel_for`, contador bajo contención, watchdog POSIX-sh y veredicto por
  búsqueda de `WARNING: ThreadSanitizer`/`ERROR: AddressSanitizer`/`ERROR: LeakSanitizer`.
- Matriz de sanitizers documentada: `stress-tsan` en macOS, `stress-asan` en
  Linux (limitaciones del toolchain en el otro SO).
- Invariantes de diseño: `ThreadHandle` no copiable; `Mutex`/`CondVar` owners
  movibles; `TypedPool` ata el origen; release/acquire en flag y contador;
  bitsets/estructuras alineadas.

**Valor de estos tests:** son un contrato de corrección de concurrencia que
debe preservarse íntegramente en la migración (no son tests de detalle; cubren
carreras, visibilidad de memoria y vida útil).

#### 3.2.9 Compatibilidad actual de `threads`

- Plataformas declaradas: `linux-64`, `osx-arm64`; CI en ambos.
- Símbolos pthread resueltos con `external_call` (sin `dlopen`, sin shims C),
  disponibles en `libSystem` (macOS) y en `libc` glibc ≥ 2.34 (Linux).
- Sin dependencias de MAX; encaja conceptualmente en modo Mojo-only.
- Uso de `@always_inline` (60 apariciones) y de `compat/threads_compat.mojo`
  (`comptime Cell = Atomic[Int64]`) son incompatibilidades con las reglas
  actuales de tux-framework que deben corregirse en la promoción.

### 3.3 Resto de `dbbridge`: fachada, núcleo, FFI, pool y adaptadores

#### 3.3.1 Inventario por archivo (paquete `dbbridge/`)

| Archivo | Líneas | Propósito / símbolos públicos clave |
|---|---:|---|
| `__init__.mojo` | 55 | Re-exporta fachada pública: `Connection`, `Transaction`, `ConnectionStats`, `connect`, `resolve_backend`, `Backend`, `DbError`, `DbErrorKind`, `EngineConfig`, `IsolationLevel`, `Params`, `QueryOptions`, `Result`, `ResultIterator`, `Row`, `Value`, `empty_result`, `make_result`, `quote_identifier`, `redact_dsn`, `translate_placeholders`, `validate_sql`, `available_backends`, `backend_from_env`, `detect_backend_from_dsn`, `mariadb_available`, `postgres_available`, `sqlite_available`, `Pool`, `PoolConfig`, `PoolStats` |
| `connection.mojo` | 963 | Fachada uniforme y timeout con hilo timer; `Connection`, `Transaction`, `ConnectionStats`, `connect` (3 sobrecargas), `resolve_backend`; uniones `_ConnImpl`/`_TxImpl`; `_timeout_thread`/`_spawn_timeout` |
| `core/__init__.mojo` | 29 | Re-exports del núcleo sin FFI ni drivers |
| `core/bytes.mojo` | 67 | Copia SIMD de bytes: `copy_bytes_into`, `copy_bytes_to_list`, `copy_span_to_list` |
| `core/config.mojo` | 191 | `EngineConfig` (backend, DSN, host, puerto, usuario, contraseña, base, socket, timeouts, factories `for_sqlite/for_postgres/for_mysql/auto`, `with_backend`, `with_credentials`, `redacted_dsn`, `Writable`) |
| `core/dialect.mojo` | 278 | `quote_identifier`, `translate_placeholders` (PostgreSQL `?`→`$n` respetando literales/identificadores/comentarios/`$tag$`), `validate_sql`, `redact_dsn` |
| `core/options.mojo` | 30 | `QueryOptions(max_rows=0, timeout_ms=0)` (normaliza negativos a 0) |
| `core/params.mojo` | 173 | `Params` encadenable (`int64/int32/int/uint64/float64/float32/text/blob/bool/null`, `__len__`, `is_empty`, `value`, `values`) |
| `core/result.mojo` | 946 | `Row`, `Result`, `ResultIterator`, `make_result`, `empty_result`; accesores tipados por índice/nombre (`int64/int32/float64/text/bool/blob/opt_*`, `get`, `is_null`, `write_to`), `limit_rows` |
| `core/types.mojo` | 372 | `Backend`, `IsolationLevel`, `DbErrorKind`, `DbError`, `Value`; helpers de `DbError` (`format`, `to_error`, predicados) |
| `ffi/__init__.mojo` | 14 | Re-exports de detección |
| `ffi/detection.mojo` | 187 | `sqlite_available`, `postgres_available`, `mariadb_available`, `available_backends`, `detect_backend_from_dsn`, `backend_from_env`; sondeo `OwnedDLHandle` cacheado en `_Global` (`_probe_availability`) |
| `pool/__init__.mojo` | 3 | Re-exports del pool |
| `pool/pool.mojo` | 225 | `PoolConfig`, `PoolStats`, `Pool` (un consumidor; LIFO `List[Connection]`; `acquire`/`release`/`close`/`idle_count`/`created_count`/`stats`; agotamiento → `DbErrorKind.timeout` sin espera real) |
| `drivers/__init__.mojo` | 1 | Docstring de capa |
| `drivers/{sqlite,postgres,mariadb}/__init__.mojo` | 16 cada uno | Re-exportan 12 funciones internas de adaptador |
| `drivers/sqlite/adapter.mojo` | 302 | Adaptador SQLite: `_sqlite_path`, `_map_sqlite_error`, conversión `Params`/`Result`/`Value`, `_open_connection`, `_execute/_query/_begin/_tx_*` |
| `drivers/postgres/adapter.mojo` | 281 | Adaptador PostgreSQL: `_map_postgres_error` (SQLSTATE), `_to_postgres_params`, `_convert_result` por OID, `_open_connection` (DSN o `ConnectionConfig`), `_execute/_query/_begin/_tx_*`, `SET TRANSACTION ISOLATION LEVEL` |
| `drivers/mariadb/adapter.mojo` | 273 | Adaptador MariaDB: `_sqlstate_class`, `_map_mariadb_error` (SQLSTATE+errno), `_to_mariadb_params`, `_convert_result`, `_open_connection` (DSN o `ConnectionConfig`), `_execute/_query/_begin_with_isolation/_tx_*` |

#### 3.3.2 Comportamiento transversal y acoplamientos observados

1. **Timeout por consulta (`connection.mojo:114-172`, `509-565`):** crea un hilo
   `ThreadHandle` efímero por consulta con `timeout_ms > 0` (excepto MariaDB,
   que devuelve objetivo `.none()` y se ignora), una `List[Int64]` de 1 celda
   para el flag atómico, `usleep(1000)` cada iteración y llamada a
   `interrupt()` (SQLite) o `cancel()` (PostgreSQL) al vencer; tras la consulta
   marca el flag (relaxed), hace `join()` y propaga resultado/error.
2. **Contadores y diagnóstico:** `Connection` mantiene `_statements`,
   `_queries`, `_rows_returned`, `_errors`, `_last_error`, `_last_insert_id`.
   No hay logging ni histograma; `ConnectionStats` es una instantánea.
3. **Resultados/valores:** `Row`/`Result` usan `ArcPointer` para compartir datos
   inmutables (`core/result.mojo:29-34`, `163-672`, `675-867`); `Row` sobrevive
   a `Result` y a la conexión. `ResultIterator` itera sin copiar el contenido.
   `Value` es unión `null/integer/real/text/blob` (`core/types.mojo:308-372`).
4. **Parámetros:** `Params` posee `List[Value]`; los adaptadores acceden
   directamente a `params._values` (campo privado) para evitar copias; hay
   acoplamiento fuerte y documentado (`INFORME_MEJORAS.md` §5.4).
5. **Detección:** `_probe_availability` corre una vez por proceso mediante
   `std.ffi._Global`; `_any_loadable` prueba `OwnedDLHandle(path, RTLD.NOW)` y
   lo libera (`ffi/detection.mojo:45-102`). Comparte listas de candidatos con
   `postgres/mariadb` (`library_candidates`, sonames).
6. **Pool portable:** no es thread-safe (sin `Mutex`/`Atomic`), LIFO con `List`;
   descarta conexiones cerradas y, opcionalmente, hace `ping()` en `acquire`
   (`validate_on_acquire`); si está lleno lanza `timeout` inmediatamente sin
   espera. No rastrea conexiones prestadas ni valida pertenencia/backend.
7. **Errores propios:** `DbError(kind, message, sql, native_code)` con
   `DbErrorKind` (`connection`, `syntax`, `constraint`, `not_found`,
   `type_mismatch`, `timeout`, `deadlock`, `transaction`, `permission`,
   `invalid_parameter`, `unsupported`, `unknown`) y predicados
   `is_constraint_violation`, `is_connection_error`, `is_retryable`.
   `DbError.to_error()` devuelve `Error(format())`.
8. **Dialecto:** `translate_placeholders` sólo transforma en PostgreSQL; en
   SQLite/MySQL valida y devuelve copia de la sentencia; `validate_sql` rechaza
   NUL y sentencias vacías (`DbErrorKind.invalid_parameter`).
9. **Credenciales:** `redact_dsn` enmascara contraseña en `write_to`; no hay
   borrado seguro de secretos en memoria.

### 3.4 Los tres drivers en detalle

#### 3.4.1 SQLite (`sqlite/`, 17 archivos, 4 343 líneas)

- **FFI en compilación:** `sqlite/core/ffi.mojo` envuelve 33 símbolos de
  `libsqlite3` con `std.ffi.external_call`; requiere enlazar `libsqlite3`
  (`-Xlinker` y rpath) porque `mojo run` (JIT) no lo materializa. No usa
  `dlopen`.
- **Tipos y configuración:** `ResultCode`, `ExtendedCode`, `StorageClass`,
  `OpenFlag`/`OpenFlags`, `JournalMode`, `Synchronous`, `ConnectionConfig`
  (path, read_only, create, uri, no_mutex, busy_timeout_ms, foreign_keys,
  journal_mode, synchronous, extended_result_codes), `SqliteError`, `Value`.
- **Sesión y statements:** `Connection` comparte `ArcPointer[_Database]` y
  `ArcPointer[_StmtCache]` (caché de hasta 16 statements preparados, búsqueda
  lineal). `Statement` es público y reutilizable; `_run` materializa todas las
  filas en `List[Value]` y construye `_Table`/`Result`/`Row` compartidos.
- **Transacciones:** `Transaction` RAII con `BEGIN DEFERRED/IMMEDIATE/EXCLUSIVE`,
  rollback en `__deinit__`, savepoints validados con `[A-Za-z0-9_]+`.
- **Pool:** no existe pool dentro de `sqlite/`; sólo caché de statements.
- **Errores:** mapeo de `SQLITE_*` a `SqliteError`; predicados de restricción/
  transitorio.
- **Riesgos observados:** `_StmtCache` se muta a través de `ArcPointer` sin lock
  (si dos copias de `Connection` se usan en hilos distintos, hay carrera);
  `sqlite3_column_text` usa `String(unsafe_from_utf8=...)` sin validar UTF-8.

#### 3.4.2 MariaDB/MySQL (`mariadb/`, 14 archivos, 2 886 líneas)

- **Carga dinámica:** `mariadb/core/_dlopen.mojo` busca `libmariadb.so.3`
  (Linux) / `libmariadb.3.dylib` (macOS) en `$CONDA_PREFIX/lib`,
  `$CONDA_PREFIX/lib/mariadb`, directorio del ejecutable, `../lib` y nombre
  desnudo; `_ffi.mojo` resuelve 37 símbolos con `OwnedDLHandle` en `_Global` y
  replica ABI `MysqlBind` (112 B) y `_MysqlFieldPrefix` (120 B) con
  `comptime assert` de `size_of`.
- **Ejecución:** `_exec.mojo` implementa `mysql_init`/`mysql_real_connect`,
  timeouts opcionales (`MYSQL_OPT_*_TIMEOUT`), protocolo binario de sentencias
  preparadas (`stmt_init/prepare/bind/execute/fetch/close`). **No hay `Statement`
  público ni caché**; cada ejecución prepara y cierra.
- **Tipos:** todas las columnas se enlazan como `MYSQL_TYPE_STRING`; `_decode_value`
  convierte a `Value` según `FieldInfo.type`; enteros/reales se parsean desde
  texto (revisión de truncación `101` ya corregida en fase 2 de mejoras).
  Parámetros: enteros/float nativos (`MYSQL_TYPE_LONGLONG`/`DOUBLE`), texto/blob.
- **Conexión/transacciones:** `Connection` con `ArcPointer[_ConnCell]` (sin
  lock); `Transaction` RAII con `START TRANSACTION`/`COMMIT`/`ROLLBACK` vía SQL
  y savepoints validados; `begin_with_isolation` concatena SQL de aislamiento
  sin validar (entrada controlada por enum).
- **Pool:** no existe pool dentro del paquete; se usa el pool portable.
- **Errores:** `MysqlError(errno, sqlstate, message, sql)` y predicados
  (unique/deadlock/retryable/connection) por clase SQLSTATE/errno.

#### 3.4.3 PostgreSQL (`postgres/`, 19 archivos, 8 691 líneas)

- **Carga dinámica:** `postgres/core/_dlopen.mojo` (casi idéntico a MariaDB)
  busca `libpq.so.5` / `libpq.5.dylib`; `_ffi.mojo` resuelve 37 símbolos en
  `LibpqFFI` con `OwnedDLHandle` (flags `RTLD.NOW | RTLD.GLOBAL | RTLD.NODELETE`)
  y `_Global`. Motivo documentado: el enlace en compilación falló con JIT en
  Linux y conda-forge provee OpenSSL/krb5/LDAP.
- **Ejecución:** `Connection`/`Statement`/`Transaction` comparten
  `ArcPointer[_ConnCell]`; `Connection` acepta conninfo/URI de libpq o
  `ConnectionConfig`; `prepare`/`execute_prepared`/`query_prepared`; COPY
  (`CopyIn`/`CopyOut`) y codec texto/CSV (`CopyEncoder`/`CopyDecoder`,
  `decode_row`, `split_rows`).
- **Resultados:** `Result` es dueño del `PGresult` (`PQclear` en `__deinit__`),
  celdas on-demand (`PQgetisnull`/`PQgetvalue`), `Row` snapshot bajo demanda;
  protocolo **solo texto** (`resultFormat=0`, `PQexecParams`/`PQexecPrepared`).
- **Tipos:** OIDs y códec `types/text.mojo` (bool, ints, floats, bytea, fechas/
  timestamps con algoritmo Hinnant, UUID/JSON/texto como `String`); `Params` en
  tres listas paralelas (`_values`, `_nulls`, `_oids`).
- **Pool thread-safe (`postgres/pool/pool.mojo`, 1 312 líneas):**
  `PoolConfig` (`max_size=10`, `min_idle=0`, `acquire_timeout_ms=5000`,
  `max_lifetime_ms=1_800_000`, `max_idle_ms=600_000`, `on_return`,
  `validate_on_checkout`), `PoolStats`, `_PoolState` con `Mutex`/`CondVar` del
  tin `threads`, `Lease` RAII, `PoolRef`, `ConnectionPool`; `_cond_wait` usa
  `clock_gettime` + `pthread_cond_timedwait` por `external_call` y
  `unsafe_alloc[Int64](2)` por espera con timeout; `reap()` explícito (sin hilo
  reaper); manejo de handles escapados (`_shares() != 1`), `ROLLBACK`/
  `DISCARD ALL` al devolver, `PQreset` para reciclar.
- **Errores:** `PostgresError` estructurado (severity, sqlstate, message,
  detail, hint, sql) pero las operaciones lanzan `Error` genérico con SQLSTATE
  incrustado; `Connection.last_error()` devuelve `PostgresError` (no
  `Optional`).
- **Deuda:** `_dlopen` duplicado de MariaDB; `_ffi` copia SQL/parámetros a
  `List[UInt8]`; `PQgetCopyData` copia byte a byte; `Row` snapshot copia todas
  las celdas; mensajes `"DEBUG: ..."` en pool; `unsafe_alloc` en ruta de espera.

### 3.5 Duplicaciones entre drivers (evidencia)

| Bloque duplicado | Ubicaciones | Oportunidad |
|---|---|---|
| Carga `dlopen` (`executable_dir`, `library_candidates`, `find_library`, `open_library`) | `mariadb/core/_dlopen.mojo` y `postgres/core/_dlopen.mojo` (casi idénticos; el docstring de PG lo reconoce) | Unificar en una utilidad de carga dinámica |
| Resolución `dlsym` + `_cstr_to_string` / `_c_string` | `mariadb/core/_ffi.mojo:196-215`, `postgres/core/_ffi.mojo:210-238` y helpers de cadenas | Utilidad FFI común |
| Selección de soname por SO y carga perezosa `_Loaded`/`_Global` | `mariadb/core/_ffi.mojo:218-258, 705-759`, `postgres/core/_ffi.mojo:241-252, 1161-1211` | Macro/estructura común de carga perezosa |
| Copia SIMD de bytes | `sqlite/core/bytes.mojo`, `postgres/core/bytes.mojo`, `mariadb/query/result.mojo`, `dbbridge/core/bytes.mojo` | `tux_framework_common.memory.Buffer` + una utilidad de copia |
| Unión `Value` (celda) | `sqlite/types/value.mojo`, `mariadb/query/result.mojo` | Mantener DOM; compartir helpers de conversión |
| `Params` encadenable | Los tres drivers y `dbbridge/core/params.mojo` | Base común + adaptadores |
| Accesores `Row`/`Result` | Los tres drivers y `dbbridge/core/result.mojo` | Contrato común y adaptadores; reducir copias |
| Validación de identificadores `[A-Za-z0-9_]+` | `sqlite/session/transaction.mojo`, `mariadb/session/transaction.mojo` | Utilidad única |
| Guardas transaccionales RAII | `sqlite`, `mariadb`, `postgres` | Patrón común parametrizado |
| Mapeo de errores/SQLSTATE/predicados | `sqlite/types/errors.mojo`, `mariadb/types/errors.mojo`, `postgres/types/sqlstate.mojo`, adaptadores | Base de clasificación + tablas por motor |
| Estado compartido de conexión (`_Database`/`_ConnCell`) | SQLite/MariaDB/PostgreSQL | Abstracto común con lock/lease opcional |

---

## 4. Capacidades nativas de tux-framework relevantes

Inventario resumido de las piezas que pueden sustituir o complementar
funcionalidades de `dbbridge`/`threads`. Las firmas son las del código actual.

### 4.1 Concurrencia y ejecución (`src/tux_framework/exec/`)

| Capacidad | Símbolos clave | Semántica / uso | Límites y notas para dbbridge |
|---|---|---|---|
| Cola MPMC lock-free | `MpmcQueue.init_memory(region, capacity) -> raises HalError`, `push(UInt64)->Bool`, `pop()->Optional[UInt64]`, `capacity_elems` (`exec/queue.mojo:31-107`) | Cola Vyukov sobre memoria externa alineada; `capacity` potencia de 2; `push/pop` acquire/release | Sólo `UInt64` (índices, handles); memoria del llamador; capacidad fija; sin espera (sondear/reactor) |
| Seqlock | `SeqLock.init_memory(region)`, `read_begin/read_retry`, `write_begin/write_end`, `sequence` (`queue.mojo:109-146`) | Escritor único + lectores optimistas | No es mutex; no valida tamaño de región; no servidor de múltiples escritores |
| Doble búfer A/B | `SNAPSHOT_HDR_BYTES=16`, `SnapshotAB.init_memory(region, buf_bytes)`, `active_index`, `buffer_ptr`, `write(ptr,len)`, `read_begin/read_retry` (`queue.mojo:149-243`) | Publicación atómica de snapshot (lectura mayoritaria/recarga caliente) | Validación de `size`; copia en bloques de 8 B; escritor único; requiere memoria propia |
| Evento | `Event(ready, flag_addr)`, `query()`, `record()`, `signal()`, `completed()`, `pending()`, `from_atomic_addr(addr)`, `flag_addr()`, `is_atomic()` (`exec/event.mojo:18-73`) | Bandera 0/1 inline o en `UInt32` atómico (acquire/release) | `wait()` no bloquea; semántica 0/1 (`record` guarda 1); no sustituye `AtomicFlag.set_value` |
| Planificador determinista | `HalExecutor.create(rt)`, `submit_event_wait`, `submit_graph_replay`, `submit_noop`, `poll_once`, `poll_all`, `wait_slot`, `cancel_slot`, `reap`, `shutdown`, `replay_graph_exec`; constantes `MAX_INFLIGHT_TASKS=64`, `SLOT_ALIGN=64/128`, `TASK_RING_BYTES=4096/8192`; enums `TaskState`, `TaskPriority`, `TaskKind={none,event_wait,graph_replay,noop}`, `TaskResult` (`exec/executor.mojo:49-744`) | Anillo fijo de 64 ranuras, máscaras 64 bits con `cttz`/`ctpop`, watchdog WCET, cuarentena, `constant_time`, afinidad P-Core/NUMA, reactor nativo | **No thread-safe**; un hilo propietario; sin callbacks arbitrarios; no crea hilos; requiere `Runtime`; `submit_*` devuelve `-1` si lleno |
| Tarea/Stream/Grafo | `Task[T]` (`exec/task.mojo:7-35`), `Stream` (`stream.mojo:20-103`), `CommandGraph`/`CommandNode` (`graph.mojo:21-201`), `MAX_GRAPH_NODES=32` | Resultado diferido, grafos CPU deterministas (`map_f32`, `reduce_f32`, `crc32c`, `crc`, `generic`) | `Task.wait` no bloquea (falla si pending); grafo CPU determinista, no offload GPU; no aplica a SQL |
| Reactor e intrínsecos | `Reactor.create(caps, allow_io_uring=True)`, `notify`, `park_ns`, `poll_fd`, `wait_flag(flag_addr, budget_cycles, clock, allow_park=True)`, `describe`, `SPIN_BUDGET_CYCLES=4000`, `PARK_SLICE_NS=50_000`, `read_hw_cycles`, `cpu_relax` (`exec/reactor.mojo:39-878`) | Espera de 3 etapas (instantáneo, micro-spin, park) sobre Linux `io_uring→epoll→busy`, macOS `kqueue`; `poll_wait` por `poll(2)` | Objeto `Reactor` no thread-safe para mutación concurrente; `notify` despierta a otro hilo; `park_ns` en Linux granularidad ms; crear Reactor por consulta tiene coste de fds |
| Corrutinas | `await_event`, `await_join`, `await_race`, `run_await_*`, `AwaitOutcome`, `event_word(s)` (`exec/coro_ops.mojo:63-476`) | Fachadas estables de espera (implementación `__async/__await` confinada a ese archivo) | No usar tokens `__async`/`__await` fuera de `coro_ops.mojo`; `await_join` aplica presupuesto por evento |
| Otros | `first_set_bit`, `popcount64` (`executor.mojo:55-70`) | Intrínsecos LLVM `cttz`/`ctpop` | Útiles para bitsets de pool/slots |

### 4.2 Memoria, pools y copias

| Capacidad | Símbolos clave | Notas para la sustitución |
|---|---|---|
| Vista tipada + SIMD | `Buffer[dtype, space]` con `unsafe_ptr`, `len`, `memory_space`, `copy_from(src)`, `fill(value)`, `bump_version` (`tux_framework_common/memory/buffer.mojo:20-109`) | Sustituye copias ad-hoc (`copy_bytes_into`, `copy_bytes_to_list`, `_copy_bytes_from`) y rellenos; `copy_from` usa `vectorize[w, unroll=4]`; no es propietario (quien asigna es arena/pool) |
| Arena bump | `Allocator` trait, `ArenaAllocator(capacity, alignment=64)`, `allocate`, `deallocate` (no-op), `allocate_buffer`, `reset`, `allocate_unchecked`, `used_bytes`, `capacity_bytes` (`tux_framework_common/memory/arena.mojo:17-110`) | Ideal para buffers temporales por consulta (SQL traducido, parámetros, cadenas NUL, celdas de resultados); **no thread-safe**; alineación mínima 64 B; sin liberación individual |
| Pool de slots fijos | `BufferPool(slot_bytes, num_slots<=64)`, `MAX_POOL_SLOTS=64`, `POOL_ALIGN=64/128`, `try_acquire`, `acquire`, `acquire_buffer`, `release`, `release_buffer`, `reset`, `prefault`, `available`, `in_use`, `alignment`, `capacity_bytes` (`tux_framework/memory/pool.mojo:20-178`) | Modelo/implementación para buffers temporales (filas/params/COPY), **no** para objetos `Connection`; no thread-safe; máxima 64 slots; doble liberación no se detecta |
| Zero-copy | `ZeroCopyInfo.probe()`, `DmaBufAllocator`, `UnifiedAppleAllocator`, `to_buffer` (`tux_framework/memory/zerocopy.mojo:41-346`) | No aplica a motores de BD cliente; útil sólo si se añadiera pipeline de datos GPU/CPU |
| Hash rápido | `simd_hash(data, n) -> UInt32` (`tux_framework/sys/datapath.mojo:13-38`) | Candidato para clave de caché de sentencias preparadas / deduplicación de SQL (no criptográfico) |

### 4.3 Tiempo real y tiempo

| Capacidad | Símbolos clave | Notas |
|---|---|---|
| Reloj calibrado | `TscClock.from_freq`, `calibrate(window_ns)`, `cycles_to_ns`, `delta_ns`, `ns_to_cycles`; `read_tsc` (`rt/fastclock.mojo:32-111`) | Sustituye `perf_counter_ns`/`clock_gettime` en pool y timeout; calibrar en arranque |
| Histograma | `LatencyHistogram` (`record`, `min_ns_observed`, `mean_ns`, `stddev_ns`, `spike_count`, `p50_ns`, `p99_ns`, `p999_ns`, `wcet_ns`; `BUCKET_NS=25`, `HIST_BUCKETS=4096`) (`fastclock.mojo:132-235`) | Añade métricas p50/p99/WCET a consultas y adquisiciones; **no thread-safe** (uno por hilo/pool) |
| Watchdog | `Watchdog.create(timeout_ns)`, `kick(now_ns)`, `elapsed_ns(now_ns)`, `expired(now_ns)`; `heartbeat_expired` (`fastclock.mojo:116-123, 238-261`) | Sustituye contadores de iteraciones `usleep` por plazo real monotónico |
| Afinidad/bloqueo | `pin_to_cpu(cpu)`, `pin_to_cpus(cpus, count)`, `mlock_all(flags)`, `affinity_cpu_mask`, `affinity_mask_for_cpus` (`fastclock.mojo:264-360`) | `pin_*` actúan sobre el hilo llamador; Linux `sched_setaffinity`, macOS `not_supported`; `mlock_all` macOS `-1` |
| CPUs/aislamiento | `CpuList`, `parse_cpu_list`, `online_cpus()`, `isolated_cpus()`, `cpu_is_isolated`, `set_fifo_current(priority)` (`rt/sched.mojo:23-167`) | `online_cpus` sustituye `threads.num_cpus`; `set_fifo_current` útil para hilos RT |
| Política RT | `RtSupport`, `RtMode`, `RtClass`, `KernelRtInfo`, `CorePlan`, `RtBinding`, `parse_kernel_rt`, `detect_kernel_rt`, `plan_cores`, `rt_priority`, `requires_dedicated_core`, `select_cpu`, `effective_mode`, `bind_current`, `bind_rt` (`rt/policy.mojo:42-518`) | Mejora opcional para workers de BD con requisitos RT; degradación segura; macOS QoS `USER_INTERACTIVE` |
| TDMA/token bucket | `TokenBucket`, `TdmaCycle` (`rt/tdma.mojo:17-195`) | Limitación de tasa/backpressure opcional; no sustituye mecanismos actuales |

### 4.4 Sistema, contratos, logging y errores

| Capacidad | Símbolos clave | Notas |
|---|---|---|
| Logger | `Logger(module_name, min_level)`, `from_verbose`, `would_emit`, `emit`, `debug/info/warn/error` (`sys/log.mojo:14-69`); `LogLevel`, `LogSink`, `format_log` (`contracts/logging.mojo:7-63`) | Sin logging actual en dbbridge; usar `would_emit()` antes de construir `String`; escribe por `write(2)` a stderr; sin lock |
| Señales | `StopWatcher.create/pending/last_signal/close`, `install_sigpipe_ignore`, constantes `SIGNAL_*` (`sys/signals.mojo:17-129`) | Apagado ordenado de servicios con pool; un watcher por proceso (fd global 200) |
| FS | `path_exists`, `read_text_or_empty`, `read_proc_or_sys` (`sys/fs.mojo:7-23`) | Sustituye `std.os.path.exists` en detección; lecturas sysfs |
| Errores | `HalError(kind, detail, device)`, `HalErrorKind` (`contracts/errors.mojo:4-29`) | Tipos distintos de `DbError`; usar en fronteras del framework, no forzar sustitución de `DbError` |
| Config | `Config.auto/with_policy/with_prefer/with_budget_ns/as_realtime`, `PlacementPolicy` (`contracts/config.mojo:7-44`) | `budget_ns`/`realtime` para presupuestos de espera/offload; no sustituye `EngineConfig` de BD |
| Dominio/capacidades | `Arch`, `OS`, `DeviceKind`, `BackendId`, `Vendor`, `MicroArch`, `MemorySpace`, `MemorySpaceMask`, `CapabilitySet`, `DeviceDescriptor`, `DeviceGraph`, `Runtime.discover/refresh/diagnose/quarantine_device` | `BackendId` es de hardware (CPU/GPU), **no** sustituye `dbbridge.Backend`; `Runtime.discover()` es el único punto de detección de hardware del framework |
| Telemetría | `Telemetry`, `TelemetrySnapshot`, `begin_cycles`, `elapsed_cycles`, `ENABLE_TELEMETRY` (`core/telemetry.mojo:23-256`), `stats`/`telemetry_enabled` (`api/hal.mojo`) | Contadores por `OpId/Tier/BackendId` (enum cerrado de operandos); coste cero sin `-Dtux_framework_TELEMETRY=true`; no thread-safe; útil para medir ciclos de consultas si se amplía o vía `LatencyHistogram` |
| Almacenamiento | `WalWriter`, `wal_replay_count`, `golden_save/load/crc`, `record_crc` (`storage/resilience.mojo:30-392`) | WAL con CRC-32C y golden image atómica; no es un pool/DB cliente; útil para cache/checkpoint local si se añade |
| Wire | `write/read_u16/32/64_le`, `crc32_ieee_two_segments` (`wire/pdu_codec.mojo:21-96`) | Serialización LE y CRC sin copia; no aplica a SQL actualmente |
| IPC | `ShmChannel`, `UdsClient`, `UdsServer`, `ShmPage`, `CorertClient` (`ipc/*`) | Sólo si se plantea un broker/proxy de BD entre procesos; hoy in-process |
| CRC/crypto | 112 variantes CRC, AES/VAES/GHASH/SHA/DRBG (`crc/*`, `crypto/*`) | No sustituyen lógica actual de DBBridge; `crypto.params.secure_zero`/DRBG útiles para endurecer credenciales/secretos si se añade; `crc`/`fec` para integridad de WAL/backup |
| Plugin/FFI | `tux_framework_ABI_VERSION=1`, `PluginManifest`, `PluginInfo`, `PluginHooks`, `GenericHooks`, `load_manifest`, `resolve_library_path`, `PluginBackend.load`, `PluginBridge.open` (`plugin/*`, `backend/plugin_bridge.mojo`) | Patrón RAII `OwnedDLHandle`, probe + KAT y resolución de rutas; el ABI de hooks es para dispositivos/aceleradores, **no** para funciones arbitrarias de BD; reutilizar patrón/loader o crear utilidad genérica |

### 4.5 Restricciones invariantes de tux-framework que afectan a la migración

1. **Cero asignación dinámica en rutas de runtime** (`project.md` §3, `check_no_malloc.py`):
   prohibido `malloc/calloc/realloc/free/aligned_alloc/posix_memalign` en `src/`,
   `plugins/`, `sdk/include/`; además la política pide `Array[T, N]`,
   `ArenaAllocator`, sin `List` en caliente. `check_no_malloc.py` sólo busca
   llamadas C; `unsafe_alloc`/`unsafe_free`, `List`, `String`, `ArcPointer` no
   se detectan por regex pero **sí son asignación dinámica** y contradicen la
   política de máximo aprovechamiento.
2. **Detección una sola vez en `Runtime.discover()`**: el dispatch se congela;
   no añadir consultas al sistema ni ramas de ISA en caliente. La detección de
   disponibilidad de motores BD es una sonda de bibliotecas, no de hardware:
   debe mantenerse perezosa y aislada (no debe cargar `libpq`/`libmariadb` en
   `Runtime.discover()` si el usuario no usa BD, para no penalizar el arranque ni
   la compilación selectiva).
3. **Portabilidad Linux/macOS × multi-ISA**: rutas por SO con `comptime if` y
   fallback; ISA con `comptime if is_x86/is_arm/is_riscv`; prohibido `max.*` en
   `tux-framework`/`tux_framework_common`; `tux_framework_gpu` no importa
   `tux_framework`; grafo acíclico.
4. **Errores tipados** `HalError`/`HalErrorKind` en fronteras; `TaskResult` en el
   planificador; nunca `abort` salvo invariante rota; degradación segura.
5. **Alineación** 64 B (128 B Apple Silicon) en descriptores/buffers/ranuras;
   `Array` fijos y `size_of` en tests.
6. **Mojo 1.3**: `def` (no `fn`), `var`, `comptime`, `comptime if/for`,
   `match` exhaustivo, `guard`, `Array[T,N]` (no `InlineArray`), `MutPointer`/
   `ImmPointer`, `@fieldwise_init`, `@align`, `@inline(.always/.never)` (no
   `@always_inline`), `__deinit__(deinit self)` (no `__del__`), traits con `...`
   en métodos requeridos. `check_traceability.py` verifica sintaxis obsoleta y
   frontera de corrutinas.
7. **Compilación selectiva y `-O3`**: todos los scripts/benchmarks/CI usan `-O3`
   explícito; Mojo elabora en programa completo y sólo emite lo alcanzable desde
   `main`; `check_selective_compile.py` compila `examples/map_cpu.mojo` y exige
   ausencia de símbolos de subsistemas no usados (cripto, CRC, IPC, wire,
   executor, GPU nativa, RT, FEC, plugins, UDS). Si `dbbridge` se re-exporta en
   `tux_framework/__init__.mojo`, debe verificarse que no se emiten símbolos de
   BD en esa sonda.
8. **Trazabilidad y documentación**: `check_traceability.py` con `REQUIRED_PATHS`
   (160 rutas actuales), imports resueltos, modularidad; todo módulo/símbolo
   público/suite/comando nuevo debe actualizar `arquitectura-tuxhal.md` y
   `rules/arquitectura-tux-framework.md`, `project.md`, `BUILD.toml`,
   `__init__.mojo`, manuales, especificación, `MODULARIZACION` y guías.
9. **Frontera de corrutinas**: `__async`/`__await` sólo en
   `exec/coro_ops.mojo`; no introducir tokens en módulos nuevos (dbbridge no usa
   corrutinas).
10. **Pruebas**: categorías `unit`, `kat`, `integration`, `constant_time`,
    `conformance`, `arch`, `performance`, `benchmark`, suites con
    `TestSuite.discover_tests[__functions_in_module()]().run()`, `raises` en
    `test_*`; gate `pixi run check`, `pixi run test` (54 actuales),
    `pixi run test-modes`; `build`/`sdk` si toca C/ABI/ejemplos.

---

## 5. Análisis de compatibilidad

### 5.1 Compatibilidad de lenguaje y toolchain

| Aspecto | `dbbridge` / `threads` actual | tux-framework 0.1.0 | Compatibilidad / acción |
|---|---|---|---|
| Versión Mojo | 1.3.0 fijada en `threads/pixi.toml` (`mojo-compiler ==1.3.0`), `>=1.3,<2` en DBBridge | `>=1.3.0,<2` | **Compatible**; fijar versión en pixi del proyecto |
| Sintaxis 1.3 | DBBridge usa `def/var/comptime/enum/union/match/guard`; `threads` usa `comptime`, `Array`, `if` moderno | Sin `fn/alias/let/@always_inline/@noinline/@parameter/__del__/InlineArray` | **Incompatibilidad puntual:** `threads` usa `@always_inline` (60 veces) y un seam `compat/`; normalizar a `@inline(.always)` y `Atomic[Int64]` directo |
| Punteros/origenes | `Pointer[...]` con `MutUnsafeUntrackedOrigin` en `threads/ffi`; DBBridge usa `Pointer`/`MutPointer`/`ImmPointer` | Preferencia por `MutPointer`/`ImmPointer`; `Pointer` no anulable | **Compatible**; normalizar tipos en la promoción si se desea estilo homogéneo; conservar `origin` correcto |
| Ownership | `ArcPointer`, `Movable` sin `Copyable` en `ThreadHandle`/`Mutex`/`CondVar`/pools; `TypedPool[T,origin]` | Mismo modelo Mojo 1.3 (`^`, `__deinit__(deinit self)`) | **Compatible**; los tipos de dominio de DBBridge son `Movable`/`Copyable` según diseño |
| Errores | `threads` lanza `Error` genérico; DBBridge lanza `DbError` tipado y motores `SqliteError`/`MysqlError`/`Error` (PG con SQLSTATE en texto) | `HalError`/`HalErrorKind` tipado en fronteras | **Parcial:** mapear errores de `threads` a `HalError` (o wrapper) y preservar `DbError` como error de dominio de BD; añadir conversión explícita `DbError -> HalError` en frontera HAL |
| Corrutinas | Ninguna en dbbridge/threads | `__async`/`__await` confinados a `coro_ops.mojo` | **Compatible**; no introducir tokens |
| Formato/estilo | Docstrings completos en inglés en threads/DBBridge (algunos en inglés en DBBridge) | Regla del proyecto: respuestas, docstrings, comentarios y errores en español | **Requisito de migración:** traducir/adaptar docstrings/comentarios nuevos; los existentes pueden quedar hasta tocarse, pero los módulos nuevos deben cumplir la regla |
| Licencia | DBBridge Apache-2.0; threads Apache-2.0 (con `NOTICE` y créditos MIT a `ehsanmok/flare`) | Apache-2.0 | **Compatible**; preservar `LICENSE`/`NOTICE` y atribuciones al integrar fuentes |

### 5.2 Plataformas, SO y arquitecturas

- **SO:** ambos apuntan a Linux y macOS. `threads` está verificado en `linux-64`
  y `osx-arm64`; `DBBridge` declara `linux-64`, `linux-aarch64`, `osx-arm64`.
  tux-framework declara esos tres y además detección RISC-V 64 y LoongArch64.
- **Diferencias de comportamiento:**
  - Afinidad: `threads.ThreadHandle.pin_to_cpu` es real en Linux
    (`pthread_setaffinity_np`) y **no-op** en macOS; tux-framework
    `rt.fastclock.pin_to_cpu` es Linux `sched_setaffinity` y **lanza
    `HalError(not_supported)`** en macOS. La sustitución debe normalizar el
    contrato (decisión explícita: no-op o error tipado) y actualizar tests.
  - `pthread_mutex_t`/`pthread_cond_t`: `threads` asume blob de 64 B (cubre
    glibc/musl/macOS x86-64/arm64); no verifica tamaño real. tux-framework no
    tiene wrapper equivalente; si se promueve, mantener cota y prueba de
    plataformas.
  - `libpq`/`libmariadb`: sonames por SO en `_ffi.mojo`; macOS `.dylib` cubierto
    por `CompilationTarget.is_macos()`. `libmariadb.so.3`/`libpq.so.5` en Linux.
  - `SQLite`: enlace en compilación con flags `-Xlinker` específicos de
    plataforma (`.so`/`.dylib` + `rpath`) gestionados por el interceptor
    `tools/mojo_link/mojo`; tux-framework no tiene ese interceptor.
- **Arquitecturas:** `threads` y DBBridge no tienen ramas específicas por ISA
  (excepto constantes `sysconf` y `CompilationTarget.is_linux()/is_macos()`);
  el código es portable a RISC-V 64 y LoongArch64 mientras el ABI C y el
  layout de `pthread_*`/`MYSQL_BIND`/`MYSQL_FIELD` sean LP64 (los targets
  soportados lo son). **No verificado en ejecución** en RISC-V/LoongArch;
  requiere compilación cruzada de IR y, si se dispone de hardware, tests
  reales. Los asserts de tamaño de MariaDB (`MysqlBind` 112 B,
  `_MysqlFieldPrefix` 120 B) cubren compilación en LP64, pero no la semántica
  del layout de `MYSQL_FIELD` completo en todas las versiones de cliente.
- **macOS:** `ShmPage` no aplica (no usado por dbbridge); los sanitizers de
  `threads` tienen disponibilidad distinta por SO (TSan macOS, ASan Linux); el
  plan de CI debe conservar la matriz.

### 5.3 Compilación, include paths, nombres y empaquetado

- **Raíces actuales de DBBridge:**
  - `-I <dbbridge>/src` (paquetes `dbbridge`, `sqlite`, `postgres`, `mariadb`);
  - `-I <threads.mojo>/src` (paquete `threads`);
  - `-I <threads.mojo>/compat` (paquete `threads_compat` con `Cell`);
  - bibliotecas C del entorno Pixi (`sqlite`, `libpq`, `mariadb-connector-c`).
- **Raíces de tux-framework:** `-I src/tux_framework_common` (`contracts`,
  `memory`, `integrity`), `-I src/tux_framework_gpu` (`runtime`, `kernels`,
  `operators`, `inference`, `facade`), `-I src` (`tux_framework.*`) y `-I .`
  para plugins/tests.
- **Riesgos de colisión:** `threads` es un nombre genérico; `sqlite`, `postgres`
  y `mariadb` son paquetes top-level que podrían colisionar con futuros módulos
  del framework o con paquetes de terceros si se añaden a `-I src` sin aislar.
  **Recomendación:** componente/raíz dedicada (`src/tux_framework_db/`) o
  renombrado bajo `tux_framework.db.*`; no añadir los paquetes de motor a la
  raíz `src` del HAL nativo.
- **`pixi.toml` y dependencias:** `tux-framework/pixi.toml` no declara
  `sqlite`/`libpq`/`mariadb-connector-c`; el entorno compartido actual tiene
  `libsqlite3` pero no `libpq` ni `libmariadb`. DBBridge declara
  `sqlite>=3.55.0`, `libpq>=17.12`, `mariadb-connector-c>=3.4.12` y
  `python>=3.15.3,<3.16` (tux declara `python>=3.12`). La integración debe
  alinear versiones, resolver/actualizar `pixi.lock` y verificar plataformas
  (`linux-64`, `linux-aarch64`, `osx-arm64`).
- **Enlace de SQLite / JIT:** `sqlite/core/ffi.mojo` usa `external_call` con
  símbolos resueltos al enlazar; `mojo run` (JIT) falla con
  `Symbols not found`, por eso DBBridge usa el interceptor
  `tools/mojo_link/mojo` (Python que antepone `-Xlinker` y compila AOT para
  `mojo run`). tux-framework no usa ese interceptor y sus scripts ejecutan
  `mojo run` en la mayoría de tests. **Decisión necesaria:** (a) convertir
  SQLite a `dlopen`/`OwnedDLHandle` como `libpq`/`libmariadb` (uniformidad,
  sin interceptor; esfuerzo M) o (b) integrar flags de enlazado en todos los
  caminos de compilación/ejecución (scripts, matriz de bench, MCP, tests AOT;
  esfuerzo M y más frágil). Se recomienda (a).
- **`check_no_malloc.py`:** no detectaría `unsafe_alloc`/`unsafe_free` ni
  `List`/`String`/`ArcPointer`, pero sí cualquier `malloc(`/`free(` literal en
  `src/`; DBBridge ya no usa los C malloc directos (verificado: 0 coincidencias
  en `dbbridge/src`). La política de cero asignación en caliente queda sin
  cumplir por las estructuras Mojo; debe abordarse por fases y documentarse.
- **Trazabilidad/CI:** al añadir módulos hay que actualizar
  `tools/ci/check_traceability.py` (`REQUIRED_PATHS` e imports permitidos),
  `tools/ci/check_selective_compile.py` (opcional sonda de BD), `BUILD.toml`,
  `__init__.mojo`, `pixi.toml`, scripts, MCP (`UMBRELLA_INCLUDES`/`DOC_INCLUDES`
  si aplica), y la documentación normativa.
- **Licencias/atribución:** ambas Apache-2.0; `threads.mojo` incluye `NOTICE` y
  reconoce inspiración en `ehsanmok/flare` (MIT). Al copiar fuentes al proyecto
  deben conservarse avisos y añadir mención en la documentación de terceros si
  el proyecto lo requiere.

### 5.4 Modelo de concurrencia y vida útil (comparación)

| Necesidad | `threads`/DBBridge actual | tux-framework | Brecha / adaptación |
|---|---|---|---|
| Crear hilos OS | `pthread_create` vía `ThreadHandle.spawn` + contrato `thin` | No existe | Promover `threads` (o añadir `tux_framework.threads`) |
| Unir/detach y grupo | `ThreadHandle.join/detach`, `ThreadGroup`, `spawn_n` | No existe | Promover; añadir errores tipados |
| Parada cooperativa de workers | `AtomicFlag` (`Int64`) | `Event` atómico (`UInt32`, acquire/release) | Adaptable para 0/1; conservar flag 64 bits donde se requiera `set_value` |
| Exclusión mutua / espera | `Mutex`/`CondVar` (blobs 64 B) | No existe; `Reactor`/`Event` solo espera no ligada a mutex | Conservar/promover; usar `SeqLock`/`SnapshotAB` para datos de lectura |
| Contador de reparto dinámico | `AtomicCounter.fetch_add` secuencialmente consistente | No existe; `MpmcQueue` no es contador; `HalExecutor` no paralelo | Conservar; evaluar `MpmcQueue` solo para colas de trabajos heterogéneos |
| Cola de trabajos | No hay cola en `WorkerPool` (la aporta el consumidor) | `MpmcQueue` (`UInt64`, región alineada, capacidad potencia de 2), `ShmChannel` SPSC | Opcional para un `TypedPool`/pool de conexiones: cola de índices `UInt64` + estado en arena |
| Snapshots/estadísticas | `PoolStats` copia bajo mutex en PG; pool portable sin sync | `SeqLock`, `SnapshotAB` | Opcional: snapshots lock-free de métricas |
| Temporizador/cancelación de consultas | Hilo `ThreadHandle` + `usleep(1000)` + `List[Int64]` + `atomic_load_relaxed` | `Reactor.wait_flag` (3 etapas) + `TscClock` + `Watchdog`, `Event` atómico | Sustitución con adaptación; conservar un hilo (o servicio temporizador compartido) porque `HalExecutor` no invoca callbacks |
| Espera con plazo en pool | `CondVar` + `clock_gettime` + `pthread_cond_timedwait` + `unsafe_alloc` | `Mutex`/`CondVar` (promover) + `TscClock`/`Watchdog` para plazo real + `Array` fija para `timespec` | Sustituir reloj/asignación; `CondVar` necesario |
| Afinidad/RT | `pthread_setaffinity_np` (Linux), no-op macOS | `rt.fastclock.pin_to_cpu(s)` (hilo actual), `rt.policy`/`sched` (`SCHED_FIFO`, QoS macOS) | Sustituible para hilo actual/worker; añadir pin a hilo ajeno si se necesita desde spawner |
| Detección de bibliotecas | `OwnedDLHandle` + `_Global` + listas de candidatos duplicadas | `plugin/loader` (`load_manifest`, `resolve_library_path`), `PluginBackend` RAII + KAT, `sys/fs` | Reutilizar patrón RAII/`_Global` y centralizar en utilidad; ABI de plugin no aplica a BD |
| Memoria caliente | `List`/`String`/`ArcPointer`/`List[Int64]` | `ArenaAllocator`, `Buffer`, `BufferPool`, `Array` fijos | Sustituible por fases; requiere rediseño de `Params/Result/Row`/adaptadores |
| Errores | `DbError` (+ nativos), `threads` `Error` | `HalError`/`HalErrorKind` | Mantener `DbError`; mapear en fronteras; normalizar errores de `threads` |
| Observabilidad | Contadores propios sin histograma | `LatencyHistogram`, `Telemetry` (coste cero), `Logger` | Añadir histograma/logger; `Telemetry` no encaja directo por `OpId` cerrado |

### 5.5 Compatibilidad con las compuertas y reglas de tux-framework

| Regla / compuerta | Situación actual de dbbridge/threads | Veredicto / acción |
|---|---|---|
| `check_no_malloc` (regex C) | DBBridge no tiene `malloc/free(` literales; usa `unsafe_alloc`/`List`/`String` | Pasa la regex si se integra, pero **no cumple** la política de cero asignación en caliente; plan de arena/buffer y/o excepción documentada |
| `check_traceability` (160 rutas, imports, sintaxis) | DBBridge sin sintaxis obsoleta; `threads` usa `@always_inline` (prohibido) y `compat/` | Normalizar `threads`; añadir rutas nuevas a `REQUIRED_PATHS`; resolver imports desde las raíces del proyecto |
| `check_selective_compile` (`map_cpu`, IR sin subsistemas no usados) | Si se integra en el mismo include root sin cuidado, los re-exports/`_Global` pueden arrastrar código | Aislar en componente/raíz opcional; comprobar que `map_cpu` no emite símbolos de BD; ampliar/ajustar la compuerta |
| `check_abi_versions` | DBBridge no toca ABI de plugins C | Sin impacto salvo que se cambie `driver_abi.mojo`/`sdk` |
| `pixi run test` (54 suites) y `test-modes` (3 modos) | DBBridge tiene 4 suites propias y 4 benchmarks; threads 1 suite de 44 tests + estrés | Integrar suites en `tests/{unit,integration,kat,constant_time,conformance,arch,performance,benchmark}` y actualizar contadores/scripts/modos |
| `-O3` obligatorio | DBBridge `run_tests.py` no pasa `-O3` en todas las compilaciones; tux-framework exige `-O3` explícito | Añadir `-O3` a todas las tareas/scripts/MCP/runner |
| Documentación obligatoria por cambio | DBBridge tiene sus propios docs; tux exige mapa de arquitectura + manuales + spec + modularización + guías + BUILD/`__init__` | Crear fichas y actualizar todos los documentos en la misma fase de integración |
| Aislamiento `max.*` | DBBridge y threads no usan MAX | Compatible con Mojo-only; mantener `tux_framework_db` sin `max.*` |
| Frontera corrutinas | Ninguna | Compatible |
| Idioma español | `threads`/DBBridge tienen docstrings mayoritariamente en inglés | Traducir/redactar en español los módulos nuevos y los que se modifiquen (regla del proyecto) |

---

## 6. Matriz de sustitución y correspondencias

Leyenda:

- **SD** = sustituible directo (misma semántica o adaptación mínima).
- **SA** = sustituible con adaptación (requiere wrapper, cambio de tipo/error o
  rediseño menor).
- **P** = parcial (sólo algunos usos; no reemplaza el contrato completo).
- **K** = conservar / promover a tux-framework como capa canónica.
- **NA** = no aplica / no corresponde sustituir.

### 6.1 `dbbridge/src/threads` — funcionalidad por funcionalidad

| Funcionalidad (`threads`) | Ubicación | Papel actual | Correspondencia tux-framework | Veredicto | Esfuerzo |
|---|---|---|---|---|---|
| `OpaquePtr`, `I64Ptr`, `NULL`, `opaque_ptr`, `i64_ptr` | `ffi.mojo:23-59` | Vocabulario `void *`/celda 64 bits para pthread y contexto | Sin equivalente específico; `MutPointer`/`ImmPointer` en `std.memory` pueden tipar los mismos usos | **K** (normalizar a `MutPointer`/`ImmPointer` si se desea estilo común) | S |
| `atomic_fetch_add` / `atomic_load_*` / `atomic_store_*` / fences | `atomic.mojo:129-212` | Atómicos sobre `std.atomic.Atomic[Int64]` | tux-framework usa `std.atomic.Atomic`/`Ordering` en `exec/queue.mojo`, `exec/event.mojo`, `executor.mojo`; no hay wrapper público nuevo | **K** (no duplicar; usar `std.atomic` directo; eliminar seam `compat`) | S |
| `AtomicCounter` (vista, `fetch_add`, `load/store`, `alloc/unsafe_free`) | `atomic.mojo:219-334` | Contador de reparto dinámico / totales en workers | No existe contador atómico público en tux; `MpmcQueue` no es contador; `HalExecutor` no sirve para reparto entre hilos | **K** (necesario para `parallel_for` y consumidores; conservar y promover; si se toca, sustituir `alloc/unsafe_free` por celda de arena en usos internos) | S–M |
| `AtomicFlag` (`set/is_set/clear/raw/set_value`) | `atomic.mojo:341-461` | Bandera release/acquire 64 bits; parada de pool; error-code | `Event.from_atomic_addr` cubre 0/1 sobre `UInt32` (acquire/release); no tiene `set_value`/`raw` 64-bit ni `clear` explícito (store 0 vía `Event` no expuesto) | **P/SA**: usar `Event` en nuevas banderas booleanas/parada; conservar `AtomicFlag` para 64-bit/código error o ampliar `Event` con variante `UInt64` si se decide | S–M |
| `ThreadHandle` (`spawn/join/detach/is_joinable/pin_to_cpu`) | `thread.mojo:51-196` | Ciclo de vida de un hilo POSIX | Sin equivalente; `pin_to_cpu` del hilo actual puede hacerse con `rt.fastclock.pin_to_cpu` desde el worker | **K**; `pin_to_cpu` de objetivo → **SA/P** (auto-pin en worker o nuevo `pin_thread` en tux) | S–M |
| `pin_current_to_cpu` | `thread.mojo:199-222` (no exportado en `__init__`) | Afinidad del hilo actual | `rt.fastclock.pin_to_cpu(cpu) raises HalError`; diferencias: macOS `not_supported` vs no-op, validación `<1024` | **SA** (wrapper que preserve contrato no-op macOS o documentar cambio) | S |
| `num_cpus` | `thread.mojo:228-245` | Número de CPUs lógicas | `rt.sched.online_cpus() -> Int` (mismo `sysconf`, mínimo 1) | **SD** | S |
| `current_thread_id` | `thread.mojo:249-256` | `pthread_self` | Sin equivalente | **K** | S |
| `yield_now` | `thread.mojo:259-263` | `sched_yield` | `exec.reactor.cpu_relax()` (PAUSE/YIELD/`readcyclecounter`) no es `sched_yield` | **K** (no sustituir; si se añade `rt.sched` wrapper, documentar diferencia) | S |
| `Mutex` / `MutexRef` / `with_lock` | `mutex.mojo:79-228` | Exclusión mutua sobre blob `pthread_mutex_t` | Sin equivalente; `SeqLock`/`SnapshotAB` no son mutex | **K** (promover; mantener blob 64 B y regla de no RAII guard) | S–M |
| `CondVar` / `CondVarRef` | `mutex.mojo:234-345` | Espera notificación `pthread_cond_t` | Sin equivalente; `Reactor` no se liga a mutex ni hace broadcast | **K**; añadir `wait` con plazo usando `TscClock`/`Watchdog` en consumidores | S–M |
| `ThreadGroup` / `join_all` / `spawn_n` | `parallel.mojo:131-255` | Lote de hilos, join tolerante, afinidad round-robin | Sin equivalente; `HalExecutor` no crea hilos | **K** (promover; `pin_all` puede usar `rt.fastclock.pin_to_cpus` con adaptación macOS) | S–M |
| `parallel_for` (opaca y tipada) | `parallel.mojo:261-375` | Reparto dinámico de `[0,n)` con contador atómico; contrato `thin`; estado por `ref`/origen | Sin equivalente; `max.algorithm.parallelize` prohibido en componente nativo (depende de MAX) | **K** (conservar; considerar `MpmcQueue` sólo si se requiere cola de trabajos heterogénea, no para este contrato) | S |
| `WorkerPool` (opaco) | `pool.mojo:176-364` | N hilos simétricos hasta parada cooperativa; `__deinit__` stop+join+free | Sin equivalente; `HalExecutor` es single-thread y sin callbacks; `Event` puede sustituir `AtomicFlag` de parada (0/1) | **K / P**: conservar; opcionalmente `Event` para parada; `rt.fastclock`/`rt.policy` para afinidad/RT | M |
| `TypedPool[T, origin]` | `pool.mojo:385-557` | Pool tipado con origen del estado | Sin equivalente; el patrón `origin` es nativo de Mojo y encaja con `Pointer[T, origin]` del framework; `contracts/config.Config` no aplica | **K** (conservar; documentar como patrón canónico de lifetime para pools de BD) | M |

**Conclusión de `threads`:** de sus 16 bloques funcionales, sólo `num_cpus`
(**SD**), `pin_current_to_cpu` (**SA**) y usos booleanos de `AtomicFlag`
(**P/SA**) tienen correspondencia nativa real en tux-framework. El resto
(≈80 % de los 2 117 LOC) debe **conservarse y promoverse** como capa de
concurrencia del framework; pretender reemplazarlo con `HalExecutor`/`Reactor`
sería incorrecto y perdería las garantías de `TypedPool`, `parallel_for` y el
modelo de envío `thin`.

### 6.2 `dbbridge` fachada, núcleo, FFI y pool

| Funcionalidad | Ubicación | Correspondencia tux-framework | Veredicto | Esfuerzo |
|---|---|---|---|---|
| `Connection`, `Transaction`, `connect`, `resolve_backend` (API pública) | `dbbridge/connection.mojo`, `__init__.mojo` | No aplica; API de dominio DB | **K** (preservar API y semántica) | — |
| Timeout por consulta con hilo + `usleep` + flag atómico | `connection.mojo:114-172`, `509-565` | `Reactor.wait_flag` (3 etapas, `SPIN_BUDGET_CYCLES`, `PARK_SLICE_NS`), `TscClock`/`Watchdog`, `Event.from_atomic_addr`, `read_hw_cycles`, `cpu_relax`; `HalExecutor` (watchdog WCET) pero sin callback de cancelación | **SA/P**: sustituir bucle `usleep`+flag por `Reactor.wait_flag`/`Watchdog`+`Event`; mantener hilo temporizador o servicio compartido; `HalExecutor` requiere extensión de `TaskKind` para callbacks | M–L |
| Contadores `ConnectionStats` | `connection.mojo:356-391`, `653-664` | `rt.fastclock.LatencyHistogram` (p50/p99/WCET), `core/telemetry.begin_cycles`/`elapsed_cycles` (coste cero); `Telemetry` por `OpId` cerrado no encaja directo | **SA**: conservar contadores de dominio; añadir histograma opcional de latencia y ciclos con `begin_cycles`/`elapsed_cycles` | S–M |
| `core/bytes.mojo` (`copy_bytes_into`, `copy_bytes_to_list`, `copy_span_to_list`) | `core/bytes.mojo:12-55` | `tux_framework_common.memory.Buffer.copy_from/fill` (SIMD `vectorize`), `ArenaAllocator.allocate_buffer`, `BufferPool` para salida | **SA**: reemplazar implementaciones por `Buffer.copy_from`/`arena`; requiere `MutPointer` y ownership explícito; las funciones que devuelven `List` deben pasar a `Buffer`/span o mantener wrapper | S–M |
| `core/dialect` (`quote_identifier`, `translate_placeholders`, `validate_sql`, `redact_dsn`) | `core/dialect.mojo` | Sin equivalente; `wire/pdu_codec` no es SQL; `sys/datapath.simd_hash` sólo para cache | **K** (lógica de dominio); optimizar con `Buffer`/`vectorize` y `simd_hash` para claves de caché | S |
| `core/config.EngineConfig` | `core/config.mojo` | `contracts/config.Config` es de ejecución hardware (`budget_ns`, `realtime`, `prefer`), no de conexión BD | **K**; opcional usar `Config.with_budget_ns`/`as_realtime` si se integra el pool/ejecución con presupuesto | S |
| `core/options.QueryOptions` | `core/options.mojo` | `Config.with_budget_ns` puede transportar presupuesto de tiempo; no sustituye `max_rows` | **K**; usar `budget_ns`/`Watchdog` como base en timeout | S |
| `core/params.Params` | `core/params.mojo` | `ArenaAllocator`/`Buffer` para almacenar blobs y texto; `BufferPool` para lotes; no hay constructor portable equivalente | **K** (API pública); refactor interno a arena/offsets (opcional) | M |
| `core/result.{Row,Result,ResultIterator,make_result,empty_result}` | `core/result.mojo` | `ArenaAllocator`/`Buffer` para celdas; `BufferPool` para bloques; sin sustituto de alto nivel | **K** (API pública); refactorizado a vistas/arena por fases; preservar `ArcPointer`/inmutabilidad | L |
| `core/types.{Backend,IsolationLevel,DbErrorKind,DbError,Value}` | `core/types.mojo` | `contracts.domain.BackendId` es hardware (CPU/GPU), **no** compatible con `Backend`; `contracts.errors.HalError` no cubre SQLSTATE/sql/native_code/retryable | **K** (dominio DB); añadir `DbError -> HalError` en fronteras si se expone por HAL; usar `enum` convenciones del proyecto | S–M |
| `ffi/detection` (`available_backends`, `*_available`, `detect_backend_from_dsn`, `backend_from_env`, `_Global`) | `ffi/detection.mojo` | `plugin/loader.resolve_library_path`/`OwnedDLHandle`/`_Global` (patrón RAII), `sys.fs.path_exists`; `Runtime.discover()` no debe cargar libs de BD | **SA**: compartir utilidad de carga con `_dlopen`/`_ffi`; usar `path_exists`; mantener detección perezosa (no en Runtime) | M |
| `pool/pool.mojo` (`PoolConfig`, `PoolStats`, `Pool`) | `pool/pool.mojo` | `exec/queue.MpmcQueue`/`SeqLock`/`SnapshotAB` (cola/snapshot), `memory/pool.BufferPool` (patrón de slots fijos), `memory/arena.ArenaAllocator` (tabla fija de handles), `exec/executor` (watchdog/cuarentena), `rt/fastclock` (`Watchdog`, `LatencyHistogram`), `contracts/config.Config` (presupuesto), capa `threads` (`Mutex`/`CondVar`) | **SA/L**: unificar con `postgres/pool` en un pool genérico; usar `Array`/arena para slots, `SeqLock`/`SnapshotAB` para stats, `Event` para cierre, `Watchdog` para timeout de adquisición; **no** usar `BufferPool` para objetos `Connection` | L |
| Adaptadores `drivers/{sqlite,postgres,mariadb}` | `dbbridge/drivers/*/adapter.mojo` | `Buffer`/`Arena` para conversión; `HalError` para frontera; `wire/pdu_codec` no aplica; el resto es traducción de dominio | **K** + deduplicación de mapeo de errores/params/validación en capa común de `dbbridge` | M |

### 6.3 Drivers: internals y correspondencias

| Funcionalidad del driver | Ubicación | Correspondencia tux-framework | Veredicto | Esfuerzo |
|---|---|---|---|---|
| SQLite FFI en compilación (`external_call`, 33 símbolos) | `sqlite/core/ffi.mojo:1-514` | Patrón `OwnedDLHandle`/RAII de `plugin_bridge` y `_dlopen` de PG/MariaDB; `sys.fs`; no hay wrapper FFI genérico | **SA**: migrar a `dlopen` (recomendado) o integrar flags de enlace en tux; el interceptor Python no debe coexistir con el build del framework | M |
| SQLite `_Database`, `_StmtCache`, `Statement`, `Result`, `Row`, config, errores | `sqlite/core/database.mojo`, `session/connection.mojo`, `query/*`, `types/*` | `ArenaAllocator`/`Buffer`/`BufferPool` para hojas/resultados; `simd_hash` para clave de caché; `sys/log`; `crc` no aplica | **K** (dominio); refactor de copias/asignaciones a `Buffer`/arena; añadir sincronización o documentar `ArcPointer` compartido; no hay pool en el driver → unificar con pool genérico | M–L |
| MariaDB `_dlopen` + `MariadbFFI` + `_ConnCell` | `mariadb/core/_dlopen.mojo`, `_ffi.mojo`, `_exec.mojo` | Patrón `OwnedDLHandle`/`_Global` (unificar con PG), `sys.fs.path_exists`, `Buffer` para `_c_string`/copias, `Logger` | **SA** para loader/globals; **K** para FFI/ABI de protocolo binario y lógica de conexión | M |
| MariaDB protocolo preparado, `_decode_value`, params | `mariadb/core/_exec.mojo:198-529`, `query/*` | `Buffer`/`Arena` para buffers de bind/result; `std.atomic`/`Mutex` si se multihilo; no hay sustituto de protocolo | **K**; usar `Buffer`/`Arena` para eliminar `List`/copias; preservar ABI | M |
| PostgreSQL `_dlopen` + `LibpqFFI` + `_ConnCell` | `postgres/core/_dlopen.mojo`, `_ffi.mojo`, `_cell.mojo` | Patrón `OwnedDLHandle`/`_Global` (compartir con MariaDB), `sys.fs`, `Buffer` para `_c_string`/COPY, `Logger` | **SA** para loader/globals; **K** para libpq FFI y estados | M |
| PostgreSQL `Connection`/`Statement`/`Transaction`/COPY | `postgres/session/connection.mojo`, `query/copy*.mojo`, `types/text.mojo` | `Buffer`/`Arena` para copias/`PQgetCopyData`/`encode_bytea`; `wire/pdu_codec` no aplica; `TscClock`/`Watchdog` para timeouts (hoy `connect_timeout` en conninfo); `Logger` | **K** + optimizaciones con `Buffer`/`Arena`; sustituir copias byte a byte y `String` eager; `row` snapshot a vista/arena | M–L |
| PostgreSQL `pool/pool.mojo` (thread-safe) | `postgres/pool/pool.mojo` | `threads.Mutex/CondVar` (promover); `rt.fastclock.TscClock`/`Watchdog`/`LatencyHistogram`; `Array[Int64,2]` en vez de `unsafe_alloc`; `sys/log.Logger`; `Event`/`Reactor` parcial; `contracts/config.Config` para presupuesto; `exec/queue.SeqLock`/`SnapshotAB` para stats | **SA/L**: sustituir reloj, timespec y métricas; conservar `Mutex`/`CondVar` (no hay equivalente); añadir `Logger`/histograma; unificar con pool portable | L |

### 6.4 Resumen de decisiones

```mermaid
flowchart LR
    T["threads (2 117 LOC)"] -->|SD/SA| TF["tux-framework\nnum_cpus · pin_to_cpu · Event · TscClock"]
    T -->|K/promover| TFM["tux_framework.threads\nThreadHandle · Mutex/CondVar\nparallel_for · WorkerPool/TypedPool\nAtomicCounter"]
    D["dbbridge (20 359 LOC)"] -->|SA| TF2["Buffer/Arena/BufferPool\nReactor/Watchdog/Histogram\nLogger/HalError/plugin RAII"]
    D -->|K| DDB["dominio DB\nBackend · Value · Params · Result\nDbError · dialecto · FFI drivers"]
    TFM --> D
```

**Lo que NO debe sustituirse:**

- `Backend`, `IsolationLevel`, `DbError`, `DbErrorKind`, `Value`, `Params`,
  `Result`, `Row`, `QueryOptions`, `EngineConfig`, `PoolConfig`/`PoolStats`
  (dominio DB y contrato público).
- `contracts.domain.BackendId` **no** es `dbbridge.Backend` (dominio distinto).
- FFI y protocolos de SQLite/PostgreSQL/MariaDB (incluido ABI `MYSQL_BIND`,
  `MYSQL_FIELD`, OIDs, SQLSTATE/errno).
- `ThreadHandle`, `parallel_for`, `WorkerPool`, `TypedPool`, `AtomicCounter`,
  `Mutex`/`CondVar` como contratos de concurrencia (no hay equivalente real;
  deben promoverse, no reemplazarse por `HalExecutor`/`SeqLock`/`BufferPool`).
- Lógica de dialecto SQL, validación, redacción DSN y mapeo de errores
  SQLSTATE (aunque se deduplique su implementación).

---

## 7. Arquitectura objetivo recomendada

### 7.1 Opciones de ubicación

| Opción | Descripción | Ventajas | Inconvenientes | Valoración |
|---|---|---|---|---|
| **A. Componente opcional `src/tux_framework_db/`** | Nuevo cuarto componente con `BUILD.toml`, raíz `-I src/tux_framework_db`, paquetes `dbbridge`, `sqlite`, `postgres`, `mariadb`; depende de `tux_framework` y `tux_framework_common` (nunca `max.*`); `threads` promovido a `src/tux_framework/threads/` | Aísla dependencias C/libpq/libsqlite3; no contamina builds Mojo-only ni `map_cpu`; API pública intacta (`import dbbridge`); grafo acíclico natural; permite activar/desactivar en `pixi`/CI | Requiere actualizar el modelo de “3 componentes” en reglas/docs/CI/modos; añadir `-I` extra y nueva tarea de tests/modos | **Recomendada** |
| B. Subpaquete en componente nativo `src/tux_framework/db/` | Renombrar paquetes a `tux_framework.db.*` y mover drivers bajo `tux_framework/db/engines/...` | Mantiene 3 componentes; re-exportable desde `tux_framework` | Refactor masivo de imports en ~70 archivos; colisión de nombres `sqlite`/`postgres`/`mariadb` dentro de `src`; riesgo de arrastrar BD al build selectivo; esfuerzo L | No recomendada en primera fase |
| C. Tins externos + shim de integración | Mantener DBBridge/threads como tins git/pixi y añadir adaptadores en tux-framework | Mínimo movimiento; versionado independiente | No cumple “implementar módulo en el proyecto”; deja symlinks/duplicación; no resuelve build SQLite/CI unificado | Sólo como paso intermedio |

### 7.2 Estructura recomendada (Opción A)

```text
tux-framework/
├── src/
│   ├── tux_framework_common/            # sin cambios (contracts, memory, integrity)
│   ├── tux_framework_gpu/               # sin cambios (max.*)
│   ├── tux_framework/                   # HAL nativo, sin max.*
│   │   ├── exec/                        # ... reactor, executor, queue, coro_ops
│   │   ├── threads/                     # promoción de threads (nuevo)
│   │   │   ├── __init__.mojo            # re-exports
│   │   │   ├── ffi.mojo                 # OpaquePtr/I64Ptr/NULL (o MutPointer/ImmPointer)
│   │   │   ├── atomic.mojo              # AtomicCounter, AtomicFlag, std.atomic
│   │   │   ├── thread.mojo              # ThreadHandle, num_cpus→rt.sched, pin_to_cpu→rt.fastclock
│   │   │   ├── mutex.mojo               # Mutex/CondVar (blobs 64 B)
│   │   │   ├── parallel.mojo            # parallel_for, ThreadGroup, spawn_n
│   │   │   └── pool.mojo                # WorkerPool, TypedPool
│   │   ├── sys/                         # fs, log, signals, ...
│   │   ├── rt/                          # fastclock, sched, policy, tdma
│   │   └── ...
│   └── tux_framework_db/                # nuevo componente opcional
│       ├── BUILD.toml                   # packages + deps + interfaces
│       ├── dbbridge/                    # fachada + core + ffi + pool + drivers/adapters
│       ├── sqlite/                      # driver SQLite
│       ├── postgres/                    # driver PostgreSQL (+ pool)
│       ├── mariadb/                     # driver MariaDB
│       └── __init__.mojo                # re-export opcional de tux_framework_db
├── tests/
│   ├── unit/test_threads*.mojo          # 44 tests + nuevos de integración
│   ├── unit/test_dbbridge_*.mojo        # core/dominio
│   ├── integration/test_dbbridge_sqlite.mojo
│   ├── integration/test_dbbridge_mariadb.mojo
│   ├── integration/test_dbbridge_postgres.mojo
│   ├── constant_time/...                # si se añade verificación/secretos
│   ├── arch/test_db_abi_layouts.mojo    # size_of/offset MYSQL_BIND/MYSQL_FIELD, punteros
│   └── benchmark/bench_db*.mojo         # bench de motores + pool + threads
└── docs/                                # fichas y actualización de manuales
```

Notas de diseño:

- **`tux_framework_db` no depende de `tux_framework_gpu` ni de `max.*`**; sólo
  `tux_framework` (RT/sys/exec/memory/threads) y `tux_framework_common`
  (`Buffer`/`Arena`/errores/logging/contratos). Grafo acíclico:
  `common ← tux_framework ← tux_framework_db`; `common ← tux_framework_gpu`
  (independiente).
- **Nombres de paquetes:** conservar `dbbridge`, `sqlite`, `postgres`,
  `mariadb` dentro de la nueva raíz para minimizar rupturas de consumidores
  (`import dbbridge`) y mantener la portabilidad de la API. Alternativamente,
  renombrar a `tux_framework_db.*` sólo si se acepta un shim de compatibilidad
  y un refactor de imports (opción B).
- **`threads` dentro de `tux_framework.threads`:** re-exportar sus símbolos en
  `tux_framework/__init__.mojo`; migrar `from threads import ...` en DBBridge a
  `from tux_framework.threads import ...`. Evaluar si `exec/threads` es más
  coherente; el informe recomienda `threads/` como capa explícita por ser
  concurrencia OS y no planificador determinista.
- **Sin `compat/`:** con `mojo >=1.3.0,<2` fijado, `Atomic[Int64]` es la única
  grafía; eliminar `compat/threads_compat.mojo` y el `-I compat`.
- **Compilación:** añadir `-I src/tux_framework_db` a scripts/tareas/MCP/bench
  cuando se pruebe DB; los modos Mojo-only y MAX-only actuales no incluyen esa
  raíz (mantienen su aislamiento). Añadir un modo opcional `db` a
  `run-modes.sh` o una matriz de pruebas específica.

### 7.3 Diagrama objetivo

```mermaid
flowchart TB
    subgraph common["tux_framework_common (sin runtime)"]
        C1["contracts\nHalError · Config · LogLevel\nCapabilities · Domain"]
        C2["memory\nBuffer · ArenaAllocator"]
        C3["integrity\nGF(2⁸) · Reed-Solomon"]
    end
    subgraph native["tux_framework (HAL Mojo nativo, sin max.*)"]
        N1["exec\nReactor · HalExecutor · Event\nMpmcQueue/SeqLock/SnapshotAB"]
        N2["rt\nfastclock · sched · policy · tdma"]
        N3["sys\nlog · signals · fs · power · tuning"]
        N4["threads (promovido)\nThreadHandle · AtomicCounter/Flag\nMutex/CondVar · parallel_for · Pool"]
        N5["memory/pool\nBufferPool · zerocopy"]
        N6["plugin/backend\nOwnedDLHandle · loader · bridge"]
    end
    subgraph gpu["tux_framework_gpu (MAX)"]
        G1["runtime · kernels · operators\ninference · facade"]
    end
    subgraph db["tux_framework_db (nuevo, opcional, sin max.*)"]
        D1["dbbridge\nConnection · Transaction · Core\nPool · Dialect · Errors"]
        D2["sqlite\ndriver + FFI (dlopen)"]
        D3["postgres\ndriver + COPY + pool"]
        D4["mariadb\ndriver + FFI (dlopen)"]
    end
    common --> native
    common --> gpu
    native --> db
    C1 --> N1
    C2 --> N4
    C2 --> N5
    N4 --> D1
    N4 --> D3
    N2 --> D1
    N3 --> D1
    N6 --> D2
    N6 --> D3
    N6 --> D4
    D1 --> D2
    D1 --> D3
    D1 --> D4
    D2 --> LIBS["libsqlite3"]
    D3 --> LIBPQ["libpq"]
    D4 --> LIBM["libmariadb"]
```

---

## 8. Plan de migración paso a paso

Cada fase es incremental y debe cerrar con todas sus compuertas en verde. Se
evita un “big-bang”: las interfaces públicas de `dbbridge` y `threads` se
mantienen mientras se sustituyen implementaciones internas.

### Fase 0 — Línea base y congelación de contratos

**Objetivo:** dejar evidencia reproducible antes de tocar código.

1. Registrar versiones exactas (`mojo`, `max`, `pixi`, `pixi.lock`), SO/CPU y
   governor; guardar salida de:
   - DBBridge: `pixi run test-sqlite`, `pixi run test-mysql`,
     `pixi run test-postgres` (con `DBBRIDGE_TEST_PG_DSN`),
     `pixi run examples`, `pixi run doc-gate`, `DBBRIDGE_BENCH_N=100 pixi run bench`.
   - threads: `pixi run test`, `pixi run stress`, `stress-tsan`/`stress-asan`
     según plataforma, `pixi run lint`, `pixi run format-check`.
   - tux-framework: `pixi run check`, `pixi run test`, `pixi run test-modes`,
     `pixi run build`, `pixi run sdk`, cross-compile IR
     (`aarch64-unknown-linux-gnu`, `arm64-apple-macos14`,
     `riscv64-unknown-linux-gnu`).
2. Guardar goldens de dialecto (traducción `?`→`$n` con literales, comentarios,
   `$tag$`), de redacción DSN y de mapeo de errores por motor (tabla de
   `docs/ARCHITECTURE.md` + casos reales).
3. Documentar la decisión de arquitectura (Opción A) en
   `docs/MODULARIZACION-TUX-FRAMEWORK.md` y en el mapa de arquitectura.
4. Verificar licencias/NOTICE de terceros y dependencias Pixi (`sqlite`,
   `libpq`, `mariadb-connector-c`) en el entorno del proyecto.

**Criterio de salida:** línea base verde y documentada; versiones fijadas;
acuerdo sobre estructura de carpetas y nombres.

**Esfuerzo:** S–M · **Riesgo:** bajo.

### Fase 1 — Promoción de `threads` a tux-framework

**Objetivo:** integrar `threads` como capa canónica `tux_framework.threads`
conservando API y pruebas.

1. Crear `src/tux_framework/threads/` con los 7 módulos (sin el seam `compat/`):
   - reemplazar `from threads_compat import Cell` por
     `from std.atomic import Atomic` y `comptime Cell = Atomic[Int64]` (o usar
     `Atomic[Int64]` directamente en `atomic.mojo`);
   - sustituir las 60 apariciones de `@always_inline` por `@inline(.always)`;
   - normalizar punteros a `MutPointer`/`ImmPointer` donde aplique (o mantener
     alias documentados);
   - ajustar `raises Error` a `HalError`/`HalErrorKind` en la API pública
     (decisión: `invalid_argument` para `n<1`/CPU inválida, `out_of_memory`
     para `EAGAIN`, `device_fault` para el resto de códigos POSIX) o ofrecer
     wrappers tipados conservando `Error` para compatibilidad; documentar.
2. Actualizar `tux_framework/BUILD.toml` (`threads = [...]`), `__init__.mojo`
   (re-exports), `src/tux_framework/threads/__init__.mojo` y
   `tools/ci/check_traceability.py` (rutas obligatorias e imports).
3. Actualizar DBBridge: `connection.mojo` y `postgres/pool/pool.mojo` cambian
   `from threads import ...` a `from tux_framework.threads import ...`.
4. Migrar pruebas: crear `tests/unit/test_threads.mojo` (o dividir por
   submódulo: `test_threads_atomic`, `test_threads_mutex`,
   `test_threads_parallel`, `test_threads_pool`) reutilizando los 44 tests y
   el patrón `TestSuite`; adaptar `stress_threads.mojo`/`run_stress.sh` a los
   scripts del proyecto o conservarlos en `tests/stress/` con tarea propia.
5. Actualizar documentación: mapa de arquitectura, `project.md`, manuales,
   `MODULARIZACION`, skills.

**Criterio de salida:** `threads` compila y pasa sus 44 tests + estrés +
sanitizers desde el árbol de tux-framework; `check_traceability`,
`check_selective_compile` y `pixi run test` (con la nueva suite) en verde;
DBBridge `test-sqlite` y `test-mysql` verdes con el nuevo import.

**Esfuerzo:** M · **Riesgo:** medio (sintaxis y errores tipados; preservar
comportamiento de `TypedPool`/`parallel_for`).

### Fase 2 — Sustitución de piezas de `threads` con equivalente nativo

**Objetivo:** reducir código redundante dentro de `threads` sin alterar
contratos.

1. `thread.mojo`:
   - `num_cpus` → delegar en `tux_framework.rt.sched.online_cpus()`;
   - `pin_current_to_cpu` → delegar en `tux_framework.rt.fastclock.pin_to_cpu`
     con adaptación de contrato (preservar no-op macOS o documentar
     `HalError`); añadir test de paridad;
   - evaluar `pin_to_cpu` de `ThreadHandle`: añadir a `rt.fastclock` un
     `pin_thread(tid, cpu)` sólo si se requiere pin desde spawner; si no,
     documentar auto-pin en worker.
2. `parallel.mojo`/`pool.mojo`/`thread.mojo`: evaluar `Event.from_atomic_addr`
   para la bandera de parada 0/1 (sustituyendo `AtomicFlag` sólo donde el
   contrato sea booleano); conservar `AtomicFlag` 64-bit para `set_value`/error
   code. Si se cambia, actualizar header de pool (`_SLOT_STOP` pasa a
   `Array[UInt32,1]` o se mantiene `Int64` y se documenta que `Event` no aplica
   a 64-bit).
3. Sustituir asignaciones de cabecera (`unsafe_alloc[Int64](3)` por
   `parallel_for`/pool) por `Array` fijo o arena cuando la vida útil sea
   acotada a la llamada (`parallel_for` ya libera antes de retornar; para
   `WorkerPool` la cabecera debe vivir mientras el pool, usar `ArenaAllocator`
   del llamador o `BufferPool`/`alloc` controlado; mínimo mantener una única
   asignación con propiedad clara).
4. Mantener `Mutex`/`CondVar`, `AtomicCounter`, `ThreadHandle`,
   `parallel_for`, `WorkerPool`, `TypedPool` (no sustituir).

**Criterio de salida:** tests 44 + estrés + carrera verdes; `num_cpus` y
`pin_current_to_cpu` pasan pruebas de paridad Linux/macOS; `@always_inline`
eliminado; `check_traceability` sin hallazgos; documentación actualizada.

**Esfuerzo:** S–M · **Riesgo:** bajo–medio.

### Fase 3 — Integración de `dbbridge` como componente opcional

**Objetivo:** materializar fuentes, build y pruebas dentro del proyecto.

1. Crear `src/tux_framework_db/` y mover/copiar `dbbridge`, `sqlite`, `postgres`,
   `mariadb` (sin symlinks); añadir `BUILD.toml` con paquetes, versión,
   dependencias (`tux_framework`, `tux_framework_common`) e interfaces públicas
   (`dbbridge`, `sqlite`, `postgres`, `mariadb`); no incluir `max.*`.
2. Actualizar `pixi.toml` del proyecto:
   - dependencias: `sqlite`, `libpq`, `mariadb-connector-c`, alinear `python`;
   - tareas: `test-db`, `test-db-mysql`, `test-db-postgres`, `bench-db`,
     `doc-gate-db`, `format-db`; opcional tarea agregada que incluya
     `-I src/tux_framework_db -I src/tux_framework -I src/tux_framework_common -I .`;
   - actualizar `pixi.lock` y validar plataformas Linux/macOS.
3. Desacoplar SQLite del interceptor `tools/mojo_link/mojo`:
   - **recomendado:** portar `sqlite/core/ffi.mojo` a `OwnedDLHandle` + `_Global`
     con `libsqlite3.so`/`libsqlite3.dylib` como PG/MariaDB (elimina `-Xlinker`,
     permite `mojo run`, unifica carga);
   - alternativa: añadir flags de enlace en todos los scripts/tareas/MCP y
     compilar AOT las suites de BD; documentar.
4. Añadir soporte de include de `tux_framework_db` en scripts (`run-tests.sh`,
   si aplica `run-modes.sh`), `tools/bench/run_matrix.py`, `tools/ci/`,
   MCP (`UMBRELLA_INCLUDES`/`DOC_INCLUDES`) y editor settings.
5. Mover tests de DBBridge a `tests/` de tux-framework:
   - `test_core` → `tests/unit/test_dbbridge_core.mojo` (o split);
   - `test_sqlite` → `tests/integration/test_dbbridge_sqlite.mojo` (o `unit`
     si se considera sin servidor);
   - `test_mariadb` → `tests/integration/test_dbbridge_mariadb.mojo` (requiere
     servidor/DSN; guardas/condiciones de entorno);
   - `test_postgres` → `tests/integration/test_dbbridge_postgres.mojo`;
   - adaptar a `TestSuite` y a `raises`; mantener nombres de contrato.
6. Actualizar `tools/ci/check_traceability.py` (`REQUIRED_PATHS`), opcional
   `check_selective_compile.py` (sonda que use dbbridge vs `map_cpu` sin
   símbolos), y `scripts/run-modes.sh` (verificar que los modos existentes no
   importan BD; añadir modo/verificación DB si procede).
7. Documentación: `arquitectura-tuxhal.md`, `rules/arquitectura-tux-framework.md`,
   `project.md` (componente/raíces/include/modos), manuales, especificación,
   `MODULARIZACION`, guías, skills.

**Criterio de salida:** `pixi run check`, `pixi run test` (incluyendo suites
DB en entorno disponible), `pixi run test-modes`, `build`/`sdk` sin
regresiones; `map_cpu` IR sin símbolos de BD; `test-sqlite`/`test-mysql` verdes;
`doc-gate` sin warnings; `check_no_malloc` en verde con la política documentada.

**Esfuerzo:** M–L · **Riesgo:** medio (build SQLite, dependencias, tests
diferenciales).

### Fase 4 — Sustituir núcleo y servicios compartidos por capacidades nativas

**Objetivo:** eliminar implementaciones redundantes en `dbbridge` usando
tux-framework.

1. **Copias y buffers:**
   - `core/bytes.mojo`, `sqlite/core/bytes.mojo`, `postgres/core/bytes.mojo`,
     `mariadb/query/result.mojo` (`_copy_bytes_from`/`_string_to_bytes`) →
     `Buffer.copy_from`/`fill` sobre `MutPointer`/`ImmPointer`, o una utilidad
     común `copy_bytes_into` que delegue en `Buffer`/`vectorize`;
   - introducir `ArenaAllocator` por consulta para buffers temporales
     (`_c_string`, buffers de bind, SQL traducido, blobs) y `BufferPool` para
     bloques temporales de tamaño fijo; eliminar uso de `List` en rutas calientes
     donde sea viable.
2. **Detección y `dlopen`:**
   - unificar `_dlopen` de MariaDB/PostgreSQL y `ffi/detection` en un módulo
     reutilizable (candidato: `tux_framework.plugin.loader`/`OwnedDLHandle` o
     nueva utilidad `sys/dynlib`); compartir sonames/candidatos;
   - sustituir `std.os.path.exists` por `sys.fs.path_exists`;
   - mantener `_Global` perezoso; no añadir sondeos de BD a `Runtime.discover()`.
3. **Timeout/cancelación:**
   - sustituir `List[Int64]` + `atomic_load_relaxed` + `usleep` en
     `connection.mojo` por `Event.from_atomic_addr` (o `AtomicFlag` si se
     requiere 64-bit) + `Reactor.wait_flag` con `TscClock.calibrate()` y
     `Watchdog(timeout_ms*1e6)`;
   - considerar un servicio temporizador compartido (`Reactor`/hilo único) para
     evitar un hilo por consulta; conservar `ThreadHandle` para el temporizador
     hasta que `HalExecutor` soporte callbacks (documentar gap);
   - `reactor.wait_flag` devuelve `False` al vencer → llamar
     `sqlite3_interrupt`/`PQcancel`; devolver `True` si consulta terminada.
4. **Métricas y logging:**
   - añadir `Logger` (`sys/log.mojo`) opcional en pool/drivers con
     `would_emit()`; no loggear SQL/secretos;
   - `LatencyHistogram` por conexión/pool para p50/p99/WCET; `begin_cycles`/
     `elapsed_cycles` en puntos de medición si se compila `-Dtux_framework_TELEMETRY=true`;
   - no forzar `Telemetry.record` con `OpId` cerrado; si se desea, ampliar
     contrato explícitamente en otra tarea.
5. **Errores:** mantener `DbError`; añadir `to_hal_error()`/mapeo en la frontera
   de la API del framework; normalizar errores de `threads` a `HalError`.
6. **Pool PostgreSQL:**
   - sustituir `perf_counter_ns`/`clock_gettime` por `TscClock`/`Watchdog`;
     usar `Array[Int64, 2]` en pila (o miembro del estado) para `timespec` en
     lugar de `unsafe_alloc[Int64](2)` por espera;
   - añadir `LatencyHistogram` para tiempo de adquisición y `Logger` para
     descartes/reap (sin `"DEBUG:"` residual);
   - mantener `Mutex`/`CondVar` (promovidos); evaluar `SnapshotAB`/`SeqLock`
     para `PoolStats` si se quiere lectura sin lock; `Event`/`Reactor` no
     sustituyen `CondVar.wait`.
7. **Pool portable (`dbbridge/pool`):** unificar con `postgres/pool` en un pool
   genérico (fábrica de conexión, health check, `on_return`, `lease`, stats);
   usar `Array`/arena para slots fijos, `SeqLock`/`SnapshotAB` para stats,
   `Watchdog` para timeout de adquisición, `Event` para cierre; preservar API
   `Pool`/`PoolConfig`/`PoolStats`.

**Criterio de salida:** copias/servicios sustituidos con equivalencia bit a bit
en datos; timeout/cancelación probados con SQLite y PostgreSQL reales;
pool unificado con tests de lease/health/cierre/timeout; `LatencyHistogram`/
`Logger` activables sin cambiar API; benchmarks sin regresión significativa
(criterios §10); documentación de rutas/fallbacks.

**Esfuerzo:** M–L · **Riesgo:** medio–alto (concurrencia y semántica de timeout).

### Fase 5 — Deduplicación de drivers y endurecimiento

**Objetivo:** reducir deuda y cerrar riesgos conocidos.

1. Extraer capas comunes en `dbbridge`:
   - `DynLib`/carga perezosa y resolución de símbolos (`dlsym`) compartida;
   - base de mapeo de errores (clasificación SQLSTATE/errno/códigos);
   - validación de identificadores/savepoints;
   - guarda transaccional RAII y utilidades de transacción;
   - contrato común de `Row`/`Result`/`Params`/`Value` (sin romper API).
2. Corregir riesgos documentados en `docs/analisis.md`/`INFORME_MEJORAS.md`:
   - SQLite `_StmtCache` compartida sin lock (añadir `Mutex` o documentar
     propiedad/exclusión; preferible lock o inmutable);
   - MariaDB/PostgreSQL `ArcPointer[_ConnCell]` sin lock (mantener contrato
     “una conexión, un hilo” y documentarlo; pool con `Lease`);
   - `PQgetCopyData` copia byte a byte → `Buffer`/copia SIMD; `encode_bytea`
     preasignación; `Row` snapshot y `StringSpan` en accesores;
   - `unsafe_alloc` en `_cond_wait` eliminado;
   - colas/cachés lineales → `simd_hash`/tabla fija si procede;
   - limpieza de `DEBUG` y código muerto;
   - verificar validación UTF-8/`client_encoding` y redacción de secretos.
3. Considerar extensiones de tux-framework sólo si son reutilizables:
   - utilidad genérica `sys/dynlib` (RAII + búsqueda de candidatos) reutilizada
     por plugin y DB;
   - `rt.fastclock.pin_thread` si se requiere afinidad remota;
   - `exec.HalExecutor` con callback/kind adicional para supervisar timeouts
     (evaluar coste/complejidad; no imprescindible si se usa servicio timer).
4. Actualizar `docs/analisis.md`/`INFORME_MEJORAS.md` o consolidar en el nuevo
   informe.

**Criterio de salida:** 0 duplicados de `_dlopen`/`_c_string`/validación;
riesgos de carrera documentados o corregidos; tests de regresión añadidos;
`doc-gate` sin warnings; `check_no_malloc` sin nuevos `malloc/free` C.

**Esfuerzo:** M · **Riesgo:** medio.

### Fase 6 — Pruebas, validación cruzada, rendimiento y documentación

**Objetivo:** cerrar la migración con evidencia.

1. Suite funcional:
   - portar/ampliar tests DBBridge (core, SQLite, MariaDB, PostgreSQL),
     threads (44 + estrés), y añadir tests de los reemplazos (copias SIMD,
     timeout con Reactor/FreeWatchdog, pool unificado, detectores, ABI).
   - pruebas diferenciales: misma secuencia SQL/resultados entre antes y
     después (golden SQL, tipos, errores, transacciones, savepoints, metadatos,
     pool, timeout).
2. Suite de concurrencia: `threads` estrés + sanitizers (TSan macOS, ASan
   Linux), carreras de pool/lease, cancelación concurrente, doble liberación
   de pool/buffer; medición de jitter si aplica.
3. Rendimiento: `bench_db` comparativo (antes/después) con `LatencyHistogram`
   y/o `perf stat`; reportar mediana/p99, µs/op, RSS; sin regresión Pareto;
   `threads` bench de `parallel_for`/spawn.
4. Compilación/portabilidad: `-O3`, `check`, `test`, `test-modes`, `build`,
   `sdk`, cross-compile IR (`aarch64`, `arm64-macos`, `riscv64`) y prueba de
   layout ABI (`size_of`, offsets) en compilación; validar macOS (afinidad
   no-op/HalError) si hay acceso.
5. Documentación y trazabilidad: actualizar todos los documentos obligatorios,
   `BUILD.toml`, `__init__`, `REQUIRED_PATHS`, MCP, skills, changelog del
   proyecto, diagramas Mermaid y fichas de funcionalidades.

**Criterio de salida:** todas las suites y compuertas en verde; evidencia de
benchmark y paridad funcional; documentación sincronizada; sin regresiones
conocidas abiertas.

**Esfuerzo:** M · **Riesgo:** medio (infraestructura de servidores/CI).

### Fase 7 — Cutover y limpieza

1. Retirar symlinks externos y `dbbridge/src/threads` del árbol del workspace;
   mover/confirmar licencias/`NOTICE`/README de módulos adoptados.
2. Eliminar tareas viejas/duplicadas y `tools/mojo_link` si se completó la
   migración de SQLite a `dlopen`; actualizar `pixi.lock`.
3. Publicar notas de migración/breaking changes (si se cambia nombre de
   paquetes o errores `threads` a `HalError`, ofrecer shim/deprecación).
4. Ejecutar de nuevo la matriz completa de compuertas y archivar resultados en
   `docs/`.

**Criterio de salida:** árbol único sin dependencias externas por symlink;
compuertas completas en verde; documentación y release notes actualizadas.

**Esfuerzo:** S · **Riesgo:** bajo–medio.

---

## 9. Estimación de esfuerzo

> **Nota de formato:** conforme al criterio de `DBBridge.mojo/docs/INFORME_MEJORAS.md`
> y para evitar predicciones temporales, el esfuerzo se expresa en escala
> relativa: **S** (cambio acotado, 1–2 módulos), **M** (varios módulos o
> contrato nuevo), **L** (cambio arquitectónico/API). No se asignan plazos.

### 9.1 Desglose por paquete de trabajo

| ID | Paquete | Fase | Esfuerzo | Dependencias | Archivos/superficie estimada | Riesgo |
|---|---|---|---:|---|---:|---:|
| WP-01 | Línea base, goldens, decisión de arquitectura | 0 | S–M | — | docs + scripts de captura | Bajo |
| WP-02 | Promoción `threads` (sintaxis, errores, BUILD/`__init__`, tests 44 + estrés) | 1 | M | WP-01 | 7 módulos + `tests/` + CI/docs | Medio |
| WP-03 | Sustitución interna `threads` (`num_cpus`, afinidad, `Event`, buffers) | 2 | S–M | WP-02 | 3–4 módulos + tests | Bajo–Medio |
| WP-04 | Alta de `tux_framework_db`, moviendo fuentes y dependencias Pixi/include/CI | 3 | M–L | WP-01, WP-02 | 4 paquetes + `BUILD.toml`/`pixi.toml`/scripts/MCP | Medio |
| WP-05 | SQLite a `dlopen` y eliminación del interceptor de enlace | 3 | M | WP-04 | `sqlite/core/ffi.mojo` + tests/build | Medio |
| WP-06 | Migración de pruebas DBBridge a `TestSuite` y categorías tux | 3 | M | WP-04 | 4 suites + fixtures/DSN guards | Medio |
| WP-07 | Copias/buffers a `Buffer`/`ArenaAllocator`/`BufferPool` | 4 | M | WP-04 | `core/bytes`, `sqlite/postgres/core/bytes`, `mariadb/query/result`, `params`/`result` | Bajo–Medio |
| WP-08 | Detección/`dlopen` unificados + `sys.fs` | 4 | M | WP-04, WP-05 | `ffi/detection`, `_dlopen` ×2, `_ffi` ×2 | Medio |
| WP-09 | Timeout/cancelación con `Event`/`Reactor`/`TscClock`/`Watchdog` | 4 | M–L | WP-02, WP-04 | `connection.mojo`, tests SQLite/PG | Medio–Alto |
| WP-10 | Pool PostgreSQL (timers, timespec, métricas, logger) y pool portable unificado | 4–5 | L | WP-02, WP-07, WP-09 | `postgres/pool/pool.mojo`, `dbbridge/pool`, adaptadores | Alto |
| WP-11 | Deduplicación de drivers (errores, transacciones, params/result, ABI) | 5 | M | WP-04, WP-07 | adaptadores + utilidades comunes | Medio |
| WP-12 | Suite de validación (diferencial, estrés, sanitizers, ABI, benchmarks, cross-compile) | 6 | M | WP-02..WP-11 | `tests/` + `bench/` + CI | Medio |
| WP-13 | Documentación y trazabilidad (mapas, manuales, spec, modularización, guías, skills) | 1–7 | M | todas | `docs/`, `.trae/rules/`, `skills/`, `BUILD.toml` | Medio |
| WP-14 | Cutover y limpieza | 7 | S | WP-04..WP-13 | raíces, symlinks, `pixi.lock`, release notes | Bajo |
| | **Total relativo** | | **~2 L + 5 M + 3 S–M** | | | **Medio–Alto** |

### 9.2 Ruta crítica y paralelización

- **Ruta crítica:** WP-01 → WP-02 → WP-04 → WP-07/WP-08/WP-09 → WP-10 → WP-12 → WP-14.
- **Paralelizable una vez WP-04:** WP-07 (memoria/copias), WP-08 (loader),
  WP-11 (dedup) y WP-13 (documentación temprana de arquitectura) pueden
  avanzar en paralelo, excepto donde compartan `core/*`/adaptadores.
- **Mayor incertidumbre:** WP-09 (cancelación cross-engine con Reactor/Event y
  ausencia de callback en `HalExecutor`) y WP-10 (pool thread-safe con CondVar
  y semántica de lease).
- **Recomendación de secuencia:** no empezar WP-10 antes de WP-02 (threads
  promovido y estable), porque el pool PostgreSQL depende de `Mutex`/`CondVar`.

### 9.3 Esfuerzo por área de riesgo

| Área | Esfuerzo | Motivo |
|---|:---:|---|
| Concurrencia/hilos | M | Normalización 1.3 + errores + tests de estrés/sanitizers; no sustituible por tux |
| Build/FFI | M–L | `pixi`, SQLite `dlopen` vs link, símbolos por plataforma |
| Memoria/rendimiento | M | Refactor de `List`/`String`/copias a `Buffer`/arena por fases |
| Pool/lease | L | Unificación de dos pools y sincronización con CondVar |
| Drivers/dominio | M | Extenso pero mecánico/deduplicable; conservar API |
| Pruebas/CI/docs | M | Nuevas categorías, servidores diferenciales, trazabilidad documental |

---

## 10. Criterios de validación y pruebas

### 10.1 Matriz de paridad funcional

| Capa | Suite de referencia actual | Suite destino en tux-framework | Criterio de aceptación |
|---|---|---|---|
| Núcleo DB (sin BD) | `DBBridge/test/test_core.mojo` (12 `test_*`) | `tests/unit/test_dbbridge_core.mojo` (o split) | 100 % tests verdes; mismas salidas de dialecto/errores/config/DSN |
| SQLite en memoria | `test_sqlite.mojo` (7 `test_*`) | `tests/integration/test_dbbridge_sqlite.mojo` (o `unit` según categoría) | CRUD, tipos, NULL, blobs, errores, transacciones, savepoints, metadatos, pool, timeout, límites Int64 |
| MariaDB real | `test_mariadb.mojo` (4 `test_*`) | `tests/integration/test_dbbridge_mariadb.mojo` | Igual con DSN de entorno; fallo de entorno explícito si falta |
| PostgreSQL real | `test_postgres.mojo` (3 `test_*`) | `tests/integration/test_dbbridge_postgres.mojo` | Igual con `DBBRIDGE_TEST_PG_DSN`; incluir `test_live_query_timeout` |
| `threads` unitario | `threads.mojo/tests/test_threads.mojo` (44 `test_*`) | `tests/unit/test_threads*.mojo` (o suite dividida) | 44/44 verdes; preservar nombres/contratos de cada test |
| `threads` estrés/sanitizers | `stress_threads.mojo`, `run_stress.sh` | `tests/stress/` o tarea CI equivalente | 0 fallos aritméticos, 0 warnings TSan/ASan/LSan (matriz por SO) |
| Ejemplos DBBridge | `examples/01..05` | `examples/` del proyecto (o `tests/integration`) | Salida/exit code idénticos a la línea base |
| Docstrings | `pixi run doc-gate` | tarea conservada | 0 warnings de `mojo doc --diagnose-missing-doc-strings` |

**Pruebas de contrato específicas obligatorias:**

1. **API pública sin ruptura:** compilar y ejecutar snippets de consumidor que
   usan sólo los re-exports de `dbbridge` (`_ConnImpl` privado no se expone).
2. **Dialecto:** casos con `?` en literales, identificadores, comentarios
   `--`/`/* */`, cadenas `$tag$`, dobles comillas (goldens actuales).
3. **Errores:** tabla completa de `DbErrorKind` por motor (códigos/SQLSTATE/
   errno/mensajes), `is_constraint_violation`, `is_connection_error`,
   `is_retryable`, `last_error`, SQL adjunto, native_code.
4. **Transacciones:** commit, rollback explícito, rollback RAII al destruir,
   savepoints/release/rollback_to, `begin_with` niveles de aislamiento.
5. **Parámetros/resultados:** todos los tipos `Params` y `Value`, `NULL` vs
   `0`/`""`, blobs con NUL, `Int64.min/max`, iteración de `Result`, accesores
   por nombre/índice, `opt_*`, `limit_rows`, `last_insert_id`.
6. **Pool:** reutilización, agotamiento con `timeout`, validación de salud,
   descarte de conexiones cerradas, cierre, `PoolStats`; versión unificada con
   `Lease`, `max_lifetime`, `max_idle`, `on_return`, `reap`, `PoolRef`.
7. **Timeout/cancelación:** consulta lenta con `timeout_ms` en SQLite y
   PostgreSQL → `DbErrorKind.timeout`; conexión reutilizable; no deja hilos
   huérfanos; `Watchdog`/`Reactor`/`Event` liberados correctamente.
8. **Threads:** los 44 tests + escenarios de carrera/visibilidad; afinidad
   Linux y no-op/error macOS; `TypedPool` origen; destructor de pool; errores
   tipados; `parallel_for` con `n_tasks` 0/1/N.
9. **ABI/layout:** `size_of[MysqlBind]()==112`, `size_of[_MysqlFieldPrefix]()==120`
   en LP64; `size_of`/`align_of` de `Event`/`Atomic`/`TaskSlot`/`BufferPool`
   según arquitectura; prueba de compilación cruzada de IR.
10. **Memoria:** comprobar que las rutas convertidas a `Buffer`/`Arena`/
    `BufferPool` no escapan ni doble-liberan; tests con sanitizers.

### 10.2 Compuertas de calidad del proyecto

Antes de cerrar cada fase, ejecutar como mínimo:

```bash
pixi run check          # no_malloc, abi_versions, traceability (+ rutas BD), selective_compile
pixi run test           # suites unit/kat/integration/constant_time/conformance/arch/performance
pixi run test-modes     # Mojo-only / MAX-only / combinado (+ DB si se añade modo)
pixi run build          # ejemplos + driver C23 (si aplica)
pixi run sdk            # si cambia ABI/C/empaquetado
python3 tools/ci/check_no_malloc.py
python3 tools/ci/check_abi_versions.py
python3 tools/ci/check_traceability.py
python3 tools/ci/check_selective_compile.py
python3 tools/ci/migrate_async_tokens.py --check --to-unstable
```

Criterios específicos:

- **`check_selective_compile`:** `examples/map_cpu.mojo` no debe emitir
  símbolos de `dbbridge`/`sqlite`/`postgres`/`mariadb`/`threads` no usados
  (ampliar `FORBIDDEN_SYMBOLS` si se integra en el mismo root; con componente
  separado basta verificar que el ejemplo no incluye la raíz DB).
- **`check_traceability`:** añadir las rutas nuevas a `REQUIRED_PATHS`; todos
  los imports deben resolver desde las raíces de inclusión; sin sintaxis
  obsoleta (`@always_inline` eliminado de `threads`); frontera de corrutinas
  intacta.
- **`check_no_malloc`:** sin `malloc/free` C nuevos; documentar en una ficha la
  política de asignación de `dbbridge` y el plan de reducción; no usar la
  cadena vacía de cumplimiento para ocultar `List`/`unsafe_alloc`.

### 10.3 Validación de rendimiento y regresión

- **Antes/después** con entorno fijado (CPU affinity `taskset -c 0`, governor
  estable, mismas versiones de libs).
- **DB:** `DBBRIDGE_BENCH_N=100` o mayor; operaciones insert/select/update/
  delete por motor; medir mediana/p95/p99, µs/op, RSS; usar además
  `perf stat -e cycles,instructions,cache-misses,branch-misses` y/o
  `callgrind` (`Ir`) cuando proceda.
- **Pool/timeout:** latencia de adquisición y cancelación con
  `LatencyHistogram` (p50/p99/wcet); 0 fugas de hilos/fds; jitter razonable en
  host compartido y criterio estricto en entorno aislado.
- **Threads:** `parallel_for` y `spawn/join` comparados con los datos del
  README de threads (~14 µs por spawn+join; `fetch_add` ~2,4 ns sin
  contención); no degradar > umbral acordado (p. ej. >5 % mediana o >10 % p99
  sin ganancia justificada); no aplicar reglas de compresión (Pareto
  text/src/json/bin) fuera de su contexto.
- **Criterio:** ausencia de regresión significativa en cualquier motor y
  arquitectura medida; cualquier mejora debe tener medición reproducible y no
  basarse en smoke test de una sola corrida.

### 10.4 Validación multi-plataforma y multiarquitectura

- **Linux x86_64:** ejecución completa de suites, estrés, sanitizers ASan,
  benchmarks.
- **Linux ARM64 / macOS arm64:** ejecución de suites/sanitizers según
  disponibilidad; validar afinidad (Linux real, macOS no-op o `HalError`
  según contrato decidido), `.dylib` y `dlopen`, layout de blobs.
- **RISC-V 64 / LoongArch64:** emisión de IR/LVM cruzada
  (`--emit llvm --target-triple ...`) para sondas y módulos nuevos; si hay
  hardware, ejecución de suites; los ABI LP64 y `comptime if` deben compilar.
- **Fallbacks:** verificar rutas `io_uring→epoll→busy`, `kqueue→busy`,
  `pin_to_cpu`/`mlockall` en macOS, ausencia de libpq/libmariadb (detección
  devuelve `False`, `available_backends` degrada a SQLite).

### 10.5 Validación de seguridad y resiliencia

- **Secretos:** `redact_dsn` en toda salida de error/log; no incluir contraseña
  en `conninfo` ni mensajes; evaluar `crypto.params.secure_zero` para buffers
  temporales de credenciales.
- **Integridad de datos:** rechazo de truncación MariaDB, overflow de enteros,
  UTF-8 inválido, SQL vacío/NUL, errores de clase correcta; sin `abort` fuera
  de invariantes.
- **Concurrencia:** pruebas de carrera bajo TSan/ASan o estrés; sin doble
  liberación de buffers/pool; `Lease` y `PoolRef` sin handles escapados;
  `Event`/`Watchdog` sin punteros colgantes.
- **Degradación:** si falta `libpq`/`libmariadb`, el motor no está
  disponible y no se rompe SQLite ni la compilación Mojo-only; si falla
  `pin_to_cpu`/`mlockall`, degradación segura documentada.

### 10.6 Criterios de aceptación final

Se considera completada la migración cuando:

1. `pixi run check` (con nuevas rutas/traceability) en verde.
2. `pixi run test` incluye y supera **todas** las suites de tux-framework,
   `threads` (44+estrés) y `dbbridge` (core, SQLite; MariaDB/PostgreSQL según
   entorno) sin fallos ni tests omitidos silenciosamente.
3. `pixi run test-modes` en verde (y modo BD si se define).
4. `pixi run build` y `pixi run sdk` en verde; cross-compile IR verificado.
5. `doc-gate` sin warnings; documentación obligatoria actualizada y
   `REQUIRED_PATHS` coherente.
6. Benchmarks sin regresión relevante y con evidencia de medición.
7. `threads` sin `@always_inline`/`compat`; `dbbridge` sin symlinks; API
   pública compatible (o plan de deprecación si cambia).
8. Riesgos de concurrencia/secretos/ABI resueltos o documentados con pruebas.

---

## 11. Riesgos y mitigaciones

| ID | Riesgo | Probabilidad | Impacto | Mitigación |
|---|---|:---:|:---:|---|
| R1 | Romper `parallel_for`/`WorkerPool`/`TypedPool` al intentar sustituirlos por `HalExecutor`/`Reactor` | Media | Alto | No sustituir; promover `threads`; conservar 44 tests + estrés + sanitizers |
| R2 | `threads` con `@always_inline`/`compat` rompe `check_traceability` o builds | Alta si se copia tal cual | Medio | Migrar a `@inline(.always)` y eliminar `compat`; añadir a CI |
| R3 | SQLite `external_call` falla en `mojo run` (JIT) al integrar en tux | Alta si no se cambia | Alto | Migrar SQLite a `dlopen`/`OwnedDLHandle`; alternativa AOT/flags `-Xlinker` en todos los caminos |
| R4 | Colisiones de nombres/paquetes e imports al añadir `dbbridge`/`threads` a `-I src` | Media | Medio–Alto | Componente/raíz dedicada `tux_framework_db` y `tux_framework.threads`; no meter paquetes motor en `src` raíz |
| R5 | Complejidad de pool unificado: `Lease`, `CondVar` con timeout, `PoolRef`, handles escapados | Alta | Alto | Reutilizar el pool PostgreSQL probado como base; mantener `Mutex`/`CondVar`; añadir tests de estrés/lease antes de tocar API |
| R6 | `unsafe_alloc`/`List`/`ArcPointer` incumplen cero asignación en caliente | Alta | Medio–Alto | Plan por fases con `ArenaAllocator`/`Buffer`/`BufferPool`; medir; documentar brecha; no falsear cumplimiento |
| R7 | Timeout/cancelación con `Reactor`/`Event` cambia semántica (un hilo por consulta vs servicio compartido, granularidad ms de `park_ns`) | Media | Alto | Probar SQLite/PG reales; `Watchdog`/`TscClock` como plazo real; mantener compatibilidad `timeout_ms`; medir jitter |
| R8 | `HalExecutor` no soporta callbacks de cancelación; extenderse mal puede romper la frontera de corrutinas/selectividad | Media | Medio | Mantener temporizador con `ThreadHandle` inicialmente; evaluar extensión en módulo separado con tests y revisión de `check_traceability` |
| R9 | Diferencias macOS/Linux (afinidad no-op vs `HalError`, `dlopen` `.dylib`, blobs pthread, sanitizers) | Media | Medio | Definir contrato explícito de `pin_current_to_cpu`; CI en ambos SO; tests condicionales por `CompilationTarget` |
| R10 | ABI LP64 `MYSQL_BIND`/`MYSQL_FIELD` o punteros `Int` de 64 bits en RISC-V/LoongArch | Media | Alto | Compilar con asserts `size_of`/offsets en todos los targets; añadir test `arch`; validar con IR cruzado y hardware si disponible |
| R11 | Regresión de rendimiento por indirecciones/adaptadores/arenas mal dimensionadas | Media | Medio | Medir antes/después con `perf`/callgrind; benchmarks con p50/p99; no microoptimizar sin evidencia |
| R12 | Servidores PostgreSQL/MariaDB ausentes en CI | Alta | Medio | Mantener fallo de entorno explícito (no skip silencioso); documentar DSN; añadir contenedores/fixtures si el proyecto lo permite |
| R13 | Deriva documental/trazabilidad | Alta en cambios grandes | Medio | Actualizar en cada fase: mapas de arquitectura, `project.md`, manuales, spec, `MODULARIZACION`, `BUILD.toml`, `__init__`, skills, `REQUIRED_PATHS` |
| R14 | Secretos en errores/logs o `conninfo` | Media | Alto | `redact_dsn` obligatorio; `Logger` sin SQL/credenciales; revisar mensajes de drivers; `secure_zero` si se adoptan buffers de credenciales |
| R15 | Fugas/uso tras liberar en pools y timers al refactorizar ownership | Media | Alto | Revisar orígenes/lifetime; `TypedPool`/`Lease`; sanitizers; pruebas de destructor y cancelación |
| R16 | Licencias/atribución al incorporar código de terceros | Baja | Medio | Conservar `LICENSE`/`NOTICE` (Apache-2.0, crédito MIT flare) y documentar en el proyecto |

---

## 12. Recomendaciones de implementación

### 12.1 Recomendaciones estratégicas

1. **Adoptar la Opción A** (`src/tux_framework_db/` + `tux_framework/threads/`)
   en lugar de fusionar todo en `src/tux_framework/`; preserva la compilación
   selectiva, el aislamiento Mojo-only/MAX-only y la claridad del grafo.
2. **Promover `threads` antes de tocar los drivers**: es la base de la
   concurrencia de `postgres/pool` y del timeout de `connection`. Sin esa capa
   estable, refactorizar pools/timeout es inseguro.
3. **No sustituir lo que no tiene equivalente**: `ThreadHandle`,
   `parallel_for`, `WorkerPool`, `TypedPool`, `AtomicCounter`, `Mutex`,
   `CondVar` deben quedarse (promovidos). `HalExecutor` no es un pool de hilos;
   `SeqLock`/`SnapshotAB` no son mutex; `BufferPool` no es un pool de
   conexiones; `max.algorithm.parallelize` no es viable en el componente nativo.
4. **Sustituir por prioridad de retorno y riesgo:** primero copias/buffers y
   detección/`dlopen` (bajo riesgo, alto beneficio), después timeout con
   `Event`/`Reactor`/`TscClock`/`Watchdog`, luego pool unificado y dedup de
   drivers; dejar la reescritura de `Result/Row` a vistas/arena como fase
   posterior con mediciones.
5. **Preservar la API pública de `dbbridge` y los tipos de dominio**; cualquier
   cambio de nombres/errores debe tener shim/deprecación y documentación.
6. **Mantener el contrato de errores de BD**: `DbError`/`DbErrorKind` con
   SQLSTATE/sql/native_code/retryable; convertir a `HalError` sólo en la
   frontera del framework; no perder clasificación.
7. **Convertir SQLite a `dlopen`** para uniformar con PostgreSQL/MariaDB y
   eliminar el interceptor Python; si no se acepta, centralizar flags de
   enlace en todos los caminos de compilación/ejecución (incluidos MCP y
   benchmarks) y documentar.
8. **Unificar el pool**: usar `postgres/pool` como referencia funcional
   (lease, health check, `on_return`, `max_lifetime`, `max_idle`, `reap`) y
   extenderlo a SQLite/MariaDB con una capa común; no mantener dos modelos
   divergentes.
9. **Aplicar `-O3` en todas las compilaciones** (scripts, tests, benchmarks,
   MCP) y conservar `-Dtux_framework_TELEMETRY=true` como opción separada.
10. **Mantener la paridad de plataformas** en cada fase: compuertas Linux
    x86_64/ARM64 y macOS; no dejar rutas macOS “para después”.

### 12.2 Recomendaciones tácticas de código

- **`threads` a `tux_framework.threads`:**
  - reemplazar `@always_inline` → `@inline(.always)`;
  - `Atomic[Int64]` directo (sin `compat`);
  - `num_cpus` → `rt.sched.online_cpus()`;
  - `pin_current_to_cpu` → `rt.fastclock.pin_to_cpu` con contrato documentado
    (decidir no-op macOS vs `HalError(not_supported)`; recomendar mantener
    no-op para compatibilidad con `threads` o adaptar claramente en el wrapper);
  - errores: mapear a `HalError` (`invalid_argument`, `out_of_memory`,
    `device_fault`) manteniendo wrappers si se requiere `Error`;
  - conservar nombres de tipos/funciones para no romper consumidores.
- **`dbbridge` core:**
  - introducir una capa `Copy`/`Buffers` que use `Buffer.copy_from`/`fill` y
    `ArenaAllocator` por operación; adaptar `Params`/`Result` para reducir
    copias sin cambiar firmas públicas;
  - usar `simd_hash` para la clave de caché SQLite y eventual caché
    PostgreSQL/MariaDB; mantener comparación de colisión por longitud+bytes;
  - no pasar `DbError` por `Error` genérico salvo lanzamiento final: conservar
    el tipo en capas internas y convertir en la frontera que lo requiera.
- **Timeout/cancelación:**
  - usar `Event.from_atomic_addr` o `AtomicFlag` en memoria de contexto de
    duración controlada; `Watchdog.create(UInt64(timeout_ms) * 1_000_000)` como
    plazo real y `TscClock` calibrado una vez (por conexión/servicio);
  - `Reactor.wait_flag(flag_addr, budget_cycles, clock, allow_park=True)` en el
    hilo temporizador; si retorna `False` al vencer, invocar `interrupt()`
    (SQLite) o `cancel()` (PostgreSQL);
  - un `Reactor` por temporizador puede crear fds por consulta: preferible un
    servicio temporizador compartido (hilo + reactor) o reutilizar reactor
    mientras exista la consulta; documentar el coste y liberar con `__deinit__`.
- **Pool:**
  - sustituir `perf_counter_ns`/`clock_gettime` por `TscClock`/`Watchdog`;
  - `Array[Int64, 2]` en pila/estructura para `timespec` (elimina
    `unsafe_alloc` en `_cond_wait`);
  - `LatencyHistogram` por pool (protegido o por hilo) y `Logger`;
  - conservar `Mutex`/`CondVar`; evaluar `SnapshotAB`/`SeqLock` sólo para
    snapshots de `PoolStats`; `Event` para `closed`/stop;
  - unificar con `dbbridge/pool` sin romper `PoolConfig`/`PoolStats` (mapear
    campos o mantener fachada compatible).
- **FFI/carga dinámica:**
  - crear una utilidad común de carga (`DynLib`/`OwnedDLHandle` con búsqueda de
    candidatos y `_Global` perezoso) usada por `postgres`, `mariadb`, `sqlite`
    y `ffi/detection`;
  - sustituir `std.os.path.exists` por `sys.fs.path_exists`; no usar
    `plugin` ABI de hardware para funciones SQL, pero sí su patrón RAII/KAT;
  - documentar sonames mínimos y versiones (`sqlite>=3.55`, `libpq>=17.12`,
    `mariadb-connector-c>=3.4.12`).
- **Documentación/ejecución:**
  - añadir ejemplos de integración que usen sólo API pública;
  - actualizar `tools/ci/check_traceability.py`, `check_selective_compile.py`,
    `scripts/run-tests.sh`, `tools/bench/run_matrix.py` y el MCP local para
    incluir la nueva raíz y `-O3`;
  - documentar licencias/atribuciones y la política de asignación dinámica.

### 12.3 Recomendaciones de gobernanza y seguimiento

- Crear una **ficha de decisión (ADR)** en `docs/MODULARIZACION-TUX-FRAMEWORK.md`
  para la Opción A y otra para el contrato de afinidad en macOS y errores
  `threads`→`HalError`.
- Definir un **presupuesto de rendimiento** por operación DB (SQLite, MySQL,
  PostgreSQL) y por pool (adquisición/liberación) antes de la fase 4; repetir
  la medición en cada cambio estructural.
- Mantener una **lista de exclusión explícita** (lo que no se sustituye) en
  `arquitectura-tuxhal.md` para evitar que futuras iteraciones intenten
  reemplazar `parallel_for`/`Mutex`/`Pool` por piezas que no son equivalentes.
- Conservar los **tests de estrés/sanitizers de `threads`** como compuerta
  permanente, no solo de migración.

---

## 13. Referencias

### 13.1 Documentación y reglas del proyecto

- `.trae/rules/project.md` — reglas del proyecto, máximo aprovechamiento, Mojo 1.3 y compuertas.
- `.trae/rules/arquitectura-tuxhal.md` — mapa de arquitectura y checklist §3.
- `rules/arquitectura-tux-framework.md` — copia de referencia de arquitectura.
- `docs/MODULARIZACION-TUX-FRAMEWORK.md` — separación en componentes y contrato HAL↔MAX.
- `docs/MANUAL-FUNCIONALIDADES-TUX-FRAMEWORK.md` — catálogo funcional.
- `docs/CRYPTO-PERFORMANCE-REPORT.md` — estilo de informe de rendimiento/validación.
- `docs/ESPECIFICACION-FRAMEWORK-TUX-HETEROGENEO.md` — requisitos y anexos.

### 13.2 Documentación de dbbridge y threads

- `dbbridge/README.md`, `dbbridge/docs/ARCHITECTURE.md`, `dbbridge/docs/TESTING.md`.
- `dbbridge/docs/INFORME_MEJORAS.md` (línea base de fases 0–7, benchmark y estado de pruebas).
- `dbbridge/docs/analisis.md` (auditoría profunda de rendimiento y deuda).
- `threads.mojo/README.md`, `threads.mojo/docs/INFORME_ARQUITECTURA.md`,
  `threads.mojo/CHANGELOG.md`, `threads.mojo/pixi.toml`, `threads.mojo/NOTICE`.

### 13.3 Código fuente clave de `threads`

- `dbbridge/src/threads/__init__.mojo`
- `dbbridge/src/threads/ffi.mojo`
- `dbbridge/src/threads/atomic.mojo`
- `dbbridge/src/threads/thread.mojo`
- `dbbridge/src/threads/mutex.mojo`
- `dbbridge/src/threads/parallel.mojo`
- `dbbridge/src/threads/pool.mojo`
- `threads.mojo/compat/threads_compat.mojo`

### 13.4 Código fuente clave de `dbbridge`

- `dbbridge/src/dbbridge/{__init__,connection}.mojo`
- `dbbridge/src/dbbridge/core/{__init__,bytes,config,dialect,options,params,result,types}.mojo`
- `dbbridge/src/dbbridge/ffi/{__init__,detection}.mojo`
- `dbbridge/src/dbbridge/pool/{__init__,pool}.mojo`
- `dbbridge/src/dbbridge/drivers/{sqlite,postgres,mariadb}/adapter.mojo`
- `dbbridge/src/sqlite/core/{ffi,database,bytes}.mojo`, `sqlite/session/{connection,transaction}.mojo`,
  `sqlite/query/{statement,params,result}.mojo`, `sqlite/types/*`
- `dbbridge/src/mariadb/core/{_dlopen,_ffi,_exec}.mojo`, `mariadb/session/{connection,transaction}.mojo`,
  `mariadb/query/{params,result}.mojo`, `mariadb/types/{config,errors}.mojo`
- `dbbridge/src/postgres/core/{_dlopen,_ffi,_cell,bytes}.mojo`,
  `postgres/pool/pool.mojo`, `postgres/session/connection.mojo`,
  `postgres/query/{params,result,copy,copyfmt}.mojo`, `postgres/types/{config,sqlstate,text}.mojo`

### 13.5 Capacidades nativas de tux-framework referenciadas

- `src/tux_framework/exec/{queue,event,executor,task,stream,graph,reactor,coro_ops}.mojo`
- `src/tux_framework/memory/{pool,zerocopy}.mojo`
- `src/tux_framework_common/memory/{buffer,arena}.mojo`
- `src/tux_framework/rt/{fastclock,sched,policy,tdma,corert}.mojo`
- `src/tux_framework/sys/{log,signals,fs,power,tuning,datapath}.mojo`
- `src/tux_framework_common/contracts/{errors,config,logging,domain,capabilities}.mojo`
- `src/tux_framework/core/{runtime,telemetry}.mojo`
- `src/tux_framework/plugin/{loader,driver_abi,hooks}.mojo`,
  `src/tux_framework/backend/{plugin_bridge,cpu_simd}.mojo`
- `src/tux_framework/{crc/*,crypto/*,storage/resilience.mojo,wire/pdu_codec.mojo,ipc/*}.mojo`
- `tools/ci/{check_no_malloc,check_abi_versions,check_traceability,check_selective_compile,migrate_async_tokens}.py`
- `scripts/{run-tests.sh,run-modes.sh,build-release.sh,package-sdk.sh}`

### 13.6 Comandos de reproducción

```bash
# tux-framework
pixi run check
pixi run test
pixi run test-modes
pixi run build && pixi run sdk
pixi run mojo build --emit llvm --target-triple aarch64-unknown-linux-gnu probe.mojo
pixi run mojo build --emit llvm --target-triple arm64-apple-macos14 probe.mojo
pixi run mojo build --emit llvm --target-triple riscv64-unknown-linux-gnu probe.mojo

# DBBridge (estado actual, con su pixi)
pixi run test-sqlite
pixi run test-mysql
DBBRIDGE_TEST_PG_DSN='host=/var/run/postgresql port=5432 user=postgres dbname=postgres' pixi run test-postgres
pixi run doc-gate
pixi run examples
DBBRIDGE_BENCH_N=100 pixi run bench

# threads (con su pixi)
pixi run test
pixi run stress
pixi run stress-tsan   # macOS
pixi run stress-asan   # Linux
pixi run lint
pixi run format-check
```

---

## 14. Apéndices

### Apéndice A — Inventario rápido de funciones por módulo de `threads`

| Módulo | Funciones/tipos | Firmas resumidas |
|---|---|---|
| `ffi` | `OpaquePtr`, `I64Ptr`, `NULL`, `opaque_ptr`, `i64_ptr` | `opaque_ptr(address: Int) -> OpaquePtr`, `i64_ptr(address: Int) -> I64Ptr` |
| `atomic` | `atomic_fetch_add`, `atomic_load_*`, `atomic_store_*`, `atomic_fence_*`, `AtomicCounter`, `AtomicFlag` | `fetch_add(delta: Int64=1) -> Int64`; `set()/is_set()/clear()/raw()/set_value(Int64)` |
| `thread` | `StartFn`, `ThreadHandle`, `pin_current_to_cpu`, `num_cpus`, `current_thread_id`, `yield_now` | `spawn[start](arg) raises -> ThreadHandle`; `join(mut self) raises`; `pin_to_cpu(cpu) raises` |
| `mutex` | `MUTEX_BYTES`, `COND_BYTES`, `Mutex`, `MutexRef`, `CondVar`, `CondVarRef` | `lock()`, `unlock()`, `try_lock() -> Bool`, `with_lock[body](ctx)`, `wait(MutexRef)`, `signal()`, `broadcast()` |
| `parallel` | `WorkFn`, `TaskFn[T]`, `ThreadGroup`, `join_all`, `spawn_n`, `parallel_for` | `spawn_n[start](n, ctx, stride=0) raises -> ThreadGroup`; `parallel_for[work](n_tasks, ctx, num_workers=0) raises` |
| `pool` | `WorkerFn`, `PoolTaskFn[T]`, `WorkerPool`, `TypedPool[T, origin]` | `start[work](n, ctx) raises`; `request_stop()`, `join() raises`, `shutdown() raises`, `pin_all() raises` |

### Apéndice B — Correspondencia rápida `dbbridge` → tux-framework

| Necesidad | Pieza tux-framework recomendada | Tipo de uso |
|---|---|---|
| Copia SIMD de bytes | `tux_framework_common.memory.Buffer.copy_from` | Sustitución de copias |
| Buffer temporal por consulta | `ArenaAllocator.allocate_buffer`/`alloc` | Sustitución de `List`/heap temporal |
| Pool de buffers temporales | `tux_framework.memory.pool.BufferPool` | Patrón de slots fijos (no conexiones) |
| Reloj monotónico/plazo | `rt.fastclock.TscClock`, `Watchdog` | Tiempos de timeout y pool |
| Percentiles/WCET | `rt.fastclock.LatencyHistogram` | Métricas de latencia |
| Espera de bandera/spin/park | `exec.reactor.Reactor.wait_flag`, `park_ns`, `read_hw_cycles`, `cpu_relax` | Timeout/cancelación, esperas |
| Bandera atómica 0/1 | `exec.event.Event.from_atomic_addr` | Parada/notificación (sustituye `AtomicFlag` booleano) |
| Cola de índices lock-free | `exec.queue.MpmcQueue` (región alineada, capacidad 2^n) | Opcional para cola de trabajos/handles |
| Snapshot/estadísticas | `exec.queue.SeqLock`, `SnapshotAB` | Opcional para `PoolStats`/config readonly |
| CPUs y afinidad | `rt.sched.online_cpus`, `rt.fastclock.pin_to_cpu(s)`, `rt.policy.bind_*` | Sustituye `num_cpus`/`pin_current_to_cpu`; opcional RT |
| Logger | `sys.log.Logger` (+ `LogLevel`/`LogSink`/`format_log`) | Nuevo logging con `would_emit` |
| FS/proc | `sys.fs.path_exists`, `read_text_or_empty` | Detección/sondas |
| Errores de frontera | `contracts.errors.HalError`/`HalErrorKind` | Conversión desde `DbError` |
| Carga dinámica RAII | `OwnedDLHandle`/`_Global` (patrón `plugin_bridge`), `resolve_library_path`; `sys.fs` | Unificar `_dlopen`/`detection` |
| Hash de clave | `sys.datapath.simd_hash` | Cache de sentencias (no criptográfico) |
| WAL/CRC/integridad | `storage.resilience` (`WalWriter`/`golden_*`/`record_crc`), `crc/*` | Opcional cache/checkpoint; no actual |
| Corrutinas | `exec.coro_ops` (`await_event`/`await_join`/`await_race`) | Sólo si se añade API async; sin tokens fuera de `coro_ops` |

### Apéndice C — Ficheros y artefactos a actualizar en la migración

| Ámbito | Archivos/acciones |
|---|---|
| Estructura | `src/tux_framework/threads/`, `src/tux_framework_db/{BUILD.toml,dbbridge,sqlite,postgres,mariadb,__init__.mojo}` |
| Build/entorno | `pixi.toml`, `pixi.lock`, `src/tux_framework/BUILD.toml`, `src/tux_framework/__init__.mojo`, `src/tux_framework_db/BUILD.toml` |
| Scripts/tareas | `scripts/run-tests.sh`, `scripts/run-modes.sh`, `scripts/build-release.sh`, `tools/bench/run_matrix.py`, nuevos runners DB |
| CI/trazabilidad | `tools/ci/check_traceability.py` (`REQUIRED_PATHS`), `check_selective_compile.py` (sonda/forbidden), `check_no_malloc.py` (revisión política), `check_abi_versions.py` (si toca ABI) |
| Tests | `tests/unit/test_threads*.mojo`, `tests/unit/test_dbbridge_core.mojo`, `tests/integration/test_dbbridge_{sqlite,mariadb,postgres}.mojo`, `tests/arch/test_db_abi_layouts.mojo`, `tests/benchmark/bench_db*.mojo`, `tests/fixtures/` |
| MCP | `.trae/mcp/mojo_server.py` (`UMBRELLA_INCLUDES`/`DOC_INCLUDES` y perfil), `.trae/mcp.json` si cambia |
| Documentación | `.trae/rules/project.md`, `.trae/rules/arquitectura-tuxhal.md`, `rules/arquitectura-tux-framework.md`, `docs/MODULARIZACION-TUX-FRAMEWORK.md`, `docs/MANUAL-FUNCIONALIDADES-TUX-FRAMEWORK.md`, `docs/MANUAL-DESARROLLO-TUX-FRAMEWORK.md`, `docs/ESPECIFICACION-FRAMEWORK-TUX-HETEROGENEO.md`, `docs/guides/*`, `skills/*`, `README.md` |
| Legal | Conservar `LICENSE`/`NOTICE` de threads/DBBridge; créditos de terceros |

### Apéndice D — Glosario

| Término | Definición |
|---|---|
| **DBAL** | Capa de abstracción de base de datos; aquí `dbbridge` sobre SQLite/PostgreSQL/MariaDB |
| **Blob opaco** | Bloque de 64 B que contiene un objeto pthread cuyo layout no se modela en Mojo |
| **Cabecera (*header*)** | Bloque de celdas `Int64` compartido por `parallel_for` o pools (contador, parada, contexto) |
| **Celda (*cell*)** | Unidad de 64 bits alineada sobre la que operan los atómicos de `threads` |
| **Contrato de envío** | Reglas de funciones que cruzan `pthread_create`: `thin`, no lanzadoras, estado por `OpaquePtr`, contexto vivo hasta join |
| **Origen (*origin*)** | Metadato de Mojo que liga un puntero/referencia a la vida de un valor; usado por `TypedPool[T, origin]` |
| **`parallel_for`** | Primitiva que reparte un rango de índices entre hilos con contador atómico compartido |
| **Parada cooperativa** | Parada solicitada mediante bandera atómica que cada worker debe consultar; no interrumpe syscalls |
| **Seam de compatibilidad** | Directorio `compat/` de `threads` que aporta la declaración divergente de `std.atomic`; eliminable con Mojo 1.3 fijo |
| **`Lease` / `PoolRef`** | Handle RAII y referencia compartida del pool PostgreSQL |
| **TSC** | Time Stamp Counter; reloj de ciclos usado por `TscClock`/`LatencyHistogram` |
| **HAL** | Capa de abstracción de hardware de tux-framework (`tux_framework`) |
| **`HalError`** | Error tipado de frontera del framework (`HalErrorKind`) |
| **`Buffer` / `ArenaAllocator` / `BufferPool`** | Vista tipada SIMD, asignador bump alineado y pool de slots fijos del framework |

---

*Fin del informe. Cualquier cambio posterior en `dbbridge`, `threads` o las
capacidades de tux-framework utilizadas en este documento debe reflejarse en
este informe y en el mapa de arquitectura del proyecto en el mismo cambio.*
