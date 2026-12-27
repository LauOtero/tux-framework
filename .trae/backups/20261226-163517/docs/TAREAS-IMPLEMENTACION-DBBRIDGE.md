# Tareas de implementación: integración de `dbbridge` y `threads` en tux-framework

**Documento base:** [`INFORME-TECNICO-IMPLEMENTACION-DBBRIDGE.md`](INFORME-TECNICO-IMPLEMENTACION-DBBRIDGE.md)
**Versión:** 1.0 · **Fecha:** 2026-12-26
**Proyecto:** tux-framework `0.1.0` · Mojo 1.3.0 · MAX 26.8.0 · Pixi
**Alcance:** Integración del módulo `dbbridge` (SQLite/PostgreSQL/MariaDB) y de la
librería `threads` en la arquitectura de componentes de tux-framework, con
requisitos obligatorios de tiempo real determinista, rendimiento al límite
hardware, resiliencia absoluta, SIMD multiarquitectura y portabilidad
Linux/macOS × x86_64/ARM64/RISC-V (con fallback LoongArch64).

---

## Índice

1. [Cómo usar este documento](#1-cómo-usar-este-documento)
2. [Arquitectura de integración y decisiones de diseño](#2-arquitectura-de-integración-y-decisiones-de-diseño)
3. [Catálogo de métricas y umbrales objetivo](#3-catálogo-de-métricas-y-umbrales-objetivo)
4. [Definición global de «terminado» (DoD)](#4-definición-global-de-terminado-dod)
5. [WBS y matriz rápida de tareas](#5-wbs-y-matriz-rápida-de-tareas)
6. [Fase 0 — Análisis de requisitos y línea base](#6-fase-0--análisis-de-requisitos-y-línea-base)
7. [Fase 1 — Diseño de arquitectura modular](#7-fase-1--diseño-de-arquitectura-modular)
8. [Fase 2 — Integración base y herramienta de build](#8-fase-2--integración-base-y-herramienta-de-build)
9. [Fase 3 — Implementación por componentes y optimizaciones](#9-fase-3--implementación-por-componentes-y-optimizaciones)
10. [Fase 4 — Pruebas unitarias, integración, rendimiento y RT](#10-fase-4--pruebas-unitarias-integración-rendimiento-y-rt)
11. [Fase 5 — Validación multiplataforma y multiarquitectura](#11-fase-5--validación-multiplataforma-y-multiarquitectura)
12. [Fase 6 — Documentación técnica, trazabilidad y cierre](#12-fase-6--documentación-técnica-trazabilidad-y-cierre)
13. [Apéndice A — Trazabilidad requisito → tarea](#13-apéndice-a--trazabilidad-requisito--tarea)
14. [Apéndice B — Comandos de verificación consolidados](#14-apéndice-b--comandos-de-verificación-consolidados)

---

## 1. Cómo usar este documento

Este documento convierte el informe técnico en un **backlog ejecutable** con
fases ordenadas, dependencias explícitas y criterios verificables. Cada tarea
`T-xxx` incluye:

- objetivo, alcance (archivos/módulos) y dependencias;
- cualidades obligatorias cubiertas: **RT** (tiempo real determinista),
  **PERF** (rendimiento ultra alto), **RES** (resiliencia absoluta),
  **SIMD** (optimización por arquitectura) y **MULTI** (Linux/macOS ×
  x86_64/ARM64/RISC-V);
- pasos de implementación;
- **criterios de aceptación medibles**;
- **métricas de rendimiento objetivo** (referenciando los identificadores
  `M-*` de la [§3](#3-catálogo-de-métricas-y-umbrales-objetivo));
- **pasos de verificación** ejecutables.

### 1.1 Convenciones de esfuerzo

Siguiendo el estándar de `DBBridge.mojo/docs/INFORME_MEJORAS.md` no se fijan
plazos temporales. El esfuerzo se clasifica en **S** (cambio acotado, 1–2
módulos), **M** (varios módulos o contrato nuevo) y **L** (cambio
arquitectónico/API).

### 1.2 Convenciones de verificación y entorno

- Todos los comandos de build/ejecución usan **`-O3` explícito** y los include
  paths del componente correspondiente.
- En este workspace el entorno Pixi puede ser compartido mediante symlink
  `.pixi`; si `pixi run` rechaza el prefijo (“environment directory has
  moved”), ejecutar con `PATH=.pixi/envs/default/bin:$PATH` y
  `MODULAR_HOME=.pixi/envs/default/share/max`. El plan debe mantener ambos
  caminos documentados.
- Las puertas de calidad raíz son: `pixi run check`, `pixi run test`,
  `pixi run test-modes`, `pixi run build`, `pixi run sdk`, `pixi run bench`,
  `pixi run format`, `doc-gate` (nueva tarea) y `check_*` de `tools/ci/`.
- Regla 0 del proyecto: **medir antes de optimizar**; prohibida una
  microoptimización sin evidencia cuantitativa (ciclos, instrucciones, p50/p99,
  bytes/ciclo, RSS).

### 1.3 Estado de las tareas

Marcar cada criterio como `- [ ]` al abrir la tarea y `- [x]` solo con
evidencia adjunta (salida de comando, informe de benchmark o enlace a test en
verde). Una tarea no puede cerrarse si uno de sus criterios no está verificado
en las plataformas de su matriz.

---

## 2. Arquitectura de integración y decisiones de diseño

### 2.1 Componentes actuales y componentes objetivo

La arquitectura actual tiene tres componentes con grafo acíclico:

```text
src/tux_framework_common/   (-I src/tux_framework_common)  contracts · memory · integrity
src/tux_framework/          (-I src)                       HAL Mojo nativo (sin max.*)
src/tux_framework_gpu/      (-I src/tux_framework_gpu)     MAX/GPU/inferencia
```

La integración añade, según la recomendación del informe (Opción A):

```mermaid
flowchart TB
    subgraph COMMON["tux_framework_common (sin runtime)"]
        C1["contracts\nHalError/Config/LogLevel"]
        C2["memory\nBuffer/ArenaAllocator"]
        C3["integrity\nGF(2⁸)/Reed-Solomon"]
    end
    subgraph NATIVE["tux_framework (HAL nativo, sin max.*)"]
        N1["exec\nReactor · HalExecutor\nEvent · MpmcQueue/SeqLock/SnapshotAB"]
        N2["rt\nfastclock · sched · policy · tdma · corert"]
        N3["sys\nlog · signals · fs · power · tuning"]
        N4["threads (promovido)\nThreadHandle · AtomicCounter/Flag\nMutex/CondVar · parallel_for · Pool"]
        N5["memory/pool\nBufferPool · zerocopy"]
        N6["plugin/backend\nOwnedDLHandle · loader · bridge"]
    end
    subgraph GPU["tux_framework_gpu (MAX)"]
        G1["runtime · kernels · operators\ninference · facade"]
    end
    subgraph DB["tux_framework_db (nuevo, opcional, sin max.*)"]
        D1["dbbridge\nConnection · Transaction · Core\nPool · Dialect · DbError"]
        D2["sqlite\ndriver + FFI dlopen"]
        D3["postgres\ndriver + COPY + pool"]
        D4["mariadb\ndriver + FFI dlopen"]
    end
    COMMON --> NATIVE
    COMMON --> GPU
    NATIVE --> DB
    N1 --> D1
    N1 --> D3
    N2 --> D1
    N2 --> D3
    N3 --> D1
    N4 --> D1
    N4 --> D3
    N5 --> D1
    N6 --> D2
    N6 --> D3
    N6 --> D4
    D1 --> D2
    D1 --> D3
    D1 --> D4
    D2 --> LIBSQL["libsqlite3"]
    D3 --> LIBPQ["libpq"]
    D4 --> LIBM["libmariadb"]
    D1 --> TH["threads (vía tux_framework.threads)"]
```

### 2.2 Reglas de integración

| Regla | Decisión | Motivo |
|---|---|---|
| Ubicación de `threads` | `src/tux_framework/threads/` (paquete `tux_framework.threads`) | Concurrencia OS reutilizable; dependiente directo de `rt/sched` y `rt/fastclock` |
| Ubicación de `dbbridge` | Nuevo componente opcional `src/tux_framework_db/` con paquetes `dbbridge`, `sqlite`, `postgres`, `mariadb` y `BUILD.toml` propio | Aísla dependencias C y FFI; no contamina builds Mojo-only; conserva `import dbbridge` |
| Grafo de dependencias | `common ← tux_framework ← tux_framework_db`; `common ← gpu`; `gpu` no importa `native` ni `db`; `native`/`common`/`db` no importan `max.*` | Grafo acíclico y modos de uso preservados |
| Modos de uso | Se mantienen los 3 modos actuales (Mojo-only, MAX-only, combinado) y se añade modo/verificación `db` (o `combined+db`) | Los consumidores sin BD no pagan dependencias ni compilación |
| Include paths | `-I src/tux_framework_common -I src -I src/tux_framework_db -I .` para DB; los modos existentes no incluyen `src/tux_framework_db` | Aislamiento y compilación selectiva |
| Paquetes de motor | `sqlite`, `postgres`, `mariadb` permanecen bajo la raíz `tux_framework_db`; no se mueven a la raíz `src` | Evita colisiones de nombres y refactor masivo |
| SQLite FFI | Migrar de `external_call` + interceptor `tools/mojo_link/mojo` a `dlopen`/`OwnedDLHandle` (como `libpq`/`libmariadb`) | Uniformidad, `mojo run` sin flags especiales, eliminación de interceptor Python |
| Errores | `DbError`/`DbErrorKind` permanecen como error de dominio; `threads` pasa a errores tipados `HalError`; conversión explícita en frontera HAL | No perder SQLSTATE/retryable/sql/native_code; cumplir regla de errores tipados |
| Detección de motores | Cacheada por proceso con `_Global`/utilidad de carga perezosa; **no** dentro de `Runtime.discover()` | `Runtime.discover()` congela hardware/dispatch; no cargar libpq/mariadb si no se usa BD |
| Memoria caliente | `ArenaAllocator` por operación, `Buffer`/`BufferPool` para datos temporales, `Array` fijos; eliminar `List[Int64]` de timeout y `unsafe_alloc` de espera | Política de cero asignación en caliente y determinismo |
| Tiempo real | `rt/policy` + `rt/sched` + `rt/fastclock` + `sys/tuning`; `Reactor.wait_flag`/`Watchdog`/`TscClock`; `HalExecutor` para control determinista; `threads` para workers | Evitar `usleep`, bloqueos no acotados y jitter |
| Observabilidad | `Logger` (`would_emit`), `LatencyHistogram`, `begin_cycles`/`elapsed_cycles`; sin logging/SQL en rutas calientes | Coste cero sin flag de telemetría |
| Documentación/trazabilidad | Actualizar `BUILD.toml`, `__init__.mojo`, `arquitectura-tuxhal.md`, `rules/arquitectura-tux-framework.md`, `project.md`, manuales, especificación, `MODULARIZACION`, guías, skills, `REQUIRED_PATHS`, `run-modes.sh`, MCP | Regla obligatoria del proyecto |

### 2.3 Mapa de reutilización por componente

| Componente nuevo/adaptado | Reutiliza de tux-framework | Qué conserva propio |
|---|---|---|
| `tux_framework.threads` | `rt.sched.online_cpus`, `rt.fastclock.pin_to_cpu(s)`, `exec.event.Event` (banderas 0/1), `exec.reactor.cpu_relax` (sólo hint) | `ThreadHandle`, `AtomicCounter`, `AtomicFlag` 64-bit, `Mutex`/`CondVar`, `parallel_for`, `WorkerPool`, `TypedPool`, contrato `thin` |
| `dbbridge` core | `memory.buffer.Buffer`, `memory.arena.ArenaAllocator`, `memory.pool.BufferPool`, `rt.fastclock.LatencyHistogram`, `sys.log.Logger`, `contracts.errors.HalError` (frontera), `sys.datapath.simd_hash` | API pública, `DbError`, dialecto SQL, `Params/Result/Row/Value`, `EngineConfig`, `QueryOptions` |
| Timeout/cancelación | `exec.event.Event`, `exec.reactor.Reactor`, `rt.fastclock.TscClock`/`Watchdog`, `exec.reactor.read_hw_cycles`/`cpu_relax` | Hilo temporizador/temporizador compartido, `sqlite3_interrupt` / `PQcancel` |
| Pool | `threads.Mutex`/`CondVar`, `exec.queue.SeqLock`/`SnapshotAB`/`MpmcQueue` (opcional), `memory.pool.BufferPool` (modelo de slots), `memory.arena.ArenaAllocator`, `rt.fastclock`, `sys.log.Logger`, `contracts.config.Config` | `Pool`, `PoolConfig`, `PoolStats`, `Lease`, health checks, política de reconexión/failover |
| FFI/carga | `OwnedDLHandle`, patrón `_Global` de `plugin_bridge`/`_ffi`, `plugin.loader.resolve_library_path` (patrón), `sys.fs.path_exists` | `MariadbFFI`, `LibpqFFI`, `SqliteFFI` (nuevo dlopen), ABI `MYSQL_BIND`/`MYSQL_FIELD`, OIDs |
| RT/worker | `rt.policy` (`detect_kernel_rt`, `plan_cores`, `RtClass`, `bind_rt`, `RtBinding`), `rt.sched` (`set_fifo_current`, `CpuList`), `rt.fastclock` (`mlock_all`, `pin_to_cpu(s)`), `sys.tuning` (`TuningState`), `rt.corert.CorertSession` (opcional) | Configuración de perfil RT de pool/temporizador; degradación segura |
| Drivers | `Buffer`/`Arena`, `Logger`, `HalError` (frontera), `wire.pdu_codec` (si se serializa), `storage.resilience`/`crc` (si se añade cache/WAL) | FFI propio de cada motor, protocolo, tipos, errores nativos, transacciones, COPY |

### 2.4 Matriz de requisitos obligatorios → diseño

| Requisito del usuario | Cómo se materializa en la arquitectura | Tareas clave |
|---|---|---|
| **RT determinista** (minimizar variabilidad, planificación, aislamiento de CPU, eliminar bloqueos no deterministas) | `rt/policy` (`plan_cores`, `bind_rt`, `RtMode.hard/soft`, `degraded`), `sys/tuning.TuningState` (cpuset, IRQ affinity, governor, C-states, THP, RT throttling), `rt.fastclock` (`TscClock`, `Watchdog`, `LatencyHistogram`, `mlock_all`, `pin_to_cpu(s)`), `exec/reactor` 3 etapas, `HalExecutor` watchdog WCET + `constant_time`, temporizador con `Event`+`Reactor`+`Watchdog` sin `usleep`, pools con presupuesto y cola acotada, `threads` workers pinneados y FIFO cuando aplica | T-011, T-204, T-205, T-212, T-306, T-401 |
| **Rendimiento ultra alto** (límite máximo teórico, nivel de instrucción) | Medición roofline con `perf stat`/`callgrind`; eliminación de copias/asignaciones en caliente; `Arena`/`Buffer`/`BufferPool`; SIMD KSC; cache de sentencias; vistas perezosas de `Row`/`Result`; protocolo binario PostgreSQL; COPY/batch unificado; lock-free en pool/estadísticas; `-O3`; alineación 64/128 B; unrolling/branchless/prefetch según medición | T-002, T-202, T-203, T-208, T-209, T-210, T-306 |
| **Resiliencia absoluta** (errores exhaustivos, recuperación automática, failover, validación continua) | `DbError`→`HalError` en frontera; `threads` con `HalError`; `Watchdog`/timeouts; health checks (`ping`/`is_alive`/`PQreset`/`DISCARD ALL`); `Lease`/`PoolRef`; cuarentena de conexiones/backends; reconexión con backoff acotado; failover configurable de backend; `StopWatcher`/señales; secreto redactado/zeroize; inyección de fallos y soak; sanitizers | T-011, T-013, T-205, T-207, T-303, T-305 |
| **SIMD por arquitectura y otras optimizaciones** | `comptime if CompilationTarget.is_x86()/is_arm()/is_riscv()`, `vectorize`, `std.sys.info.simd_width_of`, intrínsecos LLVM cuando estén justificados; KSC/tablas por ancho; partición de bucles/tail con `evl` o bloque escalar; alineación 64/128 B; paridad bit a bit con oráculo escalar; benchmarks por arquitectura | T-012, T-202, T-203, T-303, T-304, T-306, T-401, T-402 |
| **Multiplataforma completa Linux/macOS × x86_64/ARM64/RISC-V** | `comptime if CompilationTarget.is_linux()/is_macos()/is_x86()/is_arm()/is_riscv()`, `dlopen` `.so`/`.dylib`, pthread blobs, `sched_setaffinity`/macOS QoS, fallback `readcyclecounter`, ABI LP64 asserts, compilación cruzada de IR y matriz CI; LoongArch vía fallback portable documentado | T-014, T-105, T-304, T-401, T-402, T-403 |

---

## 3. Catálogo de métricas y umbrales objetivo

Las métricas siguientes son **vinculantes** para cada tarea que las referencie.
Salvo indicación, se miden en el mismo host/ambiente para comparar antes/después
(≥30 repeticiones, mediana/p95/p99, CV; `taskset -c 0` y governor fijo para
pruebas de jitter aisladas).

| ID | Requisito | Umbral objetivo | Método de medida |
|---|---|---|---|
| **M-BUILD-01** | Compilación limpia y `-O3` | 0 errores, 0 warnings; `-O3` presente en scripts/tareas/MCP/bench; `build`/`sdk` en verde | `pixi run check`, `pixi run test`, `pixi run build`, `pixi run sdk`, `grep -R -- '-O3' scripts tools pixi.toml` |
| **M-PERF-DB-01** | No regresión DB | Mediana ≤ +5 % y p99 ≤ +10 % vs línea base por motor/operación en el mismo host | `bench_db` con `DBBRIDGE_BENCH_N=100/1000`, ≥30 muestras; `perf stat`/`callgrind` opcional |
| **M-PERF-DB-02** | Mejora ruta caliente | Objetivos indicativos sobre baseline publicado (SQLite: select ≤ 2,0 µs/op vs 2,54; insert ≤ 5,0 vs 5,74; update ≤ 2,2 vs 2,50; delete ≤ 2,4 vs 2,73; MySQL select CPU cliente −15 %; PostgreSQL comparado con DSN) | Mismo bench; recalibrar baseline en T-002 |
| **M-PERF-SIMD-01** | Copias SIMD | ≥ 1,5× throughput escalar para ≥ 4 KiB y ≥ 90 % del rendimiento de `Buffer.copy_from` de referencia; paridad bit a bit; 64 B (128 B Apple) de alineación | `bench_db` + microbench de copia; `callgrind`/`perf stat`; tests de longitudes 0..4 KiB |
| **M-PERF-SIMD-02** | Escáneres/códec SIMD | SQL scanner/bytea/CSV/COPY ≥ 2× escalar en entradas ≥ 4 KiB; parser int/float ≥ 1,5× en 1M celdas; 0 discrepancias vs oráculo escalar | Bench dedicado + fuzz 50 000 casos |
| **M-PERF-ALLOC-01** | Memoria caliente | 0 `unsafe_alloc`/`unsafe_free`/`malloc`/`free` en módulos calientes marcados; 0 crecimiento dinámico (`List`/`String`) dentro de bucles calientes verificados por instrumentación o gate estático | `check_no_malloc`, gate estático de allocs en `tools/ci/`, benchmark de asignaciones |
| **M-PERF-QUERY-01** | Cache/vistas/binario/COPY | Cache de sentencias: hit-rate ≥ 95 % en carga repetitiva; overhead CPU/consulta ≤ −20 %; protocolo binario PostgreSQL: materialización ≥ −30 % CPU / ≥ 1,5× throughput en resultados grandes; COPY ≥ 1,5× baseline | Bench dedicado con SQLite/MariaDB/PostgreSQL reales; `perf stat` |
| **M-RT-JITTER-01** | Jitter determinista | En entorno aislado (`taskset -c 0`, RT): p99−p50 < 1 % en `test_executor_jitter` y jitter de plano de control DB (timeout/pool); `HalExecutor` submit ≤ 15 ns/op (actual ~13), `first_set_bit` ≤ 2 ns/op; en host compartido se documenta el jitter sin relajar el criterio aislado | `tests/constant_time/test_executor_jitter.mojo`, `test_db_jitter.mojo`, `bench_async` |
| **M-RT-DEADLINE-01** | Plazo de timeout/cancelación | Sobrecoste p99 ≤ 2 ms en Linux y ≤ 1 ms en macOS respecto al `timeout_ms` solicitado; `Watchdog` expira en ≤ 1 tick de presupuesto; 0 hilos/fds huérfanos tras 10 000 ciclos | Test de timeout SQLite/PostgreSQL, `TscClock`/`LatencyHistogram` |
| **M-RT-BIND-01** | Plan RT y afinidad | `bind_rt` sólo declara `hard` con `PREEMPT_RT` + plan RT + `SCHED_FIFO` + afinidad + `mlockall`; en otro caso `degraded=True`; workers pinneados en Linux; macOS `RtMode.soft`/QoS; mejora de jitter ≥ 20 % vs sin pin en entorno aislado si el hardware lo permite | Tests `rt_policy`, `test_db_rt.mojo`; `mlock_all`, `pin_to_cpu(s)`, `TuningState` |
| **M-THR-BASE-01** | `threads` base | 44/44 tests verdes; spawn+join ≤ 16 µs (README ~14 µs); `fetch_add` ≤ 3 ns sin contención y ≤ 25 ns a 8 vías; `parallel_for` escalado ≥ baseline publicado en el mismo hardware (M4: 2,37× @4, 3,63× @8); sin regresión > 5 % | Suite `threads` migrada + bench; `taskset` |
| **M-RES-FAULT-01** | Fallos y recuperación | 100 % de casos inyectados devuelven `DbError`/`HalError` tipado (0 `abort`, 0 pánico); recuperación en ≤ 2 reintentos o política configurada; 10^6 operaciones concurrentes con 0 actualizaciones perdidas/corruptas | Matriz de inyección T-305; tests diferenciales/soak |
| **M-RES-LEAK-01** | Sin fugas | Tras 10 000 ciclos `acquire/release` y 10 000 timeouts: 0 fds/hilos huérfanos; RSS estable (delta ≤ 1 % tras warmup o meseta medible) | `/proc/self/fd`, `ps`/RSS, `LeakSanitizer` (Linux), contadores de pool |
| **M-RES-CONC-01** | Concurrencia segura | 0 warnings de TSan/ASan/LSan en matriz soportada; estrés 1/2/4/10/64 workers con aritmética correcta; `Lease` exactamente una vez | `tests/unit/test_threads*`, `stress_threads`, `test_db_pool` con sanitizers |
| **M-RES-SEC-01** | Seguridad/secretos | 0 contraseñas/DSN sin redactar en logs/errores; `secure_zero` en buffers de credenciales temporales; fuzz 50 000 casos en dialecto/parsers/códec sin crash ni mismatch | Revisión + tests de redacción/secretos + fuzz masivo |
| **M-ARCH-ABI-01** | ABI y layout | `size_of[MysqlBind]()==112`, `size_of[_MysqlFieldPrefix]()==120`; asserts de `size_of`/`align_of` de `Atomic`, `TaskSlot`, `BufferPool`, `Event` por plataforma; sin accesos fuera de rango en FFI | `tests/arch/test_db_abi_layouts.mojo`; compilación en LP64 |
| **M-ARCH-CROSS-01** | Compilación cruzada/portabilidad | IR LLVM emitido para `aarch64-unknown-linux-gnu`, `arm64-apple-macos14`, `riscv64-unknown-linux-gnu` (y fallback LoongArch documentado); 0 ramas de ISA en caliente; `CompilationTarget` guards | `mojo build --emit llvm --target-triple …`; grep de ramas ISA; CI |
| **M-DOC-TRACE-01** | Documentación y trazabilidad | `doc-gate` 0 warnings; 100 % de requisitos → tareas → tests trazados; `REQUIRED_PATHS` actualizado; `check_traceability` y `check_selective_compile` en verde | Matrices §13 y comandos §14 |
| **M-CI-GATES-01** | Compuertas integradas | `pixi run check`, `pixi run test`, `pixi run test-modes` (+ modo DB), `pixi run build`, `pixi run sdk` en verde; `map_cpu` sin símbolos DB en IR | Scripts CI + `check_selective_compile` |

---

## 4. Definición global de «terminado» (DoD)

Una tarea solo se marca completada si:

1. **Código documentado** en español (reglas del proyecto) y con docstrings en
   API pública; sin sintaxis obsoleta Mojo (`@always_inline`, `fn`, `alias`,
   `let`, `@parameter`, `__del__`, `InlineArray`, etc.).
2. **Sin regresión funcional** en los tests diferenciales existentes y nuevos;
   sin tests debilitados/omitidos para hacer pasar la tarea.
3. **Criterios de aceptación y métricas objetivo** de la tarea medidos y
   adjuntos (comando + salida o informe).
4. **Compuertas afectadas** ejecutadas y en verde (`check`, `test`,
   `test-modes`, `build`, `sdk`, `doc-gate`, cross-compile IR según aplique).
5. **Documentación/trazabilidad** de la tarea actualizada: mapa de
   arquitectura, `project.md`, `BUILD.toml`, `__init__.mojo`, manuales,
   especificación, `MODULARIZACION`, guías, skills y `REQUIRED_PATHS` si
   cambian rutas/símbolos/suites/comandos.
6. **Riesgos residuales** registrados en el informe/backlog; nada oculto.
7. **Licencias/atribución** preservadas si se incorporan fuentes de terceros.

---

## 5. WBS y matriz rápida de tareas

| ID | Fase | Tarea | Depends on | Esfuerzo | Cualidades |
|---|---|---|---|---:|---|
| T-001 | 0 | Matriz de requisitos y trazabilidad | — | S | RT·PERF·RES·SIMD·MULTI |
| T-002 | 0 | Línea base reproducible, goldens y banco de medición | T-001 | S–M | RT·PERF·RES |
| T-003 | 0 | Congelación de API pública y contrato de compatibilidad | T-001 | S | RES·MULTI |
| T-004 | 0 | Registro de riesgos, decisiones abiertas y criterios de parada | T-001 | S | — |
| T-010 | 1 | Diseño del componente `tux_framework_db` y promoción de `threads` | T-002..T-004 | M | MULTI |
| T-011 | 1 | Diseño del modelo de concurrencia, RT determinista y failover | T-010 | M | RT·RES |
| T-012 | 1 | Diseño de memoria, buffers, asignación cero y SIMD multiarquitectura | T-010 | M | PERF·SIMD·MULTI |
| T-013 | 1 | Diseño de errores, resiliencia, salud y secretos | T-010 | S–M | RES |
| T-014 | 1 | Diseño de build, FFI/dlopen, ABI y matriz de portabilidad | T-010 | M | MULTI·RES |
| T-101 | 2 | Promoción de `threads` a `tux_framework.threads` (Mojo 1.3 + `HalError`) | T-010, T-014 | M | RT·RES·MULTI |
| T-102 | 2 | Sustituir piezas de `threads` por nativas (CPUs, afinidad, Event, headers) | T-101 | S–M | RT·MULTI |
| T-103 | 2 | Alta de `tux_framework_db`, Pixi, scripts, CI/MCP y trazabilidad | T-010, T-014, T-101 | M–L | MULTI·RES |
| T-104 | 2 | SQLite a `dlopen`/`OwnedDLHandle` y retirada de `tools/mojo_link` | T-103 | M | MULTI·RES |
| T-105 | 2 | Migración de suites DBBridge a `TestSuite`/categorías tux | T-103, T-104 | M | RES·MULTI |
| T-201 | 3 | Utilidad común de carga dinámica y detección FFI unificada | T-103, T-104 | M | PERF·RES·MULTI |
| T-202 | 3 | Copias/buffers con `Buffer`, `ArenaAllocator`, `BufferPool` y alineación | T-103 | M | PERF·SIMD |
| T-203 | 3 | Kernels SIMD por arquitectura (copias, escaneo SQL, bytea, CSV, parseo) | T-202 | M–L | PERF·SIMD·MULTI |
| T-204 | 3 | Timeout/cancelación determinista con `Event`+`Reactor`+`TscClock`/`Watchdog` | T-101, T-103 | M–L | RT·PERF·RES |
| T-205 | 3 | Pool unificado thread-safe: Lease, salud, failover, watchdog, stats | T-101, T-204, T-202 | L | RT·PERF·RES |
| T-206 | 3 | Logging estructurado, métricas de latencia y telemetría opcional | T-103, T-202 | S–M | PERF·RES |
| T-207 | 3 | Errores tipados, resiliencia de datos, failover y manejo de secretos | T-103, T-101 | M | RES·MULTI |
| T-208 | 3 | Caché de sentencias con `simd_hash`, dialecto rápido y preparado portable | T-202, T-204 | M | PERF·RES |
| T-209 | 3 | `Row`/`Result` perezosos/zero-copy en arena y SoA (fase estructural) | T-202, T-208 | L | PERF·SIMD |
| T-210 | 3 | PostgreSQL binario opcional + COPY/batch unificado y streaming | T-203, T-208, T-209 | L | PERF·RES |
| T-211 | 3 | Deduplicación de drivers: errores, transacciones, identificadores, params | T-103, T-207 | M | PERF·RES·MULTI |
| T-212 | 3 | Perfil RT: aislamiento de CPU, `TuningState`, workers RT y plan de núcleos | T-101, T-102, T-204, T-205 | M | RT·MULTI |
| T-301 | 4 | Suite unitaria/contractual completa y fuzz masivo (50 000 casos) | T-101..T-212 | M | RES·SIMD·MULTI |
| T-302 | 4 | Pruebas diferenciales SQLite/MariaDB/PostgreSQL y goldens | T-103, T-211 | M | RES·MULTI |
| T-303 | 4 | Estrés, carreras y sanitizers (TSan/ASan/LSan) | T-101, T-205, T-301 | M | RT·RES |
| T-304 | 4 | Pruebas de ABI/layout y compilación cruzada de IR | T-101, T-103, T-203 | S–M | MULTI·SIMD |
| T-305 | 4 | Resiliencia bajo carga extrema: inyección de fallos, soak y failover | T-205, T-207, T-302 | M–L | RES·RT |
| T-306 | 4 | Benchmark de rendimiento, RT/jitter y roofline (antes/después) | T-202..T-212 | M | PERF·RT·SIMD |
| T-401 | 5 | Matriz ejecutada Linux x86_64/ARM64, macOS arm64, RISC-V y LoongArch | T-303..T-306 | M | MULTI·RES |
| T-402 | 5 | Auditoría de selección de ISA/fallback y emisión LLVM por arquitectura | T-203, T-304 | S–M | SIMD·MULTI |
| T-403 | 5 | Degradación sin librerías/plataformas y modos sin BD | T-103, T-401 | S | RES·MULTI |
| T-501 | 6 | Documentación técnica de arquitectura/API/manuales y ADRs | T-010..T-403 | M | MULTI |
| T-502 | 6 | Trazabilidad final, matrices de prueba/benchmark y evidencia | T-301..T-403 | S–M | — |
| T-503 | 6 | Cutover, limpieza de symlinks/interceptor, licencias y release | T-401..T-502 | S | MULTI·RES |

> La utilidad común de T-201 se crea tras T-103/T-104 y antes de refactorizar
> los tres drivers; el detalle y los archivos concretos están en su tarjeta.

---

## 6. Fase 0 — Análisis de requisitos y línea base

### T-001 · Matriz de requisitos, trazabilidad y umbrales

- **Fase / dependencias:** 0 / ninguna.
- **Objetivo:** convertir los requisitos del informe y del usuario en una
  matriz verificable requisito → tarea → prueba → métrica.
- **Alcance:** `docs/` (anexo de trazabilidad), `docs/TAREAS-IMPLEMENTACION-DBBRIDGE.md`,
  `docs/INFORME-TECNICO-IMPLEMENTACION-DBBRIDGE.md`.
- **Pasos de implementación:**
  1. Enumerar todos los requisitos funcionales (threads, DB core, drivers,
     pool, timeout, errores, logging) y no funcionales (RT, PERF, RES, SIMD,
     MULTI, seguridad, documentación).
  2. Asignar cada requisito a tareas `T-xxx`, tests y métricas `M-*` de la §3.
  3. Revisar que no quede ningún requisito sin verificación medible ni ninguna
     tarea sin requisito.
- **Criterios de aceptación medibles:**
  - [ ] 100 % de requisitos del informe y del prompt tienen al menos una tarea,
    una prueba y una métrica o criterio objetivo asociado.
  - [ ] 0 requisitos huérfanos; 0 tareas sin objetivo/criterio/verificación.
  - [ ] Matriz revisada y aprobada (registro de revisión en el documento).
- **Métricas de rendimiento objetivo:** cobertura de trazabilidad 100 %
  (requisitos→tareas→tests→métricas); umbrales de §3 declarados como
  vinculantes.
- **Pasos de verificación:**
  ```bash
  # comprobar que cada T-xxx y M-xxx del plan aparece en la matriz y viceversa
  python3 - <<'PY'
  import re
  t=open('docs/TAREAS-IMPLEMENTACION-DBBRIDGE.md',encoding='utf-8').read()
  ids=set(re.findall(r'\bT-\d{3}\b',t)); ms=set(re.findall(r'\bM-[A-Z0-9-]+\b',t))
  print('tareas:',len(ids),'metricas:',len(ms))
  PY
  ```
- **Esfuerzo / riesgo:** S · bajo.

### T-002 · Línea base reproducible, goldens y banco de medición

- **Fase / dependencias:** 0 / T-001.
- **Objetivo:** congelar el baseline funcional, de rendimiento y RT antes de
  modificar código, con hardware/entorno documentado.
- **Alcance:** entorno Pixi del workspace, `docs/` (evidencia), `build/`
  (artefactos temporales), suites DBBridge/threads/tux.
- **Pasos de implementación:**
  1. Registrar versiones exactas (`mojo`, `max`, `pixi`, `pixi.lock`, libs
     `sqlite`/`libpq`/`libmariadb`), CPU/SoC, governor, governor RT y afinidad.
  2. Ejecutar línea base DBBridge (`test-sqlite`, `test-mysql`,
     `test-postgres` con DSN, `examples`, `doc-gate`, `bench` con
     `DBBRIDGE_BENCH_N=100/1000`), threads (`test`, `stress`, `lint`,
     `format-check`, sanitizer según SO) y tux (`check`, `test`, `test-modes`,
     `build`, `sdk`, cross-compile IR).
  3. Guardar goldens: traducción `?`→`$n` (literales/comentarios/`$tag$`),
     redacción DSN, tabla de errores por motor, salidas CRUD/tx/COPY.
  4. Crear script reproducible de bench con ≥30 repeticiones, mediana/p95/p99,
     CV, `taskset -c 0` para aislado y `perf stat`/`callgrind` opcional.
  5. Fijar baseline de benchmarks publicados (`INFORME_MEJORAS.md` §4.3/7.3)
     y aclarar que el host final es la referencia de aceptación.
- **Criterios de aceptación medibles:**
  - [ ] Baseline almacenado con salida completa y hash de commit/versiones.
  - [ ] ≥30 muestras por métrica de benchmark; mediana/p95/p99/CV reportados.
  - [ ] Todos los goldens en archivos versionados bajo `tests/fixtures/` o
    equivalente; reejecución determinista (misma salida).
  - [ ] Línea base de jitter/RT con `taskset -c 0` y prioridad RT registrada
    (o degradación documentada si el entorno no lo permite).
- **Métricas de rendimiento objetivo:** valores baseline registrados para todas
  las operaciones de §3 (`M-PERF-DB-01..02`, `M-THR-BASE-01`,
  `M-RT-JITTER-01`); CV intra-serie ≤ 10 % en entorno aislado (si el host es
  ruidoso, documentar y usar mediana).
- **Pasos de verificación:**
  ```bash
  # DBBridge (desde su raíz o tareas del proyecto según Fase 2)
  pixi run test-sqlite && pixi run test-mysql && pixi run test-postgres
  pixi run examples && pixi run doc-gate
  DBBRIDGE_BENCH_N=100 pixi run bench

  # threads
  pixi run test && pixi run stress && pixi run lint && pixi run format-check

  # tux-framework
  pixi run check && pixi run test && pixi run test-modes
  pixi run build && pixi run sdk
  ```
- **Esfuerzo / riesgo:** S–M · bajo.

### T-003 · Congelación de API pública y contrato de compatibilidad

- **Fase / dependencias:** 0 / T-001.
- **Objetivo:** evitar rupturas silenciosas de la API de `dbbridge`/`threads`
  durante toda la migración.
- **Alcance:** `dbbridge/__init__.mojo`, todos los `__init__.mojo` de drivers y
  threads; tests de compilación de consumidor; documentación de API.
- **Pasos de implementación:**
  1. Listar la superficie pública exacta de `dbbridge` y `threads` (tipos,
     enums, unions, métodos, constantes, excepciones `raises`).
  2. Clasificar cada símbolo: congelado (sin cambio), adaptado (wrapper
     compatible), deprecado (con shim/plazo).
  3. Crear un test de compilación de consumidor que use sólo API pública
     (`connect`, `execute/query`, `Params`, `Result`, `Row`, `DbError`,
     `Pool`, `parallel_for`, `WorkerPool`, `TypedPool`).
  4. Documentar política de versionado y compatibilidad de errores
     (`DbError`→`HalError` sólo en frontera).
- **Criterios de aceptación medibles:**
  - [ ] Inventario de símbolos públicos 100 % listado y clasificado.
  - [ ] Test de compilación de consumidor pasa antes y después de cada fase
    (o falla sólo con librería/entorno ausente de forma explícita).
  - [ ] Cero eliminaciones/renombrados no documentados.
- **Métricas de rendimiento objetivo:** 0 cambios de firma incompatibles en
  símbolos congelados; compilación de consumidor ≤ 2× tiempo baseline.
- **Pasos de verificación:**
  ```bash
  pixi run mojo build -O3 -I src/tux_framework_common -I src -I src/tux_framework_db -I . \
    tests/integration/test_dbbridge_api_compat.mojo
  ```
- **Esfuerzo / riesgo:** S · bajo.

### T-004 · Registro de riesgos, decisiones abiertas y criterios de parada

- **Fase / dependencias:** 0 / T-001.
- **Objetivo:** fijar explícitamente decisiones y condiciones de abort/revisión
  antes de implementar (Opción A, SQLite `dlopen`, contrato afinidad macOS,
  errores, política de allocs).
- **Alcance:** `docs/` (ADR/riesgos), `docs/MODULARIZACION-TUX-FRAMEWORK.md`.
- **Pasos de implementación:**
  1. Redactar ADRs iniciales: A1 componente `tux_framework_db`, A2 promoción
     `threads`, A3 SQLite `dlopen`, A4 error model, A5 afinidad macOS,
     A6 política de asignación dinámica en módulos DB.
  2. Definir criterios de parada por fase (p. ej. si jitter aislado no cumple
     <1 % tras 2 intentos de ajuste, revisar arquitectura de cola/temporizador
     antes de continuar).
  3. Registrar riesgos de §11 del informe con owner/estado.
- **Criterios de aceptación medibles:**
  - [ ] 6 ADRs redactados y enlazados desde el plan.
  - [ ] Todas las decisiones abiertas tienen opción recomendada y consecuencia
    de rollback.
  - [ ] Cada riesgo de fase tiene mitigación y condición de parada.
- **Métricas de rendimiento objetivo:** 100 % de decisiones que afectan a
  latencia/rendimiento tienen umbral numérico asociado (M-*).
- **Pasos de verificación:**
  ```bash
  grep -n "^### ADR-" docs/TAREAS-IMPLEMENTACION-DBBRIDGE.md docs/MODULARIZACION-TUX-FRAMEWORK.md
  ```
- **Esfuerzo / riesgo:** S · bajo.

---

## 7. Fase 1 — Diseño de arquitectura modular

### T-010 · Diseño del componente `tux_framework_db` y promoción de `threads`

- **Fase / dependencias:** 1 / T-002..T-004.
- **Objetivo:** especificar estructura de carpetas, paquetes, manifiestos,
  include paths, modos de uso y compatibilidad de API antes de mover código.
- **Alcance:** `src/tux_framework_db/` (diseño), `src/tux_framework/threads/`
  (diseño), `BUILD.toml`, `__init__.mojo`, `pixi.toml`, `scripts/run-modes.sh`,
  `tools/ci/check_traceability.py`.
- **Pasos de implementación:**
  1. Definir árbol de `src/tux_framework_db/{dbbridge,sqlite,postgres,mariadb}`
     y `src/tux_framework/threads/*`; mantener nombres de paquetes de DBBridge
     para no romper consumidores.
  2. Diseñar `BUILD.toml` por componente (`packages`, `dependencies`,
     `interfaces.public`, versión/ABI) y actualizar `src/tux_framework/BUILD.toml`
     con la capa `threads`.
  3. Definir modos: Mojo-only, MAX-only, combinado, DB-only (common+native+db)
     y combinado+DB; documentar include paths exactos y reglas de aislamiento.
  4. Diseñar la frontera `DbError`↔`HalError`, la detección perezosa de
     motores y la política de dependencias Pixi.
  5. Actualizar el grafo de arquitectura (`arquitectura-tuxhal.md`,
     `rules/arquitectura-tux-framework.md`, `MODULARIZACION`).
- **Criterios de aceptación medibles:**
  - [ ] Diagramas Mermaid de componentes, dependencias y modos aprobados.
  - [ ] `BUILD.toml` y árbol de carpetas revisados sin ciclos; `check_traceability`
    y `run-modes.sh` actualizados en el diseño.
  - [ ] 0 imports de `max.*` en `tux_framework`/`common`/`db`; 0 imports de
    `tux_framework`/`db` desde `tux_framework_gpu`.
  - [ ] Include paths y comandos de build documentados para los 5 modos.
- **Métricas de rendimiento objetivo:** el diseño fija que los modos sin DB no
  compilan ni enlazan `tux_framework_db` (0 símbolos DB en IR de `map_cpu`,
  `M-CI-GATES-01`); no introduce dependencias por consulta en arranque
  (detección perezosa).
- **Pasos de verificación:**
  ```bash
  # revisión de grafo y modo
  pixi run test-modes
  python3 tools/ci/check_traceability.py
  ```
- **Esfuerzo / riesgo:** M · medio.

### T-011 · Diseño del modelo de concurrencia, RT determinista y failover

- **Fase / dependencias:** 1 / T-010.
- **Objetivo:** diseñar el plano de control determinista (threads, pool,
  timeout, workers, scheduling, cuarentena/failover) y sus invariantes.
- **Alcance:** `tux_framework/threads`, `dbbridge/connection.mojo`,
  `dbbridge/pool/pool.mojo`, `postgres/pool/pool.mojo`, `rt/*`, `exec/*`,
  `sys/tuning.mojo`.
- **Pasos de implementación:**
  1. Modelar estados de conexión, lease, transacción, timeout, cancelación,
     reintento, reconexión y cuarentena; diagramas de secuencia/estado.
  2. Decidir qué usa `Mutex`/`CondVar` (exclusión real), `SeqLock`/`SnapshotAB`
     (snapshots), `MpmcQueue` (índices de trabajo), `Event` (parada/notificación),
     `Reactor` (espera/park), `HalExecutor` (control RT con watchdog) y qué
     queda en `threads` (hilos OS, `parallel_for`, `WorkerPool`).
  3. Diseñar el temporizador determinista: hilo único/servicio con
     `Event` + `Reactor.wait_flag` + `TscClock`/`Watchdog` (o extensión de
     `HalExecutor` si se decide y se valida la frontera de corrutinas); sin
     `usleep` ni sondeo con iteraciones; plazo y cancelación acotados.
  4. Diseñar el perfil RT de workers/pool: `rt.policy.plan_cores`,
     `bind_rt`/`bind_current` (`hard`/`soft`, `degraded`), `rt.sched.set_fifo_current`,
     `rt.fastclock.mlock_all`/`pin_to_cpu(s)`, `sys.tuning.TuningState`
     (cpuset, IRQ, governor, C-states, THP, RT throttling) y `CorertSession`
     opcional; documentar límites de macOS (QoS, sin afinidad/mlock).
  5. Diseñar failover: health checks, reconexión con backoff acotado,
     `PQreset`/`DISCARD ALL`/`ROLLBACK`, cuarentena de conexiones/backends,
     fallback de backend configurable; validación continua con `Watchdog` y
     métricas.
- **Criterios de aceptación medibles:**
  - [ ] Diagramas de estados y secuencia para conexión, pool/lease, timeout,
    cancelación, reconexión y failover.
  - [ ] Invariantes documentados: sin hilos/fds huérfanos, sin doble liberación,
    sin cancelación tras fin, sin allocs en ruta caliente; cada invariante con
    test asignado en §13.
  - [ ] Matriz de mecanismos (Mutex/CondVar/Event/Reactor/HalExecutor/
    SeqLock/SnapshotAB/MpmcQueue) con justificación y riesgos.
  - [ ] Plan RT con umbrales `M-RT-JITTER-01`, `M-RT-DEADLINE-01`,
    `M-RT-BIND-01` y degradación documentada.
- **Métricas de rendimiento objetivo:** umbrales de §3 asignados a cada
  mecanismo; presupuesto de latencia de plano de control documentado
  (adquisición/liberación de pool, cancelación) antes de codificar.
- **Pasos de verificación:**
  ```bash
  grep -n "M-RT-JITTER-01\|M-RT-DEADLINE-01\|M-RT-BIND-01" docs/TAREAS-IMPLEMENTACION-DBBRIDGE.md
  ```
- **Esfuerzo / riesgo:** M · medio.

### T-012 · Diseño de memoria, buffers, asignación cero y SIMD multiarquitectura

- **Fase / dependencias:** 1 / T-010.
- **Objetivo:** diseñar el modelo de memoria por operación y el catálogo de
  kernels SIMD por arquitectura con alineación y fallbacks.
- **Alcance:** `dbbridge/core/{bytes,params,result,dialect}.mojo`,
  `sqlite/postgres/core/bytes.mojo`, `mariadb/query/result.mojo`,
  `tux_framework_common/memory/*`, `tux_framework/memory/pool.mojo`,
  `tux_framework/dispatch/specialization.mojo` (patrón KSC).
- **Pasos de implementación:**
  1. Mapear cada buffer temporal caliente (SQL traducido, parámetros, buffers
     NUL de FFI, celdas de fila, COPY, bytea, CSV) a `ArenaAllocator`,
     `Buffer`, `BufferPool`, `Array[T,N]` o buffer de conexión reutilizable.
  2. Definir presupuesto de asignaciones por consulta (objetivo 0 en rutas
     marcadas) y política para `List`/`String` persistentes (API pública).
  3. Catalogar kernels SIMD: copia de bytes, escaneo SQL (`?`, comillas,
     comentarios, `$tag$`), `quote_identifier`, bytea hex encode/decode,
     CSV/COPY, parser int/float, comparación ASCII; por ancho de vector
     (x86 AVX2/AVX-512/SSE, ARM NEON/SVE si aplica, RISC-V RVV) y fallback
     escalar.
  4. Definir selección en tiempo de compilación (`comptime if CompilationTarget.is_*`,
     `simd_width_of`, `comptime match` + `vectorize`), alineación 64 B/128 B
     Apple, cola/tail segura, oráculo escalar y pruebas de paridad.
  5. Especificar metodología roofline (`perf stat`, `callgrind`, STREAM/memcpy
     de referencia) y objetivos `M-PERF-SIMD-01/02`, `M-PERF-ALLOC-01`.
- **Criterios de aceptación medibles:**
  - [ ] Mapa de memoria completo de rutas calientes con objetivo de 0 allocs
    en caliente y justificación de excepciones de API.
  - [ ] Matriz SIMD por operación × arquitectura × ancho × fallback; todas las
    rutas con oráculo escalar bit a bit.
  - [ ] Diseño de alineación + `size_of`/`align_of` a verificar en compilación.
  - [ ] Metodología de benchmark y umbrales aceptados (`M-PERF-*`).
- **Métricas de rendimiento objetivo:** `M-PERF-SIMD-01` (≥1,5× escalar,
  ≥90 % `Buffer.copy_from`), `M-PERF-SIMD-02` (≥2× escáneres, ≥1,5× parser),
  `M-PERF-ALLOC-01` (0 allocs en rutas marcadas).
- **Pasos de verificación:**
  ```bash
  grep -n "M-PERF-SIMD-01\|M-PERF-SIMD-02\|M-PERF-ALLOC-01" \
    docs/TAREAS-IMPLEMENTACION-DBBRIDGE.md
  ```
- **Esfuerzo / riesgo:** M · medio.

### T-013 · Diseño de errores, resiliencia, salud y secretos

- **Fase / dependencias:** 1 / T-010.
- **Objetivo:** definir taxonomía de errores, recuperación, validación continua
  y protección de credenciales.
- **Alcance:** `contracts/errors.mojo`, `dbbridge/core/types.mojo`, adaptadores
  de drivers, `pool`, `connection`, nuevos tests de fallos.
- **Pasos de implementación:**
  1. Tabla de mapeo `DbErrorKind`/nativos (`SqliteError`, `MysqlError`,
     `PostgresError`/SQLSTATE) ↔ `HalErrorKind` en frontera; conservar
     `is_retryable`, `is_constraint`, `sql`, `native_code`.
  2. Definir política de recuperación: errores transitorios (timeout, deadlock,
     conexión perdida) → reintento/backoff acotado; errores permanentes →
     fallo rápido; cuarentena y failover de conexión/backend; registro en
     `last_error`.
  3. Definir validación continua: health checks (`is_open`, `is_alive`, `ping`,
     `PQreset`, `DISCARD ALL`), reaper de conexiones ociosas, watchdog de
     operaciones, señales `StopWatcher` y apagado ordenado.
  4. Definir manejo de secretos: `redact_dsn` obligatorio en logs/errores;
     `secure_zero` en buffers de credenciales temporales; prohibición de SQL/
     contraseña en `Logger`.
  5. Especificar matriz de inyección de fallos y criterios `M-RES-*`.
- **Criterios de aceptación medibles:**
  - [ ] Tabla completa de errores por motor y su mapeo a `DbErrorKind` y
    `HalErrorKind` de frontera; 100 % de casos cubiertos por test.
  - [ ] Diagrama de estados de reconexión/failover con límites de reintento y
    condiciones de cuarentena.
  - [ ] Lista de eventos de telemetría/log permitidos y prohibidos; secreto
    redactado en 100 % de rutas de error.
  - [ ] Taxonomía de fallos de T-305 con ≥12 escenarios medibles.
- **Métricas de rendimiento objetivo:** `M-RES-FAULT-01` (100 % errores
  tipados, 0 abort, 0 datos perdidos), `M-RES-LEAK-01` (0 fugas), `M-RES-SEC-01`
  (0 secretos, fuzz 50 000 casos).
- **Pasos de verificación:**
  ```bash
  grep -n "DbErrorKind" docs/TAREAS-IMPLEMENTACION-DBBRIDGE.md
  grep -n "redact_dsn\|secure_zero" docs/TAREAS-IMPLEMENTACION-DBBRIDGE.md
  ```
- **Esfuerzo / riesgo:** S–M · bajo–medio.

### T-014 · Diseño de build, FFI/dlopen, ABI y matriz de portabilidad

- **Fase / dependencias:** 1 / T-010.
- **Objetivo:** eliminar diferencias de build/FFI y definir verificación
  multiplataforma antes de integrar.
- **Alcance:** `pixi.toml`, `BUILD.toml`, scripts/tareas, `tools/ci/*`,
  `dbbridge` FFI, `threads` ffi/thread, `tests/arch`.
- **Pasos de implementación:**
  1. Diseñar la migración SQLite `external_call` → `dlopen`/`OwnedDLHandle`
     (sonames `.so`/`.dylib`, candidatos, `$CONDA_PREFIX`, ejecutable) y la
     retirada de `tools/mojo_link/mojo`.
  2. Definir dependencias Pixi (`sqlite`, `libpq`, `mariadb-connector-c`,
     `python`) y plataformas; actualizar `pixi.lock` en la implementación.
  3. Definir matriz de compilación/ejecución:
     - Linux x86_64 (nativo + tests),
     - Linux ARM64 (nativo/qemu si disponible),
     - macOS arm64 (nativo, `dlopen` `.dylib`, afinidad no-op/QoS),
     - RISC-V 64 (IR cruzado y ejecución si hay hardware/qemu),
     - LoongArch64 (fallback portable documentado).
  4. Definir asserts de ABI/layout (`MYSQL_BIND`, `_MysqlFieldPrefix`,
     `mutex/condvar` blobs, `Atomic`, `TaskSlot`, `BufferPool`) y reglas
     `comptime if` de SO/ISA.
  5. Actualizar el diseño de CI: scripts de test, bench, cross-compile y
     modos; `-O3` en todos los caminos.
- **Criterios de aceptación medibles:**
  - [ ] Documento de build/portabilidad con comandos exactos por plataforma y
    artefactos esperados.
  - [ ] 3 tripletas de compilación cruzada obligatorias + LoongArch
    documentadas; `check_selective_compile` sin símbolos DB.
  - [ ] Todos los scripts/tareas/MCP tienen `-O3` y los include paths nuevos.
  - [ ] Matriz de ABI/layout con asserts de compilación por plataforma.
- **Métricas de rendimiento objetivo:** `M-BUILD-01` (0 warnings, `-O3`),
  `M-ARCH-CROSS-01` (IR emitido en todas las tripletas), `M-ARCH-ABI-01`
  (asserts de layout).
- **Pasos de verificación:**
  ```bash
  pixi run mojo build --emit llvm --target-triple aarch64-unknown-linux-gnu \
    -I src/tux_framework_common -I src -I src/tux_framework_db -I . \
    tests/arch/db_probe.mojo
  pixi run mojo build --emit llvm --target-triple arm64-apple-macos14 \
    -I src/tux_framework_common -I src -I src/tux_framework_db -I . \
    tests/arch/db_probe.mojo
  pixi run mojo build --emit llvm --target-triple riscv64-unknown-linux-gnu \
    -I src/tux_framework_common -I src -I src/tux_framework_db -I . \
    tests/arch/db_probe.mojo
  ```
- **Esfuerzo / riesgo:** M · medio.

---

## 8. Fase 2 — Integración base y herramienta de build

### T-101 · Promoción de `threads` a `tux_framework.threads`

- **Fase / dependencias:** 2 / T-010, T-014.
- **Objetivo:** incorporar `threads` como capa canónica de concurrencia OS,
  mojo 1.3 idiomática, errores tipados y pruebas dentro del proyecto.
- **Alcance:** `src/tux_framework/threads/{__init__,ffi,atomic,thread,mutex,parallel,pool}.mojo`,
  `src/tux_framework/BUILD.toml`, `src/tux_framework/__init__.mojo`,
  `dbbridge/connection.mojo`, `postgres/pool/pool.mojo`, `tests/unit/test_threads*.mojo`,
  `tools/ci/check_traceability.py`.
- **Pasos de implementación:**
  1. Copiar los 7 módulos a `src/tux_framework/threads/`; eliminar
     `compat/threads_compat.mojo` usando `std.atomic.Atomic[Int64]` directo.
  2. Sustituir las 60 apariciones de `@always_inline` por `@inline(.always)`;
     normalizar punteros a `MutPointer`/`ImmPointer` o alias documentados;
     mantener `thin`/`non-raising` del contrato de envío.
  3. Mapear errores `Error` POSIX a `HalError` (`invalid_argument` para `n<1`/
     CPU inválida, `out_of_memory` para `EAGAIN`, `device_fault` para el
     resto) o wrappers compatibles; documentar.
  4. Actualizar imports en DBBridge (`tux_framework.threads`), re-exports en
     `__init__.mojo`, `BUILD.toml` y `REQUIRED_PATHS`.
  5. Migrar los 44 tests y `stress_threads`/`run_stress.sh` a la estructura de
     tests/CI del proyecto; conservar su semántica de contrato.
  6. Actualizar docs/mapas/skills obligatorios.
- **Criterios de aceptación medibles:**
  - [ ] 44/44 tests unitarios de `threads` verdes en `tux_framework.threads`.
  - [ ] 0 ocurrencias de `@always_inline`; 0 dependencia de `compat/`; 0
    imports rotos; `check_traceability` en verde.
  - [ ] Tests de estrés y sanitizers (TSan macOS / ASan Linux) 0 warnings.
  - [ ] `parallel_for`, `WorkerPool`, `TypedPool`, `Mutex`/`CondVar`,
    `AtomicCounter`/`AtomicFlag` conservan firma/semántica documentada.
- **Métricas de rendimiento objetivo:** `M-THR-BASE-01` (spawn+join ≤16 µs,
  fetch_add ≤3 ns sin contención/≤25 ns a 8 vías, escalado ≥ baseline,
  sin regresión >5 %); `M-RES-CONC-01` (0 warnings de sanitizer).
- **Pasos de verificación:**
  ```bash
  pixi run test   # incluye tests/unit/test_threads*.mojo
  pixi run mojo run -O3 -I src/tux_framework_common -I src -I . \
    tests/unit/test_threads.mojo
  python3 tools/ci/check_traceability.py
  # estrés/sanitizers según plataforma (equivalente a stress_threads)
  ```
- **Esfuerzo / riesgo:** M · medio.

### T-102 · Sustituir piezas de `threads` por capacidades nativas

- **Fase / dependencias:** 2 / T-101.
- **Objetivo:** eliminar lógica duplicada en `threads` usando `rt`/`exec` sin
  perder contratos ni compatibilidad.
- **Alcance:** `tux_framework/threads/{thread,pool,parallel,atomic}.mojo` y sus
  tests.
- **Pasos de implementación:**
  1. `num_cpus()` → `tux_framework.rt.sched.online_cpus()`.
  2. `pin_current_to_cpu` → `tux_framework.rt.fastclock.pin_to_cpu` con
     decisión documentada de contrato macOS (no-op compatible vs
     `HalError.not_supported`); preservar `ThreadHandle.pin_to_cpu` (afinidad
     de hilo objetivo) y evaluar `pin_thread` en `rt.fastclock` si se necesita.
  3. Evaluar `Event.from_atomic_addr` para banderas de parada 0/1
     (`WorkerPool`/`TypedPool`) manteniendo `AtomicFlag` 64-bit para
     `set_value`/error-code; si se cambia, preservar layout/tests.
  4. Sustituir cabeceras heap de `parallel_for`/pool por `ArenaAllocator`/
     buffers fijos cuando su vida esté acotada; mantener una única liberación
     tras join y el contrato de origen de `TypedPool`.
  5. No sustituir `Mutex`/`CondVar`, `AtomicCounter`, `ThreadHandle`,
     `parallel_for`, `WorkerPool`, `TypedPool`.
- **Criterios de aceptación medibles:**
  - [ ] `num_cpus` y `pin_current_to_cpu` delegados con tests de paridad
    Linux/macOS (macOS con guarda `CompilationTarget`).
  - [ ] `M-THR-BASE-01` y `M-RES-CONC-01` se mantienen sin regresión >5 %.
  - [ ] 0 allocaciones heap evitables en `parallel_for`/pool de vida corta
    (verificado por gate/instrumentación).
- **Métricas de rendimiento objetivo:** `M-THR-BASE-01`; latencia de
  `parallel_for`/spawn+join sin regresión; `M-PERF-ALLOC-01` en cabeceras
  acotadas.
- **Pasos de verificación:**
  ```bash
  pixi run test
  pixi run mojo run -O3 -I src/tux_framework_common -I src -I . \
    tests/unit/test_threads.mojo
  ```
- **Esfuerzo / riesgo:** S–M · bajo–medio.

### T-103 · Alta de `tux_framework_db` en build, Pixi, scripts, CI y MCP

- **Fase / dependencias:** 2 / T-010, T-014, T-101.
- **Objetivo:** materializar `dbbridge/src` dentro del proyecto como componente
  opcional compilable y testeable.
- **Alcance:** `src/tux_framework_db/**`, `BUILD.toml`, `__init__.mojo`,
  `pixi.toml`, `scripts/*`, `tools/bench/run_matrix.py`, `tools/ci/*`,
  `.trae/mcp/mojo_server.py`, `.trae/rules/*`, docs.
- **Pasos de implementación:**
  1. Crear `src/tux_framework_db/` con los paquetes `dbbridge`, `sqlite`,
     `postgres`, `mariadb` (sin symlinks), `BUILD.toml` e `__init__.mojo`.
  2. Declarar en `pixi.toml` dependencias `sqlite`, `libpq`, `mariadb-connector-c`
     y tareas `test-db`, `test-db-mysql`, `test-db-postgres`, `bench-db`,
     `doc-gate`; extender `format` para incluir `src/tux_framework_db` y
     actualizar `pixi.lock` (`bench-db-simd` se añade en T-306).
  3. Añadir include paths de `tux_framework_db` y `tux_framework.threads` en
     scripts, benchmarks, CI y MCP; asegurar `-O3` en todos los caminos.
  4. Actualizar `run-modes.sh` con modo/verificación DB (sin romper los 3
     modos existentes); actualizar `check_traceability` (`REQUIRED_PATHS`) y
     `check_selective_compile`.
  5. Permitir ejecución de suites DB con SQLite/MariaDB/PostgreSQL reales o
     fallo de entorno explícito (nunca skip silencioso).
- **Criterios de aceptación medibles:**
  - [ ] `pixi run check`, `pixi run test-modes`, `pixi run build`, `pixi run sdk`
    en verde con el componente nuevo.
  - [ ] `map_cpu.mojo` compila con `--emit llvm -O3` sin símbolos de
    `dbbridge`/drivers/threads (`check_selective_compile`).
  - [ ] `check_traceability` cubre todas las rutas nuevas; 0 imports rotos.
  - [ ] Tareas DB disponibles y documentadas; `pixi.lock` resuelto en las
    plataformas declaradas.
- **Métricas de rendimiento objetivo:** `M-BUILD-01` (0 warnings, `-O3`);
  `M-CI-GATES-01`; el arranque de los modos sin DB no cambia (0 sondeos/carga
  de librerías DB).
- **Pasos de verificación:**
  ```bash
  pixi run check
  pixi run test-modes
  pixi run build && pixi run sdk
  python3 tools/ci/check_traceability.py
  python3 tools/ci/check_selective_compile.py
  ```
- **Esfuerzo / riesgo:** M–L · medio.

### T-104 · SQLite a `dlopen`/`OwnedDLHandle` y retirada de `mojo_link`

- **Fase / dependencias:** 2 / T-103.
- **Objetivo:** unificar SQLite con la carga dinámica de `libpq`/`libmariadb`
  y eliminar flags `-Xlinker`/interceptor para permitir `mojo run` y un build
  uniforme.
- **Alcance:** `sqlite/core/ffi.mojo`, `sqlite/core/database.mojo`,
  `sqlite/__init__.mojo`, `dbbridge/ffi/detection.mojo`, scripts/build/MCP,
  `tests/integration/test_dbbridge_sqlite.mojo`.
- **Pasos de implementación:**
  1. Implementar `SqliteFFI` con `OwnedDLHandle` y resolución de los 33
     símbolos `sqlite3_*` (sonames `libsqlite3.so`/`libsqlite3.dylib` y
     candidatos de búsqueda compartidos).
  2. Mantener carga perezosa `_Global` una vez por proceso; errores tipados
     `DbError`/`HalError` si no se encuentra la librería; degradación
     `sqlite_available()` coherente con `available_backends()`.
  3. Eliminar `tools/mojo_link/mojo` y flags `-Xlinker` de tareas DBBridge;
     actualizar `pixi.toml`, scripts y MCP.
  4. Verificar `mojo run` (JIT) de tests/ejemplos SQLite sin enlazado previo y
     `mojo build -O3` en Linux/macOS.
- **Criterios de aceptación medibles:**
  - [ ] 0 referencias a `-Xlinker`/`tools/mojo_link` en tareas/scripts/MCP.
  - [ ] `sqlite_available()` refleja la realidad; ausencia de librería devuelve
    error tipado sin abort; el resto de backends no se afecta.
  - [ ] Todos los tests SQLite (CRUD, tipos, errores, tx, metadatos, pool)
    verdes con `mojo run -O3` y con binario compilado.
  - [ ] `pixi run build`/`sdk` sin flags especiales.
- **Métricas de rendimiento objetivo:** coste de apertura de SQLite no regresa
  >5 % vs baseline; detección cacheada ≤1 `dlopen` por proceso;
  `M-PERF-DB-01` en SQLite.
- **Pasos de verificación:**
  ```bash
  pixi run test-db
  pixi run mojo run -O3 -I src/tux_framework_common -I src -I src/tux_framework_db -I . \
    tests/integration/test_dbbridge_sqlite.mojo
  grep -R -- '-Xlinker\|mojo_link' pixi.toml scripts tools .trae/mcp || true
  ```
- **Esfuerzo / riesgo:** M · medio.

### T-105 · Migración de suites DBBridge a `TestSuite` y categorías del proyecto

- **Fase / dependencias:** 2 / T-103, T-104.
- **Objetivo:** integrar los tests de DBBridge en el modelo de pruebas y
  categorías de tux-framework sin perder cobertura.
- **Alcance:** `tests/unit/test_dbbridge_core.mojo`,
  `tests/integration/test_dbbridge_{sqlite,mariadb,postgres}.mojo`,
  `tests/fixtures/`, `scripts/run-tests.sh`, `tools/ci/check_traceability.py`,
  documentación de pruebas.
- **Pasos de implementación:**
  1. Convertir `test_core`, `test_sqlite`, `test_mariadb`, `test_postgres` a
     funciones `test_*` con `TestSuite.discover_tests[__functions_in_module()]().run()`.
  2. Clasificar por categoría (`unit` para core/sin E/S; `integration` para
     motores; `kat` si se añaden vectores de protocolo/dialecto), con guardas
     de entorno explícitas para servidores reales.
  3. Mover fixtures/goldens a `tests/fixtures/` y actualizar runners/CI.
  4. Actualizar `REQUIRED_PATHS`, conteo de suites, scripts y docs.
- **Criterios de aceptación medibles:**
  - [ ] 100 % de los casos existentes migrados y verdes en entornos con
    servidor; sin tests debilitados/omitidos silenciosamente.
  - [ ] `pixi run test` incluye las nuevas suites y las descubre automáticamente.
  - [ ] Suite MariaDB/PostgreSQL falla de forma explícita y clara si falta
    DSN (no skip).
  - [ ] `pixi run test-modes` sigue verde.
- **Métricas de rendimiento objetivo:** tiempo de compilación/ejecución de la
  suite sin regresión >15 % vs baseline equivalente; `-O3` aplicado.
- **Pasos de verificación:**
  ```bash
  pixi run test
  DBBRIDGE_TEST_PG_DSN='host=/var/run/postgresql port=5432 user=postgres dbname=postgres' \
    pixi run test-db-postgres
  pixi run test-db-mysql
  ```
- **Esfuerzo / riesgo:** M · medio.

---

## 9. Fase 3 — Implementación por componentes y optimizaciones

### T-201 · Utilidad común de carga dinámica y detección FFI unificada

- **Fase / dependencias:** 3 / T-103, T-104.
- **Objetivo:** eliminar la duplicación de `_dlopen`, resolución de símbolos y
  detección entre SQLite, MariaDB, PostgreSQL y `dbbridge/ffi/detection`.
- **Alcance:** `mariadb/core/_dlopen.mojo`, `postgres/core/_dlopen.mojo`,
  `mariadb/core/_ffi.mojo`, `postgres/core/_ffi.mojo`,
  `dbbridge/ffi/detection.mojo`, nueva utilidad compartida en
  `dbbridge`/`tux_framework` (`DynLib`/`OwnedDLHandle`), `sys/fs.mojo`.
- **Pasos de implementación:**
  1. Extraer una utilidad común: candidatos por SO, `$CONDA_PREFIX`, rutas
     junto al ejecutable, `RTLD.NOW | RTLD.GLOBAL | RTLD.NODELETE`, carga
     perezosa `_Global`, resolución `dlsym` tipada y errores `HalError`/`DbError`.
  2. Unificar sonames/candidatos entre detección y `_ffi` (una única fuente de
     verdad); usar `sys.fs.path_exists` en lugar de `std.os.path.exists`.
  3. Mantener `LibpqFFI`/`MariadbFFI`/`SqliteFFI` como tablas de símbolos por
     motor; no crear un ABI de plugin de hardware.
  4. Añadir tests de librería ausente, candidatos, `RTLD` y cacheo por proceso.
- **Criterios de aceptación medibles:**
  - [ ] 0 copias duplicadas de `executable_dir`/`library_candidates`/
    `open_library`/`_dl_sym`.
  - [ ] Detección y carga usan la misma lista de candidatos.
  - [ ] Fallo de biblioteca devuelve `False` en detección y `DbError`/`HalError`
    tipado en apertura, sin abort ni fugas de `dlopen` handles.
  - [ ] `dlopen` por librería ≤ 1 vez por proceso (cacheado).
- **Métricas de rendimiento objetivo:** coste de apertura de conexión no
  aumenta >5 %; detección de disponibilidad ≪ 1 ms tras el primer cacheo;
  `M-RES-FAULT-01` en fallos de librería.
- **Pasos de verificación:**
  ```bash
  pixi run test
  pixi run mojo run -O3 -I src/tux_framework_common -I src -I src/tux_framework_db -I . \
    tests/unit/test_dbbridge_detection.mojo
  ```
- **Esfuerzo / riesgo:** M · medio.

### T-202 · Copias/buffers con `Buffer`, `ArenaAllocator`, `BufferPool` y alineación

- **Fase / dependencias:** 3 / T-103.
- **Objetivo:** sustituir copias y buffers temporales ad-hoc por capacidades
  nativas, reducir asignaciones y garantizar alineación.
- **Alcance:** `dbbridge/core/bytes.mojo`, `dbbridge/core/params.mojo`,
  `dbbridge/core/dialect.mojo`, `sqlite/core/bytes.mojo`,
  `sqlite/core/ffi.mojo`, `postgres/core/bytes.mojo`, `postgres/core/_ffi.mojo`,
  `mariadb/query/result.mojo`, `mariadb/core/_exec.mojo`,
  `mariadb/core/_ffi.mojo`, adaptadores.
- **Pasos de implementación:**
  1. Implementar helper de copia portable sobre `Buffer.copy_from`/`fill` con
     `MutPointer`/`ImmPointer`, manteniendo API interna/externa compatible.
  2. Introducir `ArenaAllocator` por consulta/operación para SQL traducido,
     `_c_string`, buffers de bind/fetch y celdas temporales; `BufferPool` para
     bloques de tamaño fijo; `Array[T,N]` para cabeceras/estados.
  3. Asegurar alineación 64 B (128 B Apple) en buffers de resultado/FFI; usar
     `@align`, `BufferPool`/`Arena` y verificar con tests de offset/alineación.
  4. Sustituir `List[Int64]`/`unsafe_alloc` en rutas que no sean API pública;
     documentar las excepciones que sí permanecen.
  5. Benchmark de copias antes/después y `perf stat`/`callgrind`.
- **Criterios de aceptación medibles:**
  - [ ] Copias de bytes de los módulos objetivo usan la ruta nativa/Buffer y
    pasan paridad bit a bit con oráculo escalar.
  - [ ] 0 `unsafe_alloc`/`List` dinámico en los bucles calientes marcados
    (gate estático + instrumentación de asignaciones).
  - [ ] Alineación verificada en compilación/tests (`size_of`/`align_of`,
    dirección módulo 64/128).
  - [ ] `M-PERF-DB-01` sin regresión y `M-PERF-DB-02` mejorado en rutas
    afectadas.
- **Métricas de rendimiento objetivo:** `M-PERF-SIMD-01` (≥1,5× escalar y
  ≥90 % de `Buffer.copy_from`), `M-PERF-ALLOC-01` (0 allocs en rutas
  marcadas), `M-PERF-DB-02` (mejora de select/params/result).
- **Pasos de verificación:**
  ```bash
  pixi run test
  python3 tools/ci/check_no_malloc.py
  pixi run bench-db
  pixi run mojo run -O3 -I src/tux_framework_common -I src -I src/tux_framework_db -I . \
    tests/unit/test_dbbridge_memory.mojo
  ```
- **Esfuerzo / riesgo:** M · bajo–medio.

### T-203 · Kernels SIMD por arquitectura y optimizaciones a nivel de instrucción

- **Fase / dependencias:** 3 / T-202.
- **Objetivo:** extraer el máximo rendimiento a copias, escaneo SQL, bytea,
  CSV/COPY y parsers con kernels especializados por arquitectura y fallback
  escalar.
- **Alcance:** nuevo módulo de kernels SIMD en `dbbridge/core/` o
  `tux_framework_db` + `tux_framework_common/memory/buffer.mojo`,
  `sqlite/postgres/core/bytes.mojo`, `mariadb/query/result.mojo`,
  `dbbridge/core/{dialect,result,params}.mojo`,
  `postgres/{query/copyfmt,types/text,query/result}.mojo`,
  `tests/unit/test_dbbridge_simd.mojo`, `tests/benchmark/bench_db_simd.mojo`.
- **Pasos de implementación:**
  1. Implementar kernels de copia vectorizados con `vectorize`/`simd_width_of`
     y `comptime match` por ancho (x86 AVX2/AVX-512/SSE, ARM NEON/SVE,
     RISC-V RVV, escalar), con cola/tail explícita y alineación 64/128 B.
  2. Implementar escáner SQL SIMD para `?`, comillas, comentarios y `$tag$`
     (máquina de estados vectorizable o lookup por bloques), respetando
     exactamente la semántica actual.
  3. Implementar bytea hex encode/decode con LUT/tablas y bloques 16/32 B;
     CSV/COPY encode/decode y `quote_identifier` con fast paths SIMD.
  4. Optimizar parsers de enteros/flotantes con búsqueda de signo/dígito
     vectorizada o branchless; eliminar mensajes de error eager.
  5. Aplicar optimizaciones a nivel de instrucción: desenrollado, eliminación
     de dependencias/branches, `@inline(.always)` selectivo, `prefetch` cuando
     la medición lo justifique, evitar comprobaciones redundantes en caliente;
     mantener oráculo escalar y paridad bit a bit.
  6. Auditar con `objdump`/LLVM/`perf stat`/`callgrind`; documentar
     instrucciones emitidas y bytes/ciclo.
- **Criterios de aceptación medibles:**
  - [ ] Paridad bit a bit escalar vs SIMD en tests exhaustivos (0..255,
    longitudes 0..4 KiB, casos borde UTF-8/escapes/`$tag$`).
  - [ ] Selección por `comptime if CompilationTarget.is_*` y
    `simd_width_of`/KSC; 0 ramas de ISA en rutas calientes de usuario.
  - [ ] `M-PERF-SIMD-01/02` cumplidos en x86_64; paridad y sin regresión en
    ARM64/RISC-V (emisión IR + ejecución si disponible).
  - [ ] 0 fallos en fuzz 50 000 casos de escáner/hex/CSV.
- **Métricas de rendimiento objetivo:** `M-PERF-SIMD-01` (copia ≥1,5× escalar,
  ≥90 % `Buffer.copy_from`), `M-PERF-SIMD-02` (escáneres ≥2×, parsers ≥1,5×),
  `M-PERF-DB-01` sin regresión, bytes/ciclo y ciclos por operación reportados
  con `perf stat`/`callgrind`.
- **Pasos de verificación:**
  ```bash
  pixi run test
  pixi run bench-db-simd
  pixi run mojo build --emit llvm --target-triple aarch64-unknown-linux-gnu \
    -I src/tux_framework_common -I src -I src/tux_framework_db -I . \
    tests/arch/db_probe.mojo
  ```
- **Esfuerzo / riesgo:** M–L · medio.

### T-204 · Timeout y cancelación determinista (Event + Reactor + TscClock/Watchdog)

- **Fase / dependencias:** 3 / T-101, T-103.
- **Objetivo:** eliminar `usleep`/sondeo por iteraciones/`List[Int64]` y
  construir timeout/cancelación acotado, reproducible y sin puntos de bloqueo
  no deterministas.
- **Alcance:** `dbbridge/connection.mojo` (`_timeout_thread`, `_spawn_timeout`,
  `query` con `QueryOptions`), `dbbridge/core/options.mojo`, tests de timeout
  SQLite/PostgreSQL, `tests/constant_time/test_db_jitter.mojo`.
- **Pasos de implementación:**
  1. Sustituir `List[Int64]` + `atomic_load_relaxed` por `Event.from_atomic_addr`
     (bandera 0/1 `UInt32` alineada) o `AtomicFlag` 64-bit si el contrato lo
     requiere; mantener orden acquire/release donde corresponda.
  2. Sustituir `usleep(1000)`/contador por `Reactor.wait_flag(flag_addr,
     budget_cycles, clock, allow_park=True)` o `Watchdog` + `TscClock`
     (calibrado una vez por conexión/servicio); presupuesto calculado con
     `ns_to_cycles`/`delta_ns`, sin división en caliente.
  3. Diseñar servicio de temporizador compartido (hilo Reactor/eventfd o
     `ThreadHandle` + `Event`/`Reactor`) para evitar un hilo/fd por consulta;
     documentar el coste y limpiar con `__deinit__`.
  4. Al vencer, invocar `sqlite3_interrupt`/`PQcancel`; evitar carreras
     post-consulta (flag release/acquire + join); `timeout_ms <= 0` no crea
     temporizador.
  5. Integrar opcionalmente `Config.with_budget_ns`/`as_realtime` en
     `QueryOptions` sin romper la firma; **no** extender `HalExecutor` con
     callbacks sin ADR y sin revisar la frontera de corrutinas/selectividad.
  6. Medir jitter/sobrecoste con `LatencyHistogram` y `TscClock`.
- **Criterios de aceptación medibles:**
  - [ ] 0 `usleep`/sondeo por contador en la ruta de timeout; 0 hilos/fds
    huérfanos tras 10 000 ciclos.
  - [ ] SQLite y PostgreSQL reales cancelan una consulta lenta y la conexión
    queda reutilizable; MariaDB mantiene sus timeouts de red documentados.
  - [ ] Sin condición de carrera entre fin de consulta y cancelación (tests
    repetidos, sanitizers).
  - [ ] `timeout_ms` respeta el plazo con `M-RT-DEADLINE-01`; jitter
    `M-RT-JITTER-01` en entorno aislado.
- **Métricas de rendimiento objetivo:** `M-RT-DEADLINE-01` (sobrecoste p99
  ≤ 2 ms Linux / ≤ 1 ms macOS), `M-RT-JITTER-01` (p99−p50 < 1 % aislado),
  sin regresión de latencia de consultas sin timeout.
- **Pasos de verificación:**
  ```bash
  pixi run test-db
  taskset -c 0 pixi run mojo run -O3 \
    -I src/tux_framework_common -I src -I src/tux_framework_db -I . \
    tests/constant_time/test_db_jitter.mojo
  DBBRIDGE_TEST_PG_DSN='host=/var/run/postgresql port=5432 user=postgres dbname=postgres' \
    pixi run test-db-postgres
  ```
- **Esfuerzo / riesgo:** M–L · medio–alto.

### T-205 · Pool unificado thread-safe con Lease, salud, failover y watchdog

- **Fase / dependencias:** 3 / T-101, T-204, T-202.
- **Objetivo:** unificar el pool portable y el pool PostgreSQL en un pool
  genérico resiliente, determinista y sin asignación en ruta de espera.
- **Alcance:** `dbbridge/pool/pool.mojo`, `postgres/pool/pool.mojo`,
  adaptadores de conexión, `dbbridge/core/config.mojo`, tests de pool,
  benchmarks de pool.
- **Pasos de implementación:**
  1. Definir API común conservando `Pool`/`PoolConfig`/`PoolStats` y la
     semántica de `Lease`/`PoolRef`/`ConnectionPool`; mapear campos sin romper
     consumidores.
  2. Usar `threads.Mutex`/`CondVar` para exclusión/espera; `ArenaAllocator` o
     `Array` fija para slots/handles; `SeqLock`/`SnapshotAB` para `PoolStats`;
     `Event` para cierre/parada; `MpmcQueue` opcional si se necesita cola de
     espera justa/acotada.
  3. Sustituir `perf_counter_ns`/`clock_gettime` por `TscClock`/`Watchdog`;
     eliminar `unsafe_alloc[Int64](2)` usando `Array[Int64, 2]`/pila para
     `timespec`; conservar `pthread_cond_timedwait` detrás de la capa `threads`.
  4. Implementar health checks (`is_open`/`ping`/`is_alive`/`PQreset`),
     `validate_on_acquire`/`checkout`, `on_return` (`ROLLBACK`/`DISCARD ALL`),
     descarte/cuarentena, reaper explícito o acotado, política de reconexión/
     failover y contadores de estadísticas.
  5. Integrar `LatencyHistogram` (adquisición/espera) y `Logger` (descartes,
     reap, cerrado) sin `"DEBUG:"` residual ni secretos.
  6. Añadir tests de agotamiento, timeout, cierre, lease escapado, conexión
     muerta, reconexión y concurrencia; bench de adquisición/liberación.
- **Criterios de aceptación medibles:**
  - [ ] Un único pool genérico soporta SQLite/MariaDB/PostgreSQL con health
    check, lease y reconexión; API compatible o con shims documentados.
  - [ ] 0 `unsafe_alloc` en espera; 0 hilos/fds huérfanos tras 10 000 ciclos;
    `Lease` exactamente una devolución; sin doble liberación.
  - [ ] Tests de agotamiento/timeout/cierre/reap/reconexión/failover verdes;
    `M-RES-FAULT-01`, `M-RES-LEAK-01`, `M-RES-CONC-01`.
  - [ ] `PoolStats` consistente bajo concurrencia; sin regresión de
    throughput/mediana.
- **Métricas de rendimiento objetivo:** `M-RT-JITTER-01`/`M-RT-DEADLINE-01`
  para adquisición/timeout; `M-PERF-DB-01` sin regresión; overhead de
  `acquire`/`release` sin bloqueo en ruta libre medido con `LatencyHistogram`
  (objetivo ≤ 1 µs mediana si el entorno lo permite, y documentado si no);
  `M-RES-LEAK-01` 0 fugas.
- **Pasos de verificación:**
  ```bash
  pixi run test
  pixi run bench-db
  pixi run mojo run -O3 -I src/tux_framework_common -I src -I src/tux_framework_db -I . \
    tests/integration/test_dbbridge_pool.mojo
  ```
- **Esfuerzo / riesgo:** L · alto.

### T-206 · Logging estructurado, métricas de latencia y telemetría

- **Fase / dependencias:** 3 / T-103, T-202.
- **Objetivo:** dotar al módulo de observabilidad de bajo coste sin degradar la
  ruta caliente.
- **Alcance:** `dbbridge/connection.mojo` (`ConnectionStats`),
  `dbbridge/pool/pool.mojo`, drivers, nuevo módulo `dbbridge/core/metrics.mojo`
  o equivalente; `sys/log.mojo`, `rt/fastclock.mojo`, `core/telemetry.mojo`.
- **Pasos de implementación:**
  1. Integrar `Logger` con `would_emit()` antes de construir strings; módulos
     con nombre genérico, sin SQL ni credenciales.
  2. Añadir `LatencyHistogram` opcional por conexión/pool (uno por hilo o
     protegido) para p50/p99/WCET; `begin_cycles`/`elapsed_cycles` en puntos
     seleccionados con `-Dtux_framework_TELEMETRY=true` (coste cero sin flag).
  3. No forzar `Telemetry.record` con `OpId` cerrado; si se necesita, ampliar
     contrato con ADR y compatibilidad.
  4. Exponer snapshots de métricas sin allocación en caliente y API de
     habilitación/deshabilitación.
- **Criterios de aceptación medibles:**
  - [ ] 0 logging/SQL/secretos en rutas calientes; `would_emit()` usado antes
    de formatear; 0 warnings de seguridad.
  - [ ] Con telemetría desactivada (`sin -Dtux_framework_TELEMETRY`), el coste
    de los puntos instrumentados es 0 (verificado en ensamblado/IR y test).
  - [ ] Histograma produce p50/p99/wcet coherentes en tests; sin regresión de
    rendimiento >5 % en operaciones DB.
- **Métricas de rendimiento objetivo:** overhead de instrumentación ≤1 % en
  operaciones medidas con flag activo y 0 sin flag; `M-PERF-DB-01` sin
  regresión; métricas de latencia disponibles para T-306.
- **Pasos de verificación:**
  ```bash
  pixi run test
  pixi run mojo run -O3 -Dtux_framework_TELEMETRY=true \
    -I src/tux_framework_common -I src -I src/tux_framework_db -I . \
    tests/integration/test_dbbridge_metrics.mojo
  ```
- **Esfuerzo / riesgo:** S–M · bajo–medio.

### T-207 · Errores tipados, resiliencia de datos, failover y secretos

- **Fase / dependencias:** 3 / T-103, T-101.
- **Objetivo:** endurecer todas las fronteras de error, recuperación y
  protección de credenciales según el diseño T-013.
- **Alcance:** `dbbridge/core/types.mojo`, adaptadores, motores (clasificación
  de errores), `connection.mojo` (reintentos/failover), utilidades de secreto.
- **Pasos de implementación:**
  1. Implementar/verificar mapeo completo de errores nativos a `DbError` y
     conversión `DbError -> HalError` en frontera; conservar `sql`,
     `native_code`, `is_retryable`, `is_constraint_violation`,
     `is_connection_error`.
  2. Corregir/verificar resiliencia de datos: rechazo de truncación MariaDB,
     overflow de enteros, UTF-8 inválido, SQL vacío/NUL, estados transaccionales
     inconsistentes; sin `abort`.
  3. Implementar reintentos con backoff acotado para errores retryable
     (timeout/deadlock/conexión), reconexión/failover de backend según
     `EngineConfig`/política, cuarentena y registro de salud.
  4. Redacción obligatoria de DSN/credenciales en errores/logs; evaluar
     `crypto.params.secure_zero` para buffers temporales de contraseña; pruebas
     de no filtración.
  5. Añadir tests de cada `DbErrorKind` por motor y escenarios de fallo/recuperación.
- **Criterios de aceptación medibles:**
  - [ ] 100 % de la tabla de errores del informe cubierta por tests; 0 casos
    que terminen en `abort`/pánico no controlado.
  - [ ] Reintentos respetan límites y no duplican efectos de escritura
    (idempotencia/reintento seguro documentado).
  - [ ] 0 credenciales/DSN sin redactar en errores/logs; `secure_zero` aplicado
    donde se manejen buffers de secreto.
  - [ ] `M-RES-FAULT-01`, `M-RES-SEC-01` (fuzz 50 000 casos incluido) cumplidos.
- **Métricas de rendimiento objetivo:** `M-RES-FAULT-01` (100 % errores
  tipados, 0 datos perdidos), `M-RES-SEC-01`; sin regresión de latencia en la
  ruta de éxito (`M-PERF-DB-01`).
- **Pasos de verificación:**
  ```bash
  pixi run test
  pixi run test-db
  python3 tools/ci/check_no_malloc.py
  ```
- **Esfuerzo / riesgo:** M · medio.

### T-208 · Caché de sentencias con `simd_hash`, dialecto rápido y `prepare` portable

- **Fase / dependencias:** 3 / T-202, T-204.
- **Objetivo:** eliminar re-preparación/escaneo repetido y ofrecer una API
  portable de statements preparados sin copias innecesarias.
- **Alcance:** `sqlite/session/connection.mojo` (caché existente),
  `postgres/session/connection.mojo` (statements), `mariadb/core/_exec.mojo`
  (reutilizar `MYSQL_STMT`), `dbbridge/core/dialect.mojo`,
  `dbbridge/connection.mojo`, adaptadores.
- **Pasos de implementación:**
  1. Diseñar caché acotada por conexión con clave `(backend, SQL canónico)` y
     `sys.datapath.simd_hash` + verificación exacta de colisión; política de
     tamaño/LRU e invalidación por `DISCARD ALL`/`DEALLOCATE`/esquema.
  2. `PostgreSQL`: reutilizar sentencias preparadas (`PQprepare`/`PQexecPrepared`)
     con nombres únicos; `MariaDB`: reutilizar `MYSQL_STMT` y buffers de bind.
  3. `SQLite`: mantener/optimizar caché de 16, eliminar búsqueda lineal si el
     benchmark lo justifica; protegar correctamente la caché compartida
     (`Mutex` o no compartida).
  4. `dialect`: fast path sin copia cuando el backend no requiere traducción;
     fusionar validación+traducción en un escaneo; usar kernels SIMD de T-203.
  5. Exponer `prepare` portable en `dbbridge` con política de ownership/cierre
     RAII, o documentar el alcance si se difiere.
- **Criterios de aceptación medibles:**
  - [ ] Cache hit-rate ≥95 % en cargas repetitivas; invalidación correcta tras
    DDL/`DISCARD ALL`/`DEALLOCATE`.
  - [ ] 0 fugas de statements; cierre RAII verificado; tests de estrés con
    múltiples SQL y conexiones.
  - [ ] Dialecto: goldens 100 % idénticos; ruta sin traducción no asigna/copia
    innecesariamente.
  - [ ] API pública `prepare` (si se añade) documentada y probada en los 3
    motores; sin ruptura de API existente.
- **Métricas de rendimiento objetivo:** `M-PERF-QUERY-01` (hit-rate ≥95 %,
  CPU/consulta ≤ −20 %); `M-PERF-DB-02`; `M-PERF-DB-01` sin regresión.
- **Pasos de verificación:**
  ```bash
  pixi run test
  pixi run test-db
  DBBRIDGE_TEST_PG_DSN='host=/var/run/postgresql port=5432 user=postgres dbname=postgres' \
    pixi run test-db-postgres
  ```
- **Esfuerzo / riesgo:** M · medio.

### T-209 · `Row`/`Result` perezosos, zero-copy y arena/SoA

- **Fase / dependencias:** 3 / T-202, T-208.
- **Objetivo:** eliminar las 3–6 copias por celda y asignaciones de resultado
  identificadas en la auditoría, manteniendo la API pública.
- **Alcance:** `dbbridge/core/result.mojo`, `sqlite/query/result.mojo`,
  `postgres/query/result.mojo`, `mariadb/query/result.mojo`, adaptadores,
  `tests/benchmark/bench_db.mojo`.
- **Pasos de implementación:**
  1. Diseñar vistas prestadas (`RowView`/`CellRef`) y/o representación en arena
     (columnas SoA/offsets) para resultados; mantener snapshot explícito y
     `ArcPointer` donde aporte compartición barata.
  2. En adaptadores, convertir sin copias intermedias (`row[c]`/`Value` por
     movimiento, `StringSpan`/`Span[UInt8]` para celdas).
  3. En PostgreSQL, evitar `PQgetvalue` + `strlen` redundante; usar
     `PQgetlength` y decodificación directa/pereza; en MariaDB compartir
     nombres/celdas; en SQLite reservar capacidad y evitar `List[Value]` AoS si
     la medición lo exige.
  4. Mantener contrato `Row` sobrevive a `Result`/conexión (documentar si cambia
     a vista con lifetime, usando origen de Mojo o snapshot bajo petición).
  5. Bench de SELECT grande (1000×10 texto/blob) y `perf stat`/callgrind.
- **Criterios de aceptación medibles:**
  - [ ] APIs públicas `Row`/`Result` conservan accesores y semántica; tests de
    paridad funcional 100 %.
  - [ ] Reducción medible de copias/asignaciones por celda (≤1 copia en
    snapshot; 0 copias en vista); `M-PERF-ALLOC-01` en resultados calientes.
  - [ ] `M-PERF-DB-01` y objetivo de mejora de select cumple; sin uso tras
    liberar (`ArcPointer`/lifetime seguro) en tests y sanitizers.
- **Métricas de rendimiento objetivo:** `M-PERF-DB-02` (select ≤2,0 µs/op
  indicativo; −15–25 % mediana), `M-PERF-ALLOC-01`, `M-PERF-QUERY-01`
  (materialización de resultados ≥ −30 % CPU si se combina con T-210).
- **Pasos de verificación:**
  ```bash
  pixi run test
  pixi run bench-db
  taskset -c 0 pixi run mojo run -O3 -I src/tux_framework_common -I src -I src/tux_framework_db -I . \
    tests/integration/test_dbbridge_sqlite.mojo
  ```
- **Esfuerzo / riesgo:** L · alto.

### T-210 · PostgreSQL binario opcional, COPY/batch unificado y streaming

- **Fase / dependencias:** 3 / T-203, T-208, T-209.
- **Objetivo:** maximizar throughput de resultados/inserciones masivas y
  acotar memoria con streaming; conservar protocolo texto como fallback.
- **Alcance:** `postgres/core/_ffi.mojo`, `postgres/session/connection.mojo`,
  `postgres/query/{result,copy,copyfmt}.mojo`, `postgres/types/text.mojo`,
  `dbbridge` API de batch/COPY/streaming; tests/bench con PostgreSQL real.
- **Pasos de implementación:**
  1. Implementar `resultFormat=1` con decodificación por OID (ints, floats,
     bool, bytea, fechas/UUID/texto) y fallback a texto; `paramFormats`
     binario para parámetros cuando aplique.
  2. Sustituir copias byte a byte de `PQgetCopyData`/`_c_string` por
     `Buffer`/copia SIMD; optimizar `encode_bytea` con LUT/preasignación;
     `copyfmt` con kernels SIMD de T-203.
  3. Exponer `execute_many`/batch/COPY unificado y streaming por cursor/fetch
     acotado (API aditiva y documentada), manteniendo buffers en arena.
  4. Pruebas diferenciales texto vs binario y COPY/streaming; `perf stat` y
     benchmark con dataset grande.
- **Criterios de aceptación medibles:**
  - [ ] Paridad funcional 100 % texto vs binario para todos los tipos
    soportados y NULL; errores clasificados igual.
  - [ ] Streaming no materializa el resultado completo (RSS acotado por
    `fetch_size`); COPY/batch sin copias O(n) innecesarias.
  - [ ] Fallback texto permanece disponible y probado; 0 regresión en tipos no
    soportados.
- **Métricas de rendimiento objetivo:** `M-PERF-QUERY-01`: throughput
  resultados grandes ≥1,5× y CPU de materialización ≥ −30 %; COPY ≥1,5×
  baseline; batch ≥1,5× baseline; `M-PERF-DB-01`.
- **Pasos de verificación:**
  ```bash
  DBBRIDGE_TEST_PG_DSN='host=/var/run/postgresql port=5432 user=postgres dbname=postgres' \
    pixi run test-db-postgres
  DBBRIDGE_TEST_PG_DSN='host=/var/run/postgresql port=5432 user=postgres dbname=postgres' \
    pixi run bench-db
  pixi run test-db
  ```
- **Esfuerzo / riesgo:** L · alto (requiere PostgreSQL real y baseline
  reproducible).

### T-211 · Deduplicación de drivers: errores, transacciones, identificadores y params

- **Fase / dependencias:** 3 / T-103, T-207.
- **Objetivo:** reducir deuda y divergencias entre SQLite/MariaDB/PostgreSQL
  extrayendo capas comunes sin romper comportamiento.
- **Alcance:** `dbbridge/drivers/*/adapter.mojo`, `sqlite/mariadb/postgres`
  `session/transaction.mojo`/`connection.mojo`, `types/errors.mojo`,
  `postgres/types/sqlstate.mojo`, `query/params.mojo`, `query/result.mojo`,
  `dbbridge/core/*`.
- **Pasos de implementación:**
  1. Extraer una capa común de clasificación de errores (SQLSTATE/errno/
     result codes) y predicados, con tablas por motor.
  2. Unificar validación de identificadores/savepoints y guardas transaccionales
     RAII parametrizadas.
  3. Unificar helpers de conversión de `Params`/`Value`/`Row` y contratos de
     `Statement`, manteniendo diferencias de protocolo en cada driver.
  4. Revisar accesos a campos privados (`Params._values`, `row._values`) y
     sustituirlos por APIs prestadas/span cuando sea posible.
  5. Añadir tests diferenciales de paridad por motor.
- **Criterios de aceptación medibles:**
  - [ ] 0 duplicación de lógica de validación de identificadores/errores/
    guards; todos los drivers pasan la misma batería de tests de contrato.
  - [ ] Comportamiento observable por motor idéntico a antes (goldens 100 %);
    0 regresiones en `test-db`.
  - [ ] Código muerto/legacy restante eliminado o reportado; `doc-gate` y
    `check_traceability` en verde.
- **Métricas de rendimiento objetivo:** sin regresión >5 % mediana / >10 % p99
  (`M-PERF-DB-01`); reducción de líneas duplicadas documentada (objetivo
  cualitativo ≥30 % en helpers duplicados) sin impacto en latencia.
- **Pasos de verificación:**
  ```bash
  pixi run test-db
  pixi run test-db-mysql
  DBBRIDGE_TEST_PG_DSN='host=/var/run/postgresql port=5432 user=postgres dbname=postgres' \
    pixi run test-db-postgres
  ```
- **Esfuerzo / riesgo:** M · medio.

### T-212 · Perfil de tiempo real determinista: aislamiento, workers y política

- **Fase / dependencias:** 3 / T-101, T-102, T-204, T-205.
- **Objetivo:** ofrecer un perfil RT determinista extremo para el plano de
  control de BD y workers, con degradación segura en plataformas sin soporte.
- **Alcance:** nuevo módulo/perfil `dbbridge/core/runtime_profile.mojo` (o
  equivalente), `rt/policy.mojo`, `rt/sched.mojo`, `rt/fastclock.mojo`,
  `sys/tuning.mojo`, integración en pool/workers/connection; tests
  `tests/unit/test_dbbridge_rt.mojo`, `tests/constant_time/test_db_jitter.mojo`.
- **Pasos de implementación:**
  1. Detectar kernel RT y plan de núcleos una vez (`detect_kernel_rt`,
     `plan_cores`, `select_cpu`); aplicar `rt.policy.bind_rt`/`bind_current`
     con `RtMode.hard`/`soft` y registrar `degraded`/`RtBinding`.
  2. Aplicar `sys.tuning.TuningState` (cpuset/aislamiento, IRQ fuera de CPUs
     dedicadas, governor `performance`, C-states, THP), `mlock_all` y
     `pin_to_cpu(s)` para workers/temporizador; usar `set_fifo_current` cuando
     aplique.
  3. Configurar temporizador/control con `Reactor` 3 etapas + `Watchdog`;
     evitar `usleep`, logging,Syscalls y `malloc` en ruta caliente; evaluar
     `CorertSession` (broker) si está disponible, degradando al plan local.
  4. Definir configuración opcional en API compatible (`Config.with_budget_ns`/
     `as_realtime` o parámetros opcionales) sin romper `EngineConfig`/firmas.
  5. Medir jitter `p99-p50` y latencia p99 en entorno aislado; documentar
     degradación macOS (QoS `USER_INTERACTIVE`, sin afinidad/mlock).
- **Criterios de aceptación medibles:**
  - [ ] Perfil RT aplica/restaura configuración de forma idempotente; `hard`
    sólo con todas las condiciones; `degraded=True` cuando falta alguna.
  - [ ] Workers/temporizador pinneados y con prioridad correcta en Linux;
    macOS degrada a `soft` con QoS y sin errores.
  - [ ] Tests de jitter aislado (`M-RT-JITTER-01`, `M-RT-BIND-01`) y de
    degradación en macOS/entornos sin privilegios.
  - [ ] 0 fugas de CPU/IRQ/tuning al cerrar (restore verificado).
- **Métricas de rendimiento objetivo:** `M-RT-JITTER-01` (p99−p50 <1 %
  aislado; `HalExecutor` submit ≤15 ns/op), `M-RT-DEADLINE-01` (≤2 ms Linux),
  `M-RT-BIND-01` (degradación segura + mejora de jitter ≥20 % vs unpinned en
  entorno aislado si el hardware lo permite).
- **Pasos de verificación:**
  ```bash
  pixi run test
  taskset -c 0 pixi run mojo run -O3 \
    -I src/tux_framework_common -I src -I src/tux_framework_db -I . \
    tests/constant_time/test_db_jitter.mojo
  pixi run mojo run -O3 -I src/tux_framework_common -I src -I . \
    tests/unit/test_rt_policy.mojo
  ```
- **Esfuerzo / riesgo:** M · medio-alto.

---

## 10. Fase 4 — Pruebas unitarias, integración, rendimiento y RT

### T-301 · Suite unitaria/contractual completa y fuzz masivo

- **Fase / dependencias:** 4 / T-101..T-212.
- **Objetivo:** cubrir todos los componentes nuevos con pruebas unitarias,
  contractuales y fuzz, con trazabilidad requisito→test.
- **Alcance:** `tests/unit/{test_threads*,test_dbbridge_*,test_db_*}.mojo`,
  `tests/arch/test_db_abi_layouts.mojo`, fixtures, `tests/fixtures/`.
- **Pasos de implementación:**
  1. Revisar mapa requisito→test; añadir tests faltantes para APIs nuevas,
     errores, límites, alignment, buffers, SIMD, parsers y thread primitives.
  2. Añadir fuzz determinista de ≥50 000 casos para dialecto (SQL scanner,
     quoting, redacción), int/float parser, bytea/CSV encode/decode y
     conversión de tipos; comparar con oráculo escalar y comprobar ausencia de
     pánicos/mismatch.
  3. Organizar suites por categoría (`unit`, `kat`, `integration`, `arch`,
     `constant_time` según corresponda) con `TestSuite`.
  4. Verificar ejecución determinista y sin dependencias de orden/estado global.
- **Criterios de aceptación medibles:**
  - [ ] 100 % de tareas con test asignado; ≥? (definir en T-001) cobertura de
    rutas públicas y errores.
  - [ ] Fuzz 50 000 casos: 0 fallos, 0 abort, 0 discrepancias; tiempo de
    ejecución acotado en CI.
  - [ ] Todos los tests son `test_*` `raises`, independientes, sin sleep/orden.
  - [ ] `pixi run test` incluye todas las suites y queda verde.
- **Métricas de rendimiento objetivo:** ejecución de suite unitaria dentro del
  presupuesto de CI (documentado en T-002, p. ej. sin regresión >20 % vs
  baseline); tests de SIMD con paridad 100 %; `M-RES-SEC-01` fuzz.
- **Pasos de verificación:**
  ```bash
  pixi run test
  pixi run mojo run -O3 -I src/tux_framework_common -I src -I src/tux_framework_db -I . \
    tests/unit/test_dbbridge_fuzz.mojo
  ```
- **Esfuerzo / riesgo:** M · medio.

### T-302 · Pruebas diferenciales SQLite/MariaDB/PostgreSQL y goldens

- **Fase / dependencias:** 4 / T-103, T-211.
- **Objetivo:** garantizar paridad funcional byte a byte con la línea base y
  entre motores cuando aplique.
- **Alcance:** `tests/integration/test_dbbridge_{sqlite,mariadb,postgres}.mojo`,
  goldens de dialecto/errores, fixtures DSN, scripts CI.
- **Pasos de implementación:**
  1. Ejecutar todas las operaciones CRUD, tipos, NULL/blob, transacciones,
     savepoints, metadatos, pool, COPY/batch/streaming y errores contra
     baseline/goldens.
  2. Añadir comparativa texto vs binario PostgreSQL y vector vs escalar SIMD.
  3. Definir guards explícitos de DSN (fallo de entorno vs skip documentado si
     CI sin servidor; el informe exige fallo explícito en local).
  4. Archivar salidas/checksums de resultados y SQL generado.
- **Criterios de aceptación medibles:**
  - [ ] 100 % de goldens coinciden (0 diferencias de resultado/SQL/errores).
  - [ ] Las 3 suites pasan en entornos con servidor; SQLite siempre en CI.
  - [ ] 0 regresiones de datos/tipos/errores; cobertura de casos borde.
- **Métricas de rendimiento objetivo:** `M-PERF-DB-01` sin regresión; baseline
  y resultados de `perf stat`/bench registrados; `M-RES-FAULT-01` en errores
  nativos.
- **Pasos de verificación:**
  ```bash
  pixi run test-db
  pixi run test-db-mysql
  DBBRIDGE_TEST_PG_DSN='host=/var/run/postgresql port=5432 user=postgres dbname=postgres' \
    pixi run test-db-postgres
  ```
- **Esfuerzo / riesgo:** M · medio.

### T-303 · Estrés, carreras y sanitizers

- **Fase / dependencias:** 4 / T-101, T-205, T-301.
- **Objetivo:** validar la corrección concurrente y de memoria bajo contención
  extrema.
- **Alcance:** `tests/stress/` (threads), tests de pool, timeout, cancelación,
  `tests/constant_time/test_failure_recovery`? scripts CI sanitizers.
- **Pasos de implementación:**
  1. Migrar/ampliar `stress_threads` (1/2/4/10/64 workers, 50 pools, 50
     `parallel_for`, contador bajo contención).
  2. Añadir estrés de pool/lease (múltiples hilos, cierre concurrente,
     timeout/adquisición, conexiones muertas, reconexión, failover).
  3. Ejecutar TSan/ASan/LSan según matriz soportada; veredicto por búsqueda
     de warnings, no sólo exit code; watchdog para joins colgados.
  4. Pruebas de timestamp/orden y aritmética exacta bajo carga.
- **Criterios de aceptación medibles:**
  - [ ] Estrés con aritmética correcta en todas las rondas; 0 cuelgues.
  - [ ] 0 warnings TSan/ASan/LSan en la matriz soportada; 0 fugas.
  - [ ] `Lease` exactamente una vez; 0 dobles liberaciones; 0 handles escapados.
- **Métricas de rendimiento objetivo:** `M-RES-CONC-01` (0 warnings), `M-THR-BASE-01`
  (escalado y latencias), `M-RES-LEAK-01` (0 fugas), `M-RT-JITTER-01` en
  ejecución aislada.
- **Pasos de verificación:**
  ```bash
  pixi run stress
  pixi run stress-tsan   # macOS
  pixi run stress-asan   # Linux
  pixi run mojo run -O3 -I src/tux_framework_common -I src -I src/tux_framework_db -I . \
    tests/integration/test_dbbridge_pool_stress.mojo
  ```
- **Esfuerzo / riesgo:** M · medio-alto.

### T-304 · Pruebas de ABI/layout y compilación cruzada de IR

- **Fase / dependencias:** 4 / T-101, T-103, T-203.
- **Objetivo:** asegurar corrección de FFI, layout de structs y compilación
  multiarquitectura antes de ejecutar en hardware nativo.
- **Alcance:** `tests/arch/test_db_abi_layouts.mojo`, `tests/arch/db_probe.mojo`,
  `tests/arch/test_threads_layout.mojo`, scripts de cross-compile.
- **Pasos de implementación:**
  1. Añadir asserts de `size_of`/`align_of` para `MysqlBind`, `_MysqlFieldPrefix`,
     `Atomic[Int64]`, `Event`, `TaskSlot`, `BufferPool`, blobs pthread y
     handles relevantes; documentar valores LP64 esperados.
  2. Emitir IR LLVM para `aarch64-unknown-linux-gnu`, `arm64-apple-macos14`,
     `riscv64-unknown-linux-gnu` (y comprobar fallback LoongArch documentado)
     con sonda que importe `tux_framework_db` y `tux_framework.threads`.
  3. Verificar que no haya ramas ISA en caliente y que las guardas
     `comptime if` cubran Linux/macOS x86/ARM/RISC-V.
  4. Añadir al CI los comandos de cross-compile y fallo si no se emite IR.
- **Criterios de aceptación medibles:**
  - [ ] Asserts de layout compilan y pasan en todas las plataformas de 64 bits
    soportadas.
  - [ ] 3 tripletas IR generadas (y fallback LoongArch documentado); sonda sin
    errores; 0 símbolos prohibidos/`max.*` en DB.
  - [ ] No hay ramas de ISA en rutas calientes; todas las específicas usan
    `comptime if`/KSC.
- **Métricas de rendimiento objetivo:** `M-ARCH-ABI-01` (asserts), `M-ARCH-CROSS-01`
  (IR cruzado), `M-BUILD-01` (0 warnings).
- **Pasos de verificación:**
  ```bash
  pixi run mojo run -O3 -I src/tux_framework_common -I src -I src/tux_framework_db -I . \
    tests/arch/test_db_abi_layouts.mojo
  for t in aarch64-unknown-linux-gnu arm64-apple-macos14 riscv64-unknown-linux-gnu; do
    pixi run mojo build --emit llvm --target-triple "$t" \
      -I src/tux_framework_common -I src -I src/tux_framework_db -I . \
      tests/arch/db_probe.mojo
  done
  ```
- **Esfuerzo / riesgo:** S–M · medio.

### T-305 · Resiliencia bajo carga extrema: inyección de fallos, soak y failover

- **Fase / dependencias:** 4 / T-205, T-207, T-302.
- **Objetivo:** demostrar recuperación automática, ausencia de fugas y
  corrección bajo fallos y carga sostenida.
- **Alcance:** nuevo `tests/integration/test_dbbridge_faults.mojo` (o
  `tests/stress/`), scripts de soak, harness de inyección, CI.
- **Pasos de implementación:**
  1. Implementar matriz de fallos: librería ausente, DSN inválido, conexión
     cortada/reset, timeout de consulta, cancelación concurrente, deadlock,
     restricción/errores SQLSTATE, pool agotado, conexión cerrada devuelta,
     fallo de `PQreset`/reconexión, señal de parada (`StopWatcher`), fallo de
     asignación controlada (si viable), truncación/overflow/UTF-8 inválido.
  2. Implementar carga sostenida: N ciclos (p. ej. 10^5–10^6 operaciones o
     10 000 acquire/release/timeout) con varios workers y tanto éxito como
     fallos; medir memoria/fds/hilos y consistencia de datos.
  3. Probar failover configurado y cuarentena: recuperación automática,
     reintentos acotados, ausencia de duplicación/corrupción, restauración de
     estado de tune/RT al cerrar.
  4. Ejecutar bajo sanitizers donde esté disponible y con watchdog de tiempo.
- **Criterios de aceptación medibles:**
  - [ ] 100 % de la matriz de fallos produce error tipado o degradación
    controlada; 0 `abort`, 0 pánico no controlado, 0 cuelgue.
  - [ ] 10^6 operaciones concurrentes: 0 pérdidas/corrupciones; recuperación
    en ≤ 2 reintentos o política configurada.
  - [ ] `M-RES-LEAK-01`: 0 fds/hilos huérfanos; RSS estable tras warmup.
  - [ ] Evidencia de restauración completa de `TuningState`/afinidad/RT.
- **Métricas de rendimiento objetivo:** `M-RES-FAULT-01`, `M-RES-LEAK-01`,
  `M-RES-CONC-01`; `M-RT-DEADLINE-01` durante fallos de timeout; sin
  degradación >10 % en operaciones exitosas bajo inyección moderada.
- **Pasos de verificación:**
  ```bash
  pixi run mojo run -O3 -I src/tux_framework_common -I src -I src/tux_framework_db -I . \
    tests/integration/test_dbbridge_faults.mojo
  pixi run test-db
  pixi run stress-asan   # Linux; equivalente TSan en macOS
  ```
- **Esfuerzo / riesgo:** M–L · medio.

### T-306 · Benchmark de rendimiento, RT/jitter y roofline

- **Fase / dependencias:** 4 / T-202..T-212.
- **Objetivo:** demostrar cuantitativamente el rendimiento y la determinismo
  frente a baseline; evitar regresiones no justificadas.
- **Alcance:** `tests/benchmark/bench_db*.mojo`, `tests/benchmark/bench_threads.mojo`,
  `tests/constant_time/test_db_jitter.mojo`, scripts de benchmark, documento
  de resultados.
- **Pasos de implementación:**
  1. Portar/extender `bench_engines` a `tests/benchmark/bench_db.mojo` con
     operaciones insert/select/update/delete, pool, timeout, COPY, result
     materialization; usar `LatencyHistogram`/`TscClock` y medir RSS.
  2. Añadir benchmarks de SIMD (`bench_db_simd.mojo`), threads (`parallel_for`,
     spawn/join, atomic contention) y control RT/pool.
  3. Medir antes/después (T-002 baseline) con ≥30 repeticiones, mediana/p95/
     p99/CV, `taskset -c 0`; usar `perf stat` y/o `callgrind` (`Ir`) para
     justificar optimizaciones y comparar contra roofline/STREAM.
  4. Definir gates de CI de no regresión (fallar si mediana > +5 % o p99 >
     +10 % sin ganancia documentada).
  5. Publicar resultados por motor/arquitectura en `docs/`.
- **Criterios de aceptación medibles:**
  - [ ] Todos los benchmarks compilan/ejecutan con `-O3` y producen resultados
    completos; baseline y resultado final comparados.
  - [ ] `M-PERF-DB-01/02`, `M-PERF-SIMD-01/02`, `M-PERF-ALLOC-01`,
    `M-PERF-QUERY-01`, `M-THR-BASE-01`, `M-RT-JITTER-01`, `M-RT-DEADLINE-01`
    medidos y reportados.
  - [ ] Ninguna regresión no justificada; mejoras justificadas con
    `perf stat`/callgrind y bytes/ciclo.
  - [ ] Jitter aislado cumple p99−p50 <1 %; en host compartido documentado.
- **Métricas de rendimiento objetivo:** las de §3 (`M-PERF-*`, `M-RT-*`,
  `M-THR-*`), en particular `M-PERF-DB-02` (mejora indicativa SQLite select
  ≤2,0 µs/op, insert ≤5,0, update ≤2,2, delete ≤2,4), SIMD ≥1,5–2×,
  `M-PERF-ALLOC-01` 0 allocs calientes, `M-THR-BASE-01` sin regresión.
- **Pasos de verificación:**
  ```bash
  pixi run bench-db
  pixi run bench-db-simd
  taskset -c 0 pixi run mojo run -O3 -I src/tux_framework_common -I src -I . \
    tests/benchmark/bench_async.mojo
  taskset -c 0 pixi run mojo run -O3 \
    -I src/tux_framework_common -I src -I src/tux_framework_db -I . \
    tests/constant_time/test_db_jitter.mojo
  perf stat -e cycles,instructions,cache-misses,branch-misses -r 5 \
    pixi run bench-db
  ```
- **Esfuerzo / riesgo:** M · medio.

---

## 11. Fase 5 — Validación multiplataforma y multiarquitectura

### T-401 · Matriz ejecutada Linux x86_64/ARM64, macOS arm64, RISC-V y LoongArch

- **Fase / dependencias:** 5 / T-303..T-306.
- **Objetivo:** verificar en cada plataforma/soporte real el comportamiento
  funcional, RT, SIMD y multithread.
- **Alcance:** CI/workflows, scripts de test/bench, `tests/arch`,
  documentación de resultados; matrices de plataforma.
- **Pasos de implementación:**
  1. Definir matriz: Linux x86_64 (obligatoria), Linux ARM64, macOS arm64,
     RISC-V 64 (ejecución si hardware/qemu disponible; como mínimo IR),
     LoongArch64 (fallback portable documentado).
  2. Ejecutar suites (`test`, `test-db`, `test-db-mysql/postgres` según DSN),
     `test-modes`, `build`, `sdk`, benchmarks y jitter en cada plataforma.
  3. Verificar diferencias esperadas: afinidad macOS/no-op, `RtMode.soft`/QoS,
     `.dylib`/`.so`, layout pthread, `dlopen` candidatos, `pthread` en libc.
  4. Documentar resultados y cobertura real vs no ejecutada (no ocultar).
- **Criterios de aceptación medibles:**
  - [ ] Linux x86_64: 100 % suites y gates verdes.
  - [ ] Linux ARM64 y macOS arm64: suites ejecutadas en CI/hardware (o
    justificación de infraestructura con IR+guards verificados); 0 fallos.
  - [ ] RISC-V/LoongArch: IR cruzado emitido; ejecución/documentación de
    cobertura; 0 dependencias de ISA no guardadas.
  - [ ] Matriz de resultados publicada en `docs/`.
- **Métricas de rendimiento objetivo:** `M-ARCH-CROSS-01`,
  `M-RT-JITTER-01` y `M-ARCH-ABI-01` verificados en cada arquitectura
  ejecutada; sin regresión >5 %/10 % respecto a baseline por plataforma.
- **Pasos de verificación:**
  ```bash
  # en cada plataforma
  pixi run check && pixi run test && pixi run test-modes
  pixi run build && pixi run sdk
  pixi run test-db
  # cross-compile IR
  for t in aarch64-unknown-linux-gnu arm64-apple-macos14 riscv64-unknown-linux-gnu; do
    pixi run mojo build --emit llvm --target-triple "$t" \
      -I src/tux_framework_common -I src -I src/tux_framework_db -I . \
      tests/arch/db_probe.mojo
  done
  ```
- **Esfuerzo / riesgo:** M · medio (depende de infraestructura).

### T-402 · Auditoría de selección de ISA/fallback y emisión LLVM

- **Fase / dependencias:** 5 / T-203, T-304.
- **Objetivo:** garantizar que las optimizaciones SIMD se seleccionan en
  tiempo de compilación y tienen fallback correcto en cada ISA.
- **Alcance:** helpers SIMD de T-203, `dispatch/specialization` (patrón KSC),
  `sys/hwcaps` si aplica, `tests/arch`.
- **Pasos de implementación:**
  1. Revisar todas las rutas SIMD: `comptime if CompilationTarget.is_x86()/
     is_arm()/is_riscv()/is_linux()/is_macos()`, sin ramas ISA en runtime.
  2. Verificar con emisión LLVM/asm que los targets soportados emiten las
     instrucciones esperadas (AVX2/NEON/RVV) y que las rutas genéricas no
     emiten instrucciones no soportadas (sin `SIGILL`).
  3. Probar paridad escalar vs SIMD en cada arquitectura disponible y en
     compilación cruzada; documentar anchos y fallbacks.
  4. Añadir al CI chequeo de ausencia de tokens de rama ISA en código de
     usuario o justificaciones.
- **Criterios de aceptación medibles:**
  - [ ] 100 % de kernels con selección `comptime`/KSC y fallback escalar
    bit-exacto; 0 ramas ISA en caliente.
  - [ ] Emisión verificada por arquitectura; 0 instrucciones no soportadas en
    caminos genéricos; paridad en tests.
  - [ ] Documento de matriz SIMD por arquitectura actualizado.
- **Métricas de rendimiento objetivo:** `M-PERF-SIMD-01/02` cumplidos en cada
  arquitectura medida; `M-ARCH-CROSS-01`; sin regresión >5 % en fallback
  escalar respecto a baseline.
- **Pasos de verificación:**
  ```bash
  pixi run mojo build --emit llvm --target-triple aarch64-unknown-linux-gnu \
    -I src/tux_framework_common -I src -I src/tux_framework_db -I . \
    tests/arch/db_probe.mojo
  pixi run mojo build --emit llvm --target-triple riscv64-unknown-linux-gnu \
    -I src/tux_framework_common -I src -I src/tux_framework_db -I . \
    tests/arch/db_probe.mojo
  pixi run test-db-simd
  ```
- **Esfuerzo / riesgo:** S–M · medio.

### T-403 · Degradación segura sin librerías/plataformas y modos sin BD

- **Fase / dependencias:** 5 / T-103, T-401.
- **Objetivo:** verificar que el sistema degrada con errores tipados y sin
  romper modos/compilaciones cuando faltan capacidades.
- **Alcance:** `dbbridge/ffi/detection.mojo`, adaptadores, scripts/modos,
  tests de degradación.
- **Pasos de implementación:**
  1. Probar ausencia/renombrado de `libsqlite3`, `libpq`, `libmariadb`:
     detección coherente, `available_backends()` correcto, apertura devuelve
     error tipado, sin crash/abort.
  2. Probar plataformas sin `pin_to_cpu`/`mlockall` (macOS), sin `io_uring`
     (`epoll`/`busy`), sin `kqueue` (`busy`), sin `PREEMPT_RT` (`soft`/degradado).
  3. Verificar que los modos Mojo-only, MAX-only y combinado (sin DB) compilan
     y pasan sus suites sin incluir `tux_framework_db`; `map_cpu` no emite
     símbolos DB.
  4. Documentar la escalera de degradación y mensajes.
- **Criterios de aceptación medibles:**
  - [ ] 100 % de escenarios de ausencia devuelven error/degradación tipada;
    0 abort, 0 fuga de handles.
  - [ ] Modos sin DB: `pixi run test-modes` y `check_selective_compile` verdes.
  - [ ] Escalera documentada con rutas Linux/macOS/ISA.
- **Métricas de rendimiento objetivo:** arranque/ejecución en modo sin BD sin
  penalización (0 carga de libs DB); `M-RES-FAULT-01`; `M-CI-GATES-01`.
- **Pasos de verificación:**
  ```bash
  pixi run test-modes
  python3 tools/ci/check_selective_compile.py
  pixi run test-db
  ```
- **Esfuerzo / riesgo:** S · bajo–medio.

---

## 12. Fase 6 — Documentación técnica, trazabilidad y cierre

### T-501 · Documentación técnica de arquitectura, API, manuales y ADRs

- **Fase / dependencias:** 6 / T-010..T-403.
- **Objetivo:** mantener la documentación completa, coherente y en español de
  todos los cambios.
- **Alcance:** `.trae/rules/project.md`, `.trae/rules/arquitectura-tuxhal.md`,
  `rules/arquitectura-tux-framework.md`, `docs/MODULARIZACION-TUX-FRAMEWORK.md`,
  `docs/MANUAL-FUNCIONALIDADES-TUX-FRAMEWORK.md`,
  `docs/MANUAL-DESARROLLO-tux-framework.md`,
  `docs/ESPECIFICACION-FRAMEWORK-TUX-HETEROGENEO.md`, `docs/guides/*`,
  `docs/skills.md`, `skills/*`, `README.md`, `src/*/BUILD.toml`,
  `src/*/__init__.mojo`, `pixi.toml` y nuevos docs de tareas/benchmark.
- **Pasos de implementación:**
  1. Actualizar arquitectura (componentes, capas, include paths, modos,
     dependency graph) y fichas por módulo con rutas Linux/macOS/ISA y
     fallbacks.
  2. Documentar API pública, contratos RT/error/alloc/SIMD, ADRs y roadmap
     cerrado; incluir ejemplos de uso `dbbridge`/pools/timeouts.
  3. Documentar metodología y resultados de benchmark/RT, matrices de pruebas y
     matriz de plataformas.
  4. Actualizar skills/MCP/tooling y referencias de comandos.
- **Criterios de aceptación medibles:**
  - [ ] `doc-gate` (mojo doc) 0 warnings en API pública nueva/modificada.
  - [ ] 100 % de módulos/símbolos/suites/comandos nuevos reflejados en el mapa
    de arquitectura y documentación obligatoria.
  - [ ] Diagramas Mermaid y tablas de estado actualizados; enlaces válidos.
  - [ ] ADRs y evidencia de métricas enlazados.
- **Métricas de rendimiento objetivo:** documentación de todas las métricas
  `M-*` con valor baseline/objetivo/resultado; 0 discrepancias entre
  documentación y código (verificación manual/grep).
- **Pasos de verificación:**
  ```bash
  pixi run doc-gate   # tarea de mojo doc --diagnose-missing-doc-strings
  python3 tools/ci/check_traceability.py
  grep -R "INFORME-TECNICO-IMPLEMENTACION-DBBRIDGE\|TAREAS-IMPLEMENTACION-DBBRIDGE" docs README.md | head
  ```
- **Esfuerzo / riesgo:** M · medio.

### T-502 · Trazabilidad final, matrices de prueba/benchmark y evidencia

- **Fase / dependencias:** 6 / T-301..T-403.
- **Objetivo:** cerrar la trazabilidad requisito→tarea→test→métrica y
  conservar evidencia reproducible.
- **Alcance:** Apéndice A del plan, `REQUIRED_PATHS`, resultados de CI/bench,
  documentación.
- **Pasos de implementación:**
  1. Completar la matriz del Apéndice A con estado/evidencia por tarea y test.
  2. Adjuntar resultados finales de `check/test/test-modes/build/sdk`, bench,
     jitter y cross-compile (comandos y salida resumida).
  3. Verificar que no hay requisitos abiertos sin decisión/riesgo registrado.
  4. Revisar `check_no_malloc`, `check_traceability`, `check_selective_compile`
     y `REQUIRED_PATHS` con las rutas finales.
- **Criterios de aceptación medibles:**
  - [ ] Matriz de trazabilidad 100 % completada con enlaces a tests/evidencias.
  - [ ] Todos los gates de §14 ejecutados en la revisión final; 0 fallos.
  - [ ] Evidencia de baseline vs final para todas las `M-*`.
  - [ ] Riesgos residuales documentados y aceptados.
- **Métricas de rendimiento objetivo:** `M-DOC-TRACE-01`, `M-CI-GATES-01`;
  comparativa final de rendimiento/RT publicada.
- **Pasos de verificación:** ejecutar el bloque completo de §14 y archivar
  salida en el documento de evidencia.
- **Esfuerzo / riesgo:** S–M · bajo.

### T-503 · Cutover, limpieza, licencias y release

- **Fase / dependencias:** 6 / T-401..T-502.
- **Objetivo:** dejar el árbol único, limpio y listo para release.
- **Alcance:** raíces `src/`, symlinks `dbbridge`/`threads`, `pixi.toml`/
  `pixi.lock`, `tools/mojo_link` (eliminado), `sdk/`, licencias/NOTICE,
  changelog/README.
- **Pasos de implementación:**
  1. Eliminar symlinks externos y rutas `../../threads.mojo`/`DBBridge.mojo`
     de scripts; verificar compilación desde árbol único.
  2. Conservar `LICENSE`/`NOTICE`/atribuciones (Apache-2.0, crédito MIT flare
     de threads) y documentar en el proyecto.
  3. Actualizar changelog, guía de migración/breaking changes (si aplica),
     `pixi.lock`, `sdk` y tareas finales; retirar código/herramientas muertas.
  4. Ejecutar gates finales y empaquetado; archivar evidencia.
- **Criterios de aceptación medibles:**
  - [ ] 0 symlinks externos/rutas de máquina en imports/código; build
    reproducible desde el árbol del proyecto.
  - [ ] `pixi run check`, `test`, `test-modes`, `build`, `sdk`, `bench` y
    `doc-gate` en verde; `sdk/` solo artefactos según regla.
  - [ ] Licencias/atribuciones presentes; changelog/README actualizados.
- **Métricas de rendimiento objetivo:** `M-BUILD-01` y `M-CI-GATES-01` en la
  versión final; sin regresión respecto a T-306.
- **Pasos de verificación:**
  ```bash
  pixi run check && pixi run test && pixi run test-modes
  pixi run build && pixi run sdk
  pixi run bench-db
  grep -R "\.\./\.\./threads.mojo\|databases/DBBridge.mojo\|tools/mojo_link" \
    src scripts pixi.toml .trae/mcp || true
  ```
- **Esfuerzo / riesgo:** S · bajo–medio.

---

## 13. Apéndice A — Trazabilidad requisito → tarea

| Requisito del usuario / informe | Tareas principales | Pruebas/métricas de cierre |
|---|---|---|
| Análisis de requisitos | T-001, T-003, T-004 | Matriz §13 al 100 %, ADRs |
| Diseño de arquitectura modular | T-010, T-011, T-012, T-013, T-014 | Diagramas, BUILD.toml, ADRs, revisión |
| Integración de `threads` en arquitectura | T-101, T-102 | `tests/unit/test_threads*`, `M-THR-BASE-01` |
| Integración de `dbbridge` en arquitectura | T-103, T-104, T-105 | `pixi run test-db`, `M-CI-GATES-01` |
| Comportamiento de tiempo real determinista | T-011, T-204, T-205, T-212 | `test_executor_jitter`, `test_db_jitter`, `M-RT-*` |
| Rendimiento ultra alto / límite hardware | T-002, T-202, T-203, T-208, T-209, T-210, T-306 | Bench + `perf stat`/callgrind, `M-PERF-*` |
| Resiliencia absoluta, recuperación y failover | T-011, T-013, T-205, T-207, T-305 | Inyección de fallos, `M-RES-*` |
| Optimizaciones SIMD por arquitectura | T-012, T-202, T-203, T-402 | Paridad SIMD/escalar, `M-PERF-SIMD-*`, `M-ARCH-*` |
| Compatibilidad Linux/macOS × x86_64/ARM64/RISC-V | T-014, T-304, T-401, T-402, T-403 | Cross-compile IR, matriz de plataformas, `M-ARCH-*` |
| Pruebas unitarias | T-301 | `pixi run test` |
| Pruebas de rendimiento | T-306 | Benchmarks, `M-PERF-*` |
| Pruebas de resiliencia bajo carga extrema | T-303, T-305 | Estrés, sanitizers, soak, `M-RES-*` |
| Documentación técnica detallada por etapa | T-501, T-502, T-503 + docs por tarea | `doc-gate`, `check_traceability`, matriz final |

---

## 14. Apéndice B — Comandos de verificación consolidados

```bash
# ── Calidad y compuertas del proyecto ──────────────────────────────
pixi run check
pixi run test
pixi run test-modes
pixi run build
pixi run sdk
pixi run doc-gate
pixi run format
python3 tools/ci/check_no_malloc.py
python3 tools/ci/check_abi_versions.py
python3 tools/ci/check_traceability.py
python3 tools/ci/check_selective_compile.py
python3 tools/ci/migrate_async_tokens.py --check --to-unstable

# ── DBBridge (componente nuevo) ────────────────────────────────────
pixi run test-db
pixi run test-db-mysql
DBBRIDGE_TEST_PG_DSN='host=/var/run/postgresql port=5432 user=postgres dbname=postgres' \
  pixi run test-db-postgres
pixi run bench-db
pixi run bench-db-simd
pixi run examples

# ── threads promovido ───────────────────────────────────────────────
pixi run mojo run -O3 -I src/tux_framework_common -I src -I . \
  tests/unit/test_threads.mojo
pixi run stress
pixi run stress-tsan    # macOS
pixi run stress-asan    # Linux

# ── RT / jitter determinista ────────────────────────────────────────
taskset -c 0 pixi run mojo run -O3 \
  -I src/tux_framework_common -I src -I . \
  tests/constant_time/test_executor_jitter.mojo
taskset -c 0 pixi run mojo run -O3 \
  -I src/tux_framework_common -I src -I src/tux_framework_db -I . \
  tests/constant_time/test_db_jitter.mojo
taskset -c 0 pixi run mojo run -O3 \
  -I src/tux_framework_common -I src -I . \
  tests/benchmark/bench_async.mojo

# ── Compilación cruzada de IR ───────────────────────────────────────
for t in aarch64-unknown-linux-gnu arm64-apple-macos14 riscv64-unknown-linux-gnu; do
  pixi run mojo build --emit llvm --target-triple "$t" \
    -I src/tux_framework_common -I src -I src/tux_framework_db -I . \
    tests/arch/db_probe.mojo
done

# ── Perfilado / medición cuantitativa ───────────────────────────────
perf stat -e cycles,instructions,cache-misses,branch-misses -r 5 pixi run bench-db
valgrind --tool=callgrind --callgrind-out-file=build/callgrind.db ./build/test/test_db
```

> **Regla de cierre:** ninguna tarea se considera terminada sin ejecutar su
> bloque de verificación y sin adjuntar la evidencia en el mismo cambio que
> actualiza la documentación y la trazabilidad del proyecto.
