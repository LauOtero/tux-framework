# Reglas del Proyecto: tux-framework — Abstracción de Hardware Heterogéneo

**Subsistema:** `tux-framework` (tux-framework `0.1.0`, ABI de plugins `1`)
**Stack:** Mojo 1.3 · MAX 26.8 · Pixi · Python 3.12+ (tooling) · C23 (solo ABI de plugins y herramientas heredadas)
**Documentos de referencia:** `docs/ESPECIFICACION-FRAMEWORK-TUX-HETEROGENEO.md` y `docs/MANUAL-DESARROLLO-tux-framework.md`.

---

## Idioma y Comunicación

- **Idioma obligatorio:** responde SIEMPRE en español en explicaciones, análisis, diagnósticos, advertencias, docstrings y comentarios del código fuente.
- Los mensajes de error del framework (`HalError`) y las salidas de diagnóstico (`Runtime.diagnose()`) se escriben en español.
- Todo cambio de API pública o de comportamiento debe reflejarse en el mismo cambio en la especificación, el manual y la guía afectada.

## Principio de Framework Universal

tux-framework es un framework base reutilizable por cualquier proyecto (daemons, motores de tiempo real, cómputo GPU, servicios IPC...); **no es un framework privado de ningún consumidor**.

- **Cero acoplamiento al consumidor en el código fuente:** prohibido nombrar proyectos consumidores concretos o sus símbolos internos (p. ej. `tuxcorertd`, `EtherTux`, `EtherCAT`, `tuxwarp_*`, `TUXWARP*`, `tuxcorertd_*`, `ET_FEC_*`) en `src/` y `tests/`. Las referencias históricas de procedencia solo se permiten en `docs/`.
- **Contratos genéricos, no atajos para un caso:** lo que necesita un consumidor se expresa como contrato reutilizable (ABI de SHM `0x000230`, operadores CRC/GF/RS, interfaces `PluginHooks`/`GpuProvider`, primitivas `rt/`, `ipc/`, `exec/`, `wire/`, `sys/`), con nombres neutros y parámetros abiertos; el consumidor se adapta al framework, nunca al contrario.
- **Compatibilidad por valores:** si un consumidor depende de un ABI o de constantes numéricas (p. ej. modos FEC `0/1/2`), se conservan los valores y el layout exacto y solo se renombra el símbolo a un nombre genérico.
- **Lo específico de producto se queda fuera:** protocolos de aplicación, daemons y clientes de servicios concretos viven en el proyecto consumidor. Solo se traen al framework las piezas genéricas reutilizables y siempre con autorización explícita del usuario antes de incorporarlas.

## Mapa de Arquitectura (Consulta Obligatoria)

Antes de modificar cualquier archivo bajo `src/`, `tests/` o `docs/`, consulta el grafo de código indexado en el servidor MCP `codebase-memory-mcp` (índice del proyecto: `tux-framework-src`):

1. **Consultar** el índice MCP `tux-framework-src` con `search_code`, `get_graph_schema`, `get_architecture` o `index_status` para localizar componentes, capas, símbolos clave y reglas de include path por módulo (`tux_framework`, `tux_framework_common`, `tux_framework_db`, `tux_framework_gpu`, `tux_framework_machines`).
2. **Mantener actualizado el índice** en el mismo cambio ante cualquier alta, baja, movimiento o renombrado de módulo, símbolo público, capa, suite, comando o funcionalidad. Un cambio que modifica la arquitectura sin reindexar el MCP se considera incompleto y no debe cerrarse.
3. **Cumplir el checklist de máximo aprovechamiento** de este documento (§3): portabilidad Linux/macOS × todas las arquitecturas soportadas, máximo rendimiento, resiliencia absoluta, tiempo real determinista cuando se requiera, reutilización total y verificación/documentación en el mismo cambio.
4. Si un cambio afecta a funcionalidades o API, actualizar también los manuales, la especificación, `MODULARIZACION-tux-framework.md` y las guías correspondientes en el mismo cambio.

## Protocolo Obligatorio Antes de Implementar

Antes de escribir código para cualquier funcionalidad nueva se aplica este protocolo en orden y se deja constancia de la decisión (descripción del cambio y, si procede, `docs/MODULARIZACION-tux-framework.md`):

1. **Inventariar:** buscar en las tres raíces (`src/tux_framework`, `src/tux_framework_common`, `src/tux_framework_gpu`) si la capacidad ya existe (funciones, tablas, catálogos, constantes, ABI). Herramientas: `Grep`, `Glob` y lectura de los `BUILD.toml`/`__init__.mojo` de cada capa.
2. **Reutilizar:** si existe, usarla tal cual; no se crea una segunda versión.
3. **Adaptar/ampliar:** si existe parcialmente, extender la implementación existente (parámetro, método, variante en el catálogo) manteniendo compatibilidad.
4. **Crear solo si falta:** si no existe, crear en la capa que corresponda según la tabla de distribución; nunca duplicar en otra raíz.
5. **Verificar ausencia de duplicados:** revisar que no quede copia previa en otra capa; si aparece, eliminarla y consolidar en la canónica.
6. **Preparar la capacidad al máximo:** antes de implementar, identificar las funcionalidades del framework que deben usarse para **portabilidad total** (Linux/macOS × todas las ISA), **máximo rendimiento/optimización extrema**, **resiliencia absoluta**, **tiempo real determinista** (cuando se requiera) y reutilización; aplicar el checklist de `arquitectura-tux-framework.md` §3 y de la sección [Máximo Aprovechamiento del Framework](#máximo-aprovechamiento-del-framework-obligatorio).

Capacidades que **no** deben reimplementarse (ya existen en el framework):
- CRC: 112 variantes en `tux_framework/crc` (incluye CRC-32C y CRC-32/IEEE).
- Criptografía: `tux_framework/crypto` (AES-NI/VAES/AES-soft, GHASH, SHA, DRBG).
- Relleno/copia SIMD: `Buffer.fill` / `Buffer.copy_from`.
- Anillo SPSC y ABI SHM: `tux_framework/ipc/shm_channel`.
- Reloj calibrado, histograma y watchdog: `tux_framework/rt/fastclock`.
- FEC GF(2⁸)/Reed-Solomon: `tux_framework_common/integrity/fec`.
- Planificador asíncrono determinista y reactores: `tux_framework/exec/{reactor,executor,coro_ops}` (no crear bucles de eventos ni anillos paralelos).
- Despacho/coste/especialización/fusión SIMD: `tux_framework/dispatch/{table,cost,specialization,fusion,registry}`.
- Detección y capacidades: `tux_framework/sys/{cpuid,devicetree,hwcaps,topology,power,fs,datapath}` y `core/runtime`.
- Memoria de alto rendimiento: `tux_framework/memory/{pool,zerocopy}` + `tux_framework_common/memory/{buffer,arena}`.
- Concurrencia sin bloqueo: `tux_framework/exec/queue` (`MpmcQueue`/`SeqLock`/`SnapshotAB`), `Event` atómico, `Atomic`.
- Política/tiempo real: `tux_framework/rt/{policy,sched,fastclock}` y `tux_framework/exec/executor` (afinidad P-Core/NUMA, watchdog WCET, `constant_time`).
- Códec de tramas y CRC combinado: `tux_framework/wire/pdu_codec`.
- Sockets L2 crudos portables (Linux `AF_PACKET` / macOS `/dev/bpf*`): `tux_framework/net/raw_l2` (`RawL2Socket`, `send_at` con `SO_TXTIME`, `bpf_buf` perezoso solo macOS).
- Primitivas TDMA (`TokenBucket`, `TdmaCycle`): `tux_framework/rt/tdma`.
- Almacenamiento resiliente (WAL con CRC-32C y golden image atómica `tmp`+`fsync`+`rename`): `tux_framework/storage/resilience`.
- Broker de núcleos TuxCoreRT (`tuxcorertd` v0.4): `tux_framework/ipc/corert` (protocolo POD de 704 B + `CorertClient` UDS) y `tux_framework/rt/corert` (`CorertSession`: lease de núcleo aislado, topología SMT y afinidad/RT de tux-framework).

## Distribución de Componentes y Capas

El framework tiene tres raíces con dependencias acíclicas:

| Componente | Carpeta | `-I` | Contenido | Dependencias permitidas |
|---|---|---|---|---|
| Nativo Mojo | `src/tux_framework/` | `-I src` | HAL, detección, CRC, crypto, IPC, L2 crudo (`net`), RT/TDMA, almacenamiento (`storage`), wire, exec, dispatch, plugins, backend, GPU nativo | `tux_framework_common` |
| Común runtime-agnóstico | `src/tux_framework_common/` | `-I src/tux_framework_common` | `contracts`, `memory`, `integrity` | ninguna (Mojo puro, sin MAX) |
| MAX/GPU/inferencia | `src/tux_framework_gpu/` | `-I src/tux_framework_gpu` | `runtime`, `kernels`, `operators`, `inference`, `facade` | `max.*` y `tux_framework_common` |

Reglas de reparto:

- **Común (`tux_framework_common`):** tipos de dominio/contratos/errores (`contracts`), memoria (`memory`), integridad/FEC (`integrity`); todo lo que deba funcionar igual en Mojo puro y en MAX.
- **Nativo (`tux-framework`):** detección de hardware (`sys`), algoritmos y motores (`crc`, `crypto`), ejecución/despacho (`exec`, `dispatch`, `memory/pool`, `backend`), IPC, L2 crudo y almacenamiento (`ipc`, `net`, `storage`), tiempo real y TDMA (`rt`), códec de tramas (`wire`), plugins (`plugin`) y fachada Tier 0 (`api/hal.mojo`). Si solo depende del runtime de Mojo, va aquí.
- **Inferencia (`tux_framework_gpu`):** todo lo que use `max.*` o inferencia GPU (`kernels`, `operators`, `inference`, `runtime`, `facade`).
- `tux_framework_gpu` **no** importa `tux-framework`; `tux-framework`/`tux_framework_common` **no** importan `max.*`.
- Separar por **tipo de componente → funcionalidad → nivel de abstracción**, reutilizando las capas existentes (`sys`, `memory`, `exec`, `ipc`, `rt`, `wire`, `crc`, `crypto`, `dispatch`, `backend`, `plugin`...). Solo crear una capa nueva si la funcionalidad no encaja semánticamente en ninguna.
- Cada componente expone su API en `__init__.mojo` (solo re-exports) y declara sus módulos en `BUILD.toml`; la fachada Tier 0 no expone tipos de MAX.

## Buenas Prácticas de Framework

- **Interfaces estables y versionadas:** todo cambio de ABI/constantes se versiona (`tux_framework_ABI_VERSION`, `SHM_ABI_VERSION`) y conserva los valores existentes; ampliar con nuevos símbolos/métodos sin romper a los consumidores.
- **Sin duplicación ni copias divergentes:** una capacidad, una implementación canónica; el resto la reutiliza o la envuelve.
- **Sin dependencias circulares ni acoplamiento entre capas:** respetar el grafo de componentes y no filtrar detalles internos por la fachada.
- **Degradación segura:** si una capacidad opcional no está disponible (ISA/SIMD/hardware/OS), la ruta portable produce el mismo resultado bit a bit; nunca `abort` fuera de invariantes rotas.
- **Portabilidad Linux/macOS:** todo lo nuevo debe compilar y las pruebas deben ramificar/degradar con `CompilationTarget` u `io_os_*` sin romper en el otro SO.
- **Pruebas y documentación en el mismo cambio:** toda funcionalidad nueva o adaptada añade/actualiza pruebas (unit, KAT, integración, tiempo constante cuando aplique) y documentación (`docs/`, manuales, `BUILD.toml`, trazabilidad). Si proviene de otro proyecto, documentar en `docs/MODULARIZACION-tux-framework.md` qué se mantuvo del framework y qué es nuevo.
- **Determinismo y rendimiento:** no introducir asignación en caliente ni ramas de ISA en código de usuario; documentar el efecto en alineación (64 B) y WCET.
- **Compilación selectiva y `-O3`:** toda compilación del framework (`scripts/*.sh`, `tools/bench/run_matrix.py`, CI) fija `-O3` explícito (nivel 3). Mojo 1.3 elabora en programa completo y solo emite el código alcanzable desde `main`; no se introduce código con efectos de importación que arrastre subsistemas no usados, y `tools/ci/check_selective_compile.py` verifica ese invariante en `pixi run check`.
- **Máximo aprovechamiento obligatorio:** toda funcionalidad debe aplicar el checklist de [Máximo Aprovechamiento del Framework](#máximo-aprovechamiento-del-framework-obligatorio) y `arquitectura-tux-framework.md` §3 (Linux/macOS × todas las ISA, rendimiento extremo, resiliencia absoluta, RT determinista cuando se requiera, reutilización total).

## Alcance Multiplataforma y Multiarquitectura (Obligatorio)

**Toda funcionalidad nueva o modificada de tux-framework debe ser para Linux y macOS y usar todas las arquitecturas soportadas por el framework.**

- **Sistemas operativos obligatorios: Linux y macOS.** Ningún módulo, función o sonda puede depender de un único SO sin ruta/degradación para el otro. Las rutas específicas de SO se aíslan con `CompilationTarget.is_linux()`/`is_macos()` (o `io_os_*`) y un fallback portable equitativo.
- **Arquitecturas soportadas por tux-framework: x86_64, ARM64 (Linux y Apple Silicon), RISC-V 64 y LoongArch64.** Las demás ISA existentes en el framework (`x86`, `aarch64`, `riscv64`, `loongarch64` y la ruta GPU/MAX `nvidia`, `amd`, `apple`) deben mantenerse compilables; los intrínsecos y constantes dependientes de ISA se seleccionan en tiempo de compilación (`comptime if CompilationTarget.is_*()`), nunca con ramas de ISA en caliente.
- **Degradación segura en toda ISA/SO:** si un intrínseco o syscall no existe (p. ej. `io_uring`→`epoll`→`busy`, `kqueue`→`busy`, `pin_to_cpu`/`mlockall` en macOS, `pause`→`hint`→`readercyclecounter`), la ruta genérica produce el mismo resultado lógico sin `abort`.
- **Verificación obligatoria:** `pixi run check`, `pixi run test`, `pixi run test-modes` en verde, pruebas con guardas `comptime if CompilationTarget.is_macos()`/`is_linux()`/`is_x86()`/`is_arm()`/`is_riscv()`, y comprobación de emisión de IR cruzada con `mojo build --emit llvm --target-triple {aarch64-unknown-linux-gnu,arm64-apple-macos14,riscv64-unknown-linux-gnu}` (el enlazador cruzado no está instalado; `loongarch64-unknown-linux-gnu` no está soportado por este toolchain y su ruta usa el fallback portable `readcyclecounter`).
- **Documentación:** toda funcionalidad debe indicar sus rutas Linux/macOS y por arquitectura en el manual y en `arquitectura-tux-framework.md`.

## Máximo Aprovechamiento del Framework (Obligatorio)

**Toda alta, actualización, corrección o refactorización de funcionalidad debe explotar toda la potencia de tux-framework** y diseñarse para **Linux y macOS** y **todas las arquitecturas soportadas** (`x86_64`, `ARM64` Linux/Apple Silicon, `RISC-V 64`, `LoongArch64`; GPU MAX `nvidia`/`amd`/`apple`). Una implementación que reimplemente capacidades existentes, omita un SO/ISA soportado o renuncie a las rutas aceleradas, seguras o deterministas del framework se considera **incompleta y no debe cerrarse**. El checklist operativo por puntos está en `arquitectura-tux-framework.md` §3; resumen vinculante:

- **Portabilidad total (obligatorio):**
  - Aislar rutas por SO con `comptime if CompilationTarget.is_linux()`/`is_macos()` (o `io_os_*`) y ofrecer **fallback portable equivalente** (`io_uring`→`epoll`→`busy`, `kqueue`→`busy`, `pin_to_cpu`/`mlock_all`/QoS en macOS).
  - Aislar rutas por ISA con `comptime if CompilationTarget.is_x86()`/`is_arm()`/`is_riscv()`, siempre en compilación, nunca en caliente.
  - Verificar emisión de IR cruzada (`mojo build --emit llvm --target-triple {aarch64-unknown-linux-gnu,arm64-apple-macos14,riscv64-unknown-linux-gnu}`; LoongArch64 vía fallback `readcyclecounter`) y pruebas con guardas por SO/ISA.
- **Máximo rendimiento / optimización extrema:**
  - Reutilizar la ruta acelerada canónica (CRC/crypto HW, SIMD/KSC, `DispatchTable` congelada + `CostModel`, zero-copy, `BufferPool`, `MpmcQueue`, GF AVX2) y especializar por ancho SIMD; fusionar operaciones y paralelizar cuando aplique.
  - **Cero asignación dinámica** (`Array[T, N]`, `ArenaAllocator`, sin `List` en caliente), alineación 64 B (128 B Apple Silicon) verificada con `size_of`, intrínsecos LLVM/SIMD explícitos, dispatch O(1) y ausencia de copias/staging evitables.
  - **Medir con benchmark** (`tests/benchmark/bench_*.mojo`) y documentar cifras (ns/op, bytes/ciclo, p50/p99) y presupuestos WCET.
- **Resiliencia absoluta:**
  - `HalError`/`HalErrorKind` tipado en toda frontera y `TaskResult` en el planificador; **nunca `abort`** salvo invariante rota.
  - Escalera de degradación documentada y probada (HW→software, SO→portable, reactor→`epoll`/`busy`, ISA→genérica) con resultado equivalente; cuarentena (`Runtime.quarantine_device`), watchdog/WCET e integridad (CRC/FEC/KAT/`crypto_self_test`).
  - Concurrencia con `Atomic` (`acquire`/`release`), `Event` atómico, `MpmcQueue`/`SeqLock`; secretos y tags en tiempo constante; sin estado global mutable sin protección.
- **Tiempo real determinista (cuando se requiera):**
  - Política `rt/policy` (`detect_kernel_rt`, `plan_cores`, `RtMode`, `RtClass`, `bind_rt`/`bind_current`, `hard` solo con `PREEMPT_RT`+plan+FIFO+afinidad+`mlockall`; degrada a `soft` con `degraded=True`).
  - Planificador `HalExecutor` (prioridad realtime, watchdog WCET, `constant_time`, afinidad P-Core con `HYBRID_CORES`+`pin_to_cpu`, NUMA) y esperas por `exec/reactor` (`read_hw_cycles`, `cpu_relax`, 3 etapas); corrutinas solo por fachadas estables (`await_event`/`await_join`/`await_race`/`run_await_*`), nunca bucles propios.
  - Medición con `rt/fastclock` (`TscClock`, `LatencyHistogram`, `Watchdog`) y prueba de jitter `p99−p50 < 1 %` en `tests/constant_time/`.
- **Reutilización y cierre:**
  - Inventario en las tres raíces (protocolo anterior), cero duplicación, `enum` en dominios cerrados y cumplimiento de [Reglas de Código Mojo 1.3](#reglas-de-código-mojo-13).
  - Pruebas (`unit`, `kat`, `integration`, `constant_time`, `arch`, `benchmark`) y documentación (`arquitectura-tux-framework.md`, manuales, especificación, `MODULARIZACION-tux-framework.md`, `docs/guides/*`, `BUILD.toml`, `__init__.mojo`) en el mismo cambio; `pixi run check`, `pixi run test` (69 suites; 2 live DB con servidor externo) y `pixi run test-modes` en verde (más `build`/`sdk` si toca C/ABI/ejemplos).
  - Indicar en cada cambio las rutas Linux/macOS y por arquitectura, sus fallbacks y el efecto en determinismo, alineación y WCET.

---

## Tiempo Real Duro y Blando (`tux_framework.rt`)

Todo el soporte de tiempo real vive en `src/tux_framework/rt/` (componente nativo `tux-framework`) y separa **política** (`policy.mojo`: detección del kernel, plan de núcleos, prioridades y modo efectivo) de **mecanismo** (`sched.mojo`, `fastclock.mojo`, `sys/power.mojo`, `sys/tuning.mojo`).

- **Tiempo real duro (`RtMode.hard`):** solo en Linux con kernel RT (`PREEMPT_RT` o nivel pleno) y plan con núcleos RT reservados. Exige `SCHED_FIFO`, afinidad al núcleo RT y `mlockall`; si cualquiera falla (p. ej. sin privilegios) `bind_current`/`bind_rt` degradan a `RtMode.soft` con `degraded=True`. Nunca declarar `hard` sin soporte real del kernel.
- **Tiempo real blando (`RtMode.soft`):** disponible en Linux estándar y macOS. En Linux aplica best-effort `SCHED_FIFO`, afinidad y bloqueo de memoria opcional; en macOS solicita QoS `USER_INTERACTIVE` y no usa afinidad ni `mlockall` (no disponibles). El seguimiento de latencias se compone con `TscClock`, `LatencyHistogram` y `Watchdog`.
- **Política de núcleos y prioridades:** `plan_cores` reserva núcleos RT si N ≥ 3 (y un núcleo dedicado al ciclo de control si N ≥ 5), respeta `isolcpus`/núcleos aislados del kernel y nunca asigna CPU 0 a RT. `RtClass` asigna prioridades POSIX 1..99 y solo `control_cycle` exige núcleo dedicado.
- **Reutilización obligatoria (no duplicar):** usar `sys.power` (`kernel_probe`, `kernel_supported`, `parse_kernel_version`, `KERNEL_MIN_MAJOR`), `sys.fs` (`read_text_or_empty`), `rt.sched` (`online_cpus`, `isolated_cpus`, `parse_cpu_list`, `CpuList`, `set_fifo_current`) y `rt.fastclock` (`TscClock`, `LatencyHistogram`, `Watchdog`, `mlock_all`, `pin_to_cpu`, `pin_to_cpus`). No duplicar parsers de versión/CPU ni wrappers FFI.
- **Genérico y sin acoplamiento:** prohibido nombrar consumidores (`tuxrt`, `tuxrtd`, `libtuxwarp`, `EtherCAT`, `EtherTux`, `FIELDBUS`) en `src/` y `tests/`. El broker genérico TuxCoreRT v0.1 vive en `tux_framework/ipc/corert` (protocolo/cliente) y `tux_framework/rt/corert` (sesión de núcleo aislado); otros brokers/leases específicos de un consumidor pertenecen al proyecto consumidor (pueden usar `ipc/uds_client`).
- **Broker de núcleos TuxCoreRT (`tux_framework/ipc/corert` + `tux_framework/rt/corert`):** `CorertClient`/`CorertMsg` implementan el POD de 704 B (v0.4, magic `0x54585244`, sockets `/run/tuxcorertd.sock`, `/var/run`, `/tmp`) y `CorertSession` adquiere el lease aislado (`ACQUIRE` auto o CPU explícita con `COREINFO` SMT), fija afinidad con `pin_to_cpus` si se usan todos los hilos reales y aplica `bind_rt` de tux-framework; degrada al plan local sin broker y libera con `RELEASE` en `close()`. La app name es un parámetro del consumidor (el framework no fija nombres de proyecto).
- **Sin asignación dinámica** en la ruta de política: `CpuList`/`CorePlan` usan `Array[UInt32, MAX_CPU_IDS]` fijos; `bind_*` nunca lanza (degradación segura). En macOS `pin_to_cpu`/`pin_to_cpus` lanzan `not_supported` y `mlock_all` devuelve -1.
- **Pruebas obligatorias:** `parse_kernel_rt` (textos Linux/macOS), `plan_cores`, `effective_mode` y prioridades con casos deterministas; sonda real `detect_kernel_rt` sin efectos laterales; degradación duro→blando verificada.

## Sockets L2 Crudos, TDMA y Almacenamiento Resiliente (`tux_framework.net` / `rt` / `storage`)

Capacidades genéricas promovidas al framework (sin nombres ni protocolos de consumidor):

- **`net/raw_l2.mojo` (`RawL2Socket`, `RawL2Backend`, `bpf_next_record`, `interface_mac`, `link_bps`, `raw_l2_available`):** Ethernet de capa 2 crudo portable. Linux `AF_PACKET`/`SOCK_RAW` con `sockaddr_ll`, promiscuo/multicast, `PACKET_QDISC_BYPASS`, `SO_RCVBUF`, `SO_PRIORITY` y `SO_TXTIME` (`send_at` degrada a envío inmediato si el kernel no lo admite). macOS `/dev/bpf*` vía `openat` (evita conflicto de firma FFI de `open`), `BIOCSBLEN`/`BIOCSETIF`/`BIOCGDLT`/`BIOCGBLEN`/`BIOCIMMEDIATE`/`BIOCSHDRCMPLT`/`BIOCPROMISC` y filtro BPF de EtherType. `recv` usa `poll(2)` no bloqueante (comprobando `revents`) acotado con reloj monótono. **Memoria:** `bpf_buf` es `List[UInt8]` perezosa, se asigna solo al abrir BPF en macOS; en Linux `RawL2Socket` ocupa 64 B (antes 32 KiB embebidos por socket), mínimo para SBC. Sin asignación dinámica en caliente; rutas por SO con `comptime if` y fallback `HalError` tipado.
- **`rt/tdma.mojo`:** `TokenBucket` (`create`, `create_by_rate`, `refill` con aritmética `UInt128`, `try_consume`, `available`, `occupancy_percent`, `reset`) y `TdmaCycle` (`set_windows`, `phase_ns` sin división, `window_at`, `window_remaining_ns`, `MAX_TDMA_WINDOWS=4`). Fundamentales para planificadores time-triggered; portables a todas las ISA sin FPU ni asignación en caliente.
- **`storage/resilience.mojo`:** `record_crc` (CRC-32C de `seq_le8 || payload` sobre `tux_framework/crc`), `WalWriter`/`wal_replay_count` (registro `[u32 len][u32 crc][u64 seq]`, `fsync` por lotes, replay tras truncado) y `golden_save`/`golden_load`/`golden_crc` (`tmp`+`fsync`+`rename`, trailer `[u32 len][u32 crc]`); banderas de `open` seleccionadas en compilación para Linux/macOS.
- **Pruebas y verificación:** `tests/unit/test_raw_l2.mojo`, `tests/unit/test_tdma.mojo` y `tests/unit/test_storage_resilience.mojo`; cross-compile IR verificado a `aarch64-unknown-linux-gnu`, `arm64-apple-macos14` y `riscv64-unknown-linux-gnu`. Cualquier ampliación debe mantener la API neutra, el layout/value compatibility y la documentación en `arquitectura-tux-framework.md` y manuales.

## Motor Asíncrono Determinista (`tux_framework.exec`)

El motor asíncrono de ultra baja latencia vive en `src/tux_framework/exec/` (componente nativo `tux-framework`):

- **`exec/reactor.mojo`:** intrínsecos ISA `read_hw_cycles()` (`llvm.readcyclecounter`: RDTSC x86, CNTVCT_EL0 ARM, RDCYCLE RISC-V) y `cpu_relax()` (`PAUSE` x86, `YIELD` ARM, `Zihintpause` RISC-V, `readcyclecounter` fallback). Reactor nativo: Linux `io_uring` (setup 425/enter 426, `IORING_SETUP_SQPOLL` opcional, `SQE`/`CQE` mapeados) con degradación automática a `epoll`+`eventfd`; macOS `kqueue` (`EVFILT_USER`); modo `busy` portable. `Reactor` expone `kind`, `describe()`, `notify()`, `park_ns()`, `poll_fd()`, `wait_flag()` (espera de 3 etapas con `SPIN_BUDGET_CYCLES=4000`, `PARK_SLICE_NS=50_000`).
- **`exec/executor.mojo`:** `trait Executor` y `HalExecutor` con `TaskRingBuffer` de 64 ranuras fijas alineadas (`@align(64)` Linux/ARM/RISC-V/LoongArch, `@align(128)` Apple Silicon; 4 KiB / 8 KiB), máscaras `active_mask`/`ready_mask`/`cancel_mask`/`rt_mask`, selección O(1) con `llvm.cttz.i64` (`first_set_bit`) y `llvm.ctpop.i64` (`popcount64`), watchdog WCET (`wcet_exceeded` en realtime, `timeout` en normal), cuarentena automática (`Runtime.quarantine_device`), modo `constant_time` (FIFO sin park), afinidad a P-Cores si `CapabilitySet.HYBRID_CORES` (`realtime_cpu_hint`) y localidad NUMA (`numa_node_hint`, `device_numa_node`). `replay_graph_exec` reproduce `CommandGraph` a través del anillo. Cero asignación dinámica en caliente.
- **`exec/coro_ops.mojo`:** únicas funciones `__async`/`__await` del framework. Primitivas `await_event_deterministic`, `await_join_array[N]`, `await_race_array[N]` con protocolo de 3 etapas (instantáneo, micro-spin, park), presupuesto en ciclos y cancelación cooperativa. **Restricciones del ABI de corrutinas de Mojo 1.3 (verificadas):** `__await` aplana errores a `Error`, y las funciones con `__await` solo admiten parámetros/locales escalares `Int`/`Bool` (sin structs/`Array`/`UInt64`/`Int32` ni variables mutables a través de la suspensión); por eso las primitivas usan tablas escalares (`event_word`, `event_words`), devuelven `Int` codificado y los runners `run_await_event`/`run_await_join`/`run_await_race` los decodifican a `AwaitOutcome`. Las fachadas estables `await_event`/`await_join`/`await_race` aceptan `Event`/`Array[Event, N]`/`MutPointer[Reactor]`, aplican el mismo protocolo y lanzan `HalError` tipado. Los runners `__async` y las fachadas son consumibles sin tocar `__await`.
- **`exec/stream.mojo`:** la ruta síncrona histórica permanece; `submit_graph_async`/`wait_graph_async` integran `CommandGraph` con `HalExecutor` y devuelven `Task[Int]`. `exec/event.mojo` admite evento inline y bandera atómica (`from_atomic_addr`, `Atomic.load[acquire]`/`store[release]`).
- **Compuerta CI:** `tools/ci/check_traceability.py` (210 rutas) escanea **solo código real** (ignora docstrings, cadenas y comentarios), bloquea los tokens inestables `__async`, `__await`, `Coroutine` **y los futuros tokens estables `async def`, `await`** fuera de `exec/executor.mojo` y `exec/coro_ops.mojo`, exige la marca `[FRONTERA DE MIGRACIÓN]` con todos los tokens de `coro_ops.mojo` en/tras ella, prohíbe sintaxis mixta inestable+estable y rechaza tokens en código de `executor.mojo`; `check_no_malloc.py` vela por 0 `malloc/free`.
- **Frontera de estabilidad y migración a Structured Async (obligatorio):**
  - Ninguna capa, firma pública, test ni ejemplo puede exponer `__async`, `__await`, `Coroutine`, ni (cuando lleguen) `async`/`await`; las fachadas estables son `HalExecutor`, `Executor`, `Event`, `Task[T]`, `Stream`, `CommandGraph` y `await_event`/`await_join`/`await_race`/`run_await_*`.
  - El único bloque de corrutinas del framework en código está en `src/tux_framework/exec/coro_ops.mojo` (marcado `[FRONTERA DE MIGRACIÓN]`); `exec/executor.mojo` sólo documenta y consume la API sin declarar tokens. Las primitivas internas usan además el contrato escalar (`event_word`/`event_words`, retorno `Int` codificado + `AwaitOutcome`) exigido por el ABI inestable de Mojo 1.3.
  - **Herramienta de migración (obligatoria para el cambio):** `python3 tools/ci/migrate_async_tokens.py --to-stable` (reversa `--to-unstable`, comprobación `--check --to-stable|--to-unstable`, simulación `--dry-run`, `--root <ruta>`). Reescribe `__async`→`async` y `__await`→`await` solo en código, respeta docstrings/cadenas/comentarios y el recorrido ida/vuelta está verificado sin cambios de API. El estado actual se valida con `--check --to-unstable`.
  - **Migración cuando `async`/`await` sean estables:** (1) `pixi run check` en verde y `python3 tools/ci/migrate_async_tokens.py --to-stable` y validar con `--check --to-stable`; (2) si el ABI estable lo permite, simplificar las primitivas para aceptar `Event`/`Array[Event, N]` y propagar `HalError` tipado, conservando sin cambios runners, fachadas y API pública; (3) actualizar `tools/ci/check_traceability.py` (patrones/allowlist de tokens) y toda la documentación en el mismo cambio; (4) volver a pasar `pixi run check`, `pixi run test` (69 suites), `pixi run test-modes`, cross-compile IR y `bench_async`.
  - **Contrato de regresión:** `tests/unit/test_executor.mojo`, `tests/unit/test_async.mojo`, `tests/constant_time/test_executor_jitter.mojo` y `tests/benchmark/bench_async.mojo` deben permanecer en verde tras la migración sin cambiar su API.
  - **Árbol:** `tools/ci/migrate_async_tokens.py` es parte de la trazabilidad obligatoria (incluido en `REQUIRED_PATHS`); toda migración de sintaxis debe conservar la frontera y esta regla actualizada.
- **Benchmark y suites:** `tests/benchmark/bench_async.mojo` mide submit (objetivo ≤ 15 ns/op; medido ~13 ns), resolución de bitset, huella 4/8 KiB y jitter; `tests/unit/test_executor.mojo` (reactor, anillo, bitsets, watchdog, cuarentena, `constant_time`, replay, `coro_ops`) y `tests/constant_time/test_executor_jitter.mojo` (jitter `p99−p50`).
- **Migración futura:** cuando Modular estabilice `async`/`await`, solo se cambia el bloque confinado de `coro_ops.mojo` (y la allowlist/patrones de `check_traceability.py`; `executor.mojo` solo si expusiera sintaxis de corrutina).

---

## Consulta del Grafo del Framework (reemplaza a las Skills)

En lugar de cargar skills individuales, consulta el índice del MCP `codebase-memory-mcp` (proyecto `tux-framework-src`) antes de crear, editar, depurar o revisar código `.mojo`:

- Usa `search_code(project="tux-framework-src", pattern="<símbolo>")` para localizar definiciones, módulos y referencias.
- Usa `get_graph_schema(project="tux-framework-src")` para ver etiquetas de nodo y tipos de arista disponibles.


## Regla de Optimización del MCP y Flujos de Trabajo

### Principio general
El servidor `codebase-memory-mcp` con índice `tux-framework-src` (4263 nodos, 15230 aristas) es la fuente autorizada para consultas al código del framework. **Siempre consulta el MCP antes de leer archivos** — esto ahorra tokens y garantiza que obtienes la información más actualizada y contextual.

### Patrón de consulta óperativo (5 pasos)

```python
# Paso 1: Verificar estado del índice
index_status(project="tux-framework-src")

# Paso 2: Buscar el símbolo
search_code(project="tux-framework-src", pattern="<símbolo>")

# Paso 3: Entender el grafo (opcional pero recomendado)
get_graph_schema(project="tux-framework-src")

# Paso 4: Obtener fragmento de código (si es necesario)
get_code_snippet(project="tux-framework-src", pattern="<fragmento>")

# Paso 5: Navegar relaciones (si es necesario)
query_graph(project="tux-framework-src", ...)
```

### Atajos por tarea frecuente

| Tarea | Comando MCP | Cuándo usarlo |
|------|-------------|---------------|
| **Buscar una definición** | `search_code(project="tux-framework-src", pattern="HalExecutor")` | Antes de cualquier modificación |
| **Ver esquema del grafo** | `get_graph_schema(project="tux-framework-src")` | Al empezar en un módulo nuevo |
| **Ver estructura de archivo** | `get_file_outline(project="tux-framework-src", path="src/tux_framework/sys/fswatcher.mojo")` | Para entender el layout antes de leer |
| **Ver fragmento concreto** | `get_code_snippet(project="tux-framework-src", pattern="fun main")` | Para ver una función específica sin leer todo |
| **Rastrear dependencias** | `trace_path(project="tux-framework-src", from="moduleA", to="moduleB")` | Para entender relaciones de inclusión |
| **Comparar cambios** | `compare_graphs(project="tux-framework-src")` | Tras refactorizaciones mayores |

### Anti-patrones que evitar

1. ❌ **Leer archivos completos sin consultar el MCP primero** — el índice tiene el contexto completo
2. ❌ **Buscar en todos los módulos simultáneamente** — limita a uno relevante (`tux_framework`, `tux_framework_common`, etc.)
3. ❌ **Ignorar `index_status`** — el índice puede estar desactualizado tras cambios recientes
4. ❌ **Usar `search_code` con patrones demasiado amplios** — sé específico para reducir resultados
5. ❌ **Consultar MCP para sintaxis básica de Mojo** — usa la sección "Reglas de Código Mojo 1.3" en su lugar

### Integración con otras secciones del documento

- **Antes de modificar código** (sect. "Protocolo Obligatorio Antes de Implementar"): siempre inicia con `search_code(project="tux-framework-src", pattern="...")`
- **Al consultar distribución de componentes** (sect. "Distribución de Componentes y Capas"): usa la "Guía de Consulta por Módulo" para identificar la capa correcta
- **Para checks CI** (sect. "Compuertas obligatorias"): las referencias a `check_traceability.py` y `check_no_malloc.py` validan lo que el MCP indexa
- **Para dudas de API**: consulta `modular-mcp` (documentación `mojolang.org`) para `std.*`; usa `codebase-memory-mcp` para el código del framework

---
- Usa `get_code_snippet(project="tux-framework-src")` para obtener fragmentos de código existentes.
- Usa `get_file_outline(project="tux-framework-src")` para ver la estructura de un archivo.

Para archivos `.c`/`.h`: aplica estrictamente la sección [Reglas C23](#reglas-c23) de este documento. No generes una sola línea de C sin verificar que compila limpia con las banderas de esa sección.

## Toolchain y Comandos Permitidos

El proyecto se ejecuta con el entorno Pixi del workspace (nunca dependas de `mojo` global):

```bash
pixi run mojo --version        # Mojo 1.3.0
pixi run max --version         # MAX 26.8.0
pixi run test                  # ./scripts/run-tests.sh (69 suites; 2 live DB gated)
pixi run test-modes            # ./scripts/run-modes.sh (Mojo puro / común / MAX)
pixi run check                 # compuertas CI + C23
pixi run build                 # ejemplos + driver C del plugin
pixi run sdk                   # empaqueta sdk/ (requiere build)
pixi run bench                 # matriz de benchmarks
pixi run format                # mojo format sobre fuentes tux-framework
pixi run mojo run -I src/tux_framework_common -I src/tux_framework_gpu -I src -I . archivo.mojo
```

- **No existe** `mojo test`, `mojo check` ni `mojo fmt` en Mojo 1.3. Los tests se ejecutan con `mojo run` sobre `TestSuite`; el formateador es `mojo format`.
- Los imports usan `-I src` (para `tux-framework.*`), `-I src/tux_framework_common` (para `contracts`, `memory`, `integrity`), `-I src/tux_framework_gpu` (para `runtime`, `kernels`, `operators`, `inference`, `facade`) y `-I .` para plugins/tests (`from plugins...`). Un proyecto que no use inferencia solo necesita `src/tux_framework_common` y `src/tux_framework`; uno con inferencia añade `src/tux_framework_gpu`.
- Los servidores MCP del proyecto están declarados en `.trae/mcp.json`; ver [Servidores MCP](#servidores-mcp-traemcpjson) para transporte, herramientas y criterios de uso.
- Nunca uses rutas absolutas de máquina en imports ni en código del framework.

### Servidores MCP (`.trae/mcp.json`)

Los tres servidores MCP declarados en `.trae/mcp.json` son la vía preferente para ejecutar, consultar y descubrir; se invocan como `mojo-project`, `modular-mcp` y `mojo-shelf` (identificadores de servidor en `run_mcp`: `mcp_project_mojo`, `mcp_Modular_MCP`, `mcp_Mojo_shelf`).

| Servidor | Transporte | Uso principal | Herramientas |
|---|---|---|---|
| `mojo-project` | stdio: `.trae/start_mojo_mcp.sh` → `.trae/mcp/mojo_server.py` | Entorno local de tux-framework: toolchain, tareas Pixi, tests, compuertas CI, compilación/ejecución Mojo y utilidades de archivos | `workspace_info`, `env_check`, `mojo_version`, `pixi_tasks`, `run_task`, `run_command`, `mojo_run`, `mojo_build`, `mojo_fmt`, `run_tests`, `run_checks`, `read_file`, `write_file`, `list_dir`, `search_text` |
| `modular-mcp` | HTTP `https://mojo-mcp.modular.com/mcp/` | Consulta de la documentación oficial de Mojo/`std` (`mojolang.org`) antes de usar APIs no verificadas | `docs_search`, `docs_list`, `docs_get`, `docs_get_api`, `docs_xrefs`, `docs_check_imports`, `docs_examples`, `docs_changelog`, `docs_meta` |
| `mojo-shelf` | HTTP `https://mojoshelf.org/mcp` | Descubrir, inspeccionar y obtener ejemplos de tins (bibliotecas Mojo) del registro mojo-shelf (solo lectura, anónimo) | `search_tins`, `tin_info`, `usage_example` |
| `codebase-memory-mcp` | stdio: `.trae/start_mojo_mcp.sh` (servidor local indexado) | Consultar el grafo de código del framework indexado por el MCP (`tux-framework-src`): buscar símbolos, navegar nodos/aristas, obtener esquemas de grafo y verificar estado del índice | `list_projects`, `index_status`, `index_repository`, `search_code`, `get_graph_schema`, `get_code_snippet`, `get_file_outline`, `trace_path`, `query_graph`, `search_graph`, `compare_graphs`, `check_index_coverage`, `detect_changes`, `get_architecture`, `manage_adr`, `ingest_traces` |

- **Ejecución local y validación (`mojo-project`):** usar sus herramientas (`run_checks` para compuertas CI + C23, `run_tests` para suites por categoría, `mojo_run`/`mojo_build`/`mojo_fmt`, `run_task`/`run_command`, `workspace_info`/`env_check`) en lugar de invocar un `mojo` global. `mojo-project` configura `MODULAR_HOME`/`PATH` del entorno Pixi (evita `unable to locate module 'std'`) y usa por defecto los cuatro include paths del perfil (`src/tux_framework_common`, `src/tux_framework_gpu`, `src`, `.`), igual que `scripts/run-tests.sh`; `run_tests` cubre las 69 suites (incluida `performance`), compila con `-O3`, aplica el arranque AOT de `test_phase3_engine` y `-Dtux_framework_TELEMETRY=true` en `test_telemetry`, y acepta `includes` para sobrescribir. Los timeouts/límites vienen de `.trae/mcp.json` (`RUN_MCP_TIMEOUT_MS=900000`, `MOJO_MCP_TIMEOUT=900`, `MOJO_MCP_LONG_TIMEOUT=3600`, `MOJO_MCP_MAX_OUTPUT=65536`, `MOJO_MCP_LOG_LEVEL=info`).
- **APIs de Mojo/`std` (`modular-mcp`):** consultar `docs_search`/`docs_get_api`/`docs_check_imports`/`docs_changelog` antes de escribir rutas o firmas no verificadas; `out_of_scope` en `docs_check_imports` indica `max.*` (fuera del corpus de `std`), no un símbolo inexistente.
- **Dependencias y tins (`mojo-shelf`):** usar `search_tins`/`tin_info`/`usage_example` para descubrir y decidir antes de añadir dependencias; la instalación se hace con `shelf add`/`pixi shelf update` según la skill `mojo-shelf-consume`.
- **Consulta del grafo del framework (`codebase-memory-mcp`):** el índice `tux-framework-src` cubre solo la carpeta `src/` del workspace. Usar `search_code(project="tux-framework-src", pattern="<símbolo>")` para localizar definiciones, `get_graph_schema(project="tux-framework-src")` para ver etiquetas de nodo y tipos de arista, y `index_status(project="tux-framework-src")` para verificar que el índice está listo antes de consultar.
- **Veracidad:** las validaciones (tests, checks, benchmarks, compilación) se reportan con la salida real de `mojo-project` o de los comandos Pixi/scripts; nunca se simulan resultados.

## Restricciones Innegociables

1. **Cero asignación dinámica en rutas de runtime.**
   - Mojo: prohibido `malloc`/`free` y asignaciones implícitas en `discover()`/`resolve()`/ejecución. Usa `Array[T, N]` de tamaño fijo y `ArenaAllocator` (con `alloc(Layout[...])` solo en su construcción y `dealloc` en `__deinit__`).
   - C: prohibido `malloc`, `calloc`, `realloc`, `free`, `aligned_alloc`, `posix_memalign` en drivers, hooks y templates. CI lo verifica con `tools/ci/check_no_malloc.py`.
2. **Cero advertencias en C.** Todo `.c`/`.h` debe compilar limpio con `-std=c23 -Wall -Wextra -Werror -Wpedantic`. El driver de ejemplo se valida además con `-fsyntax-only -I sdk/include`.
3. **Determinismo, alineación y WCET explícitos.** Todo cambio debe indicar en su descripción si afecta al determinismo, a la alineación de caché (objetivo: 64 B en descriptores/buffers) o al peor tiempo de ejecución. El dispatch se congela en `Runtime.discover()`; no se añaden consultas al sistema ni ramas de ISA en el camino caliente.
4. **Dispatch determinista.** `DispatchTable` solo se usa tras `freeze()`. `_build_table()` es el único lugar donde se añaden slots. No se introduce dispatch dinámico por cadena ni por variable de entorno en runtime.
5. **Errores tipados.** Toda falla de frontera lanza `HalError` con `HalErrorKind` adecuado. Los adaptadores de backend degradan devolviendo `False` o lanzando `HalError`; nunca `abort` salvo invariante rota (`resolve` sin congelar).
6. **Reglas C23.** Usa `<stdbool.h>`, `<stddef.h>`, `<stdint.h>`, tipos de ancho fijo (`uint32_t`, `size_t`), `bool` y `NULL`; `#include` con rutas relativas al include root; sin `malloc`/`free`; devolver códigos de error; sin estado global mutable en la vtable.

## Estructura de Directorios (Anexo D de la especificación)

```text
tux-framework/
├── src/tux_framework/                 # Componente nativo Mojo (-I src)
│   ├── core/                   # runtime, telemetry
│   ├── sys/                    # cpuid, devicetree, fs, hwcaps, power, topology, datapath
│   ├── memory/                 # pool, zerocopy (Buffer/Arena viven en tux_framework_common)
│   ├── exec/                   # stream, event, task, graph, queue (MpmcQueue/SeqLock/SnapshotAB), reactor, executor, coro_ops
│   ├── dispatch/               # table, cost, specialization, registry, fusion
│   ├── plugin/                 # driver_abi, hooks, loader
│   ├── backend/                # cpu_simd, plugin_bridge
│   ├── crc/                    # params, engine, software, hw, clmul, catalog (112 variantes)
│   ├── crypto/                 # params, aes_soft, aes_hw, ghash, sha, drbg, engine
│   ├── ipc/                    # shm_channel (ABI 0x000230), uds_client (SCM_RIGHTS)
│   ├── net/                    # raw_l2 (AF_PACKET Linux / BPF macOS; bpf_buf perezoso)
│   ├── storage/                # resilience (WAL con CRC-32C, golden image atómica)
│   ├── rt/                     # fastclock, sched (FIFO/CPUs), policy (RT duro/blando y plan de núcleos), tdma (TokenBucket/TdmaCycle)
│   ├── wire/                   # pdu_codec (PDU LE + CRC)
│   ├── gpu/                    # driver, hw, init, kernels (GPU nativo sin MAX)
│   ├── api/                    # hal.mojo (fachada Tier 0)
│   └── BUILD.toml
├── src/tux_framework_common/          # Componente común runtime-agnóstico (-I src/tux_framework_common)
│   ├── contracts/              # domain, errors, capabilities, config, tensor, gpu_iface, logging, placement
│   ├── memory/                 # arena, buffer
│   ├── integrity/              # fec (gf256, reed_solomon)
│   └── BUILD.toml
├── src/tux_framework_gpu/             # Componente MAX/GPU/inferencia (-I src/tux_framework_gpu)
│   ├── runtime/                # session, calibrate, state
│   ├── kernels/                # generic, arch/{nvidia,amd,apple}
│   ├── operators/              # general, plan, buffer
│   ├── inference/              # engine
│   ├── facade/                 # api, __init__
│   └── BUILD.toml
├── plugins/<nombre>/           # Plugin autocontenido
│   ├── plugin.toml             # name, abi_version, kind, backend, wcet_ns
│   ├── targets.mojo            # constantes de destino
│   ├── hooks.mojo              # struct que implementa PluginHooks
│   ├── csrc/*.c                # driver C23 (vtable tux-frameworkDriverVTable)
│   └── CMakeLists.txt
├── tests/                      # kat, unit, integration, constant_time, conformance, arch, fixtures
├── docs/                       # especificación, manual, guides/, diagrams/*.mmd
├── examples/                   # ejemplos ejecutables (solo API pública)
├── scripts/                    # run-tests.sh, build-release.sh, package-sdk.sh
├── tools/                      # wcet/, crcgen/, bench/, ci/ (incluye ci/migrate_async_tokens.py)
├── sdk/                        # SOLO artefactos: include/<pkg>/*.h, lib/, share/cmake, README.md, package.json
├── build/ y dist/              # artefactos, no versionados
└── pixi.toml
```

Reglas de ubicación:

1. **Módulo Mojo nuevo:** decidir primero el componente (`tux_framework_common` si es runtime-agnóstico, `tux-framework` si depende del runtime nativo, `tux_framework_gpu` si usa `max.*`/inferencia) según la sección [Distribución de Componentes y Capas](#distribución-de-componentes-y-capas), y ubicarlo en `<componente>/<capa>/<nombre>.mojo` en `snake_case`. Si no encaja en una capa existente, crear una capa nueva descriptiva. `__init__.mojo` solo re-exporta.
2. **Plugin nuevo:** `plugins/<nombre>/` con las cuatro piezas (`plugin.toml`, `targets.mojo`, `hooks.mojo`, `csrc/`); prohibido modificar el núcleo para añadir hardware.
3. **C nuevo:** drivers y helpers de plugin en `plugins/<nombre>/csrc/`; plantillas de generador en `tools/<herramienta>/templates/`. No se aceptan `.c` dispersos en la raíz.
4. **Cabeceras C nuevas:** interfaces de ABI en `sdk/include/<paquete>/`; cabeceras de herramientas C heredadas junto a su test en `tests/` o `plugins/*/csrc/`.
5. **Test nuevo:** `tests/<tipo>/test_<módulo>.mojo`; datos en `tests/fixtures/`. Los tests C heredados (`tests/*.c`) pueden coexistir mientras no contradigan los contratos Mojo.
6. **Ejemplo nuevo:** `examples/<caso>.mojo`; debe compilar con `-I src` y usar solo la API pública (`tux_framework.api.hal` o re-exports de `tux-framework`).
7. **SDK:** generado por `scripts/package-sdk.sh` tras `scripts/build-release.sh`. CI rechaza `.mojo` y `.c` bajo `sdk/`; solo admite cabeceras, binarios, CMake, `package.json` y `README.md`.
8. **Diagramas:** cada `.mmd` fuente vive en `docs/diagrams/`; las guías en `docs/guides/`.

## Reglas de Código Mojo 1.3

### Sintaxis y semántica obligatorias

- `def` (nunca `fn`), `var` explícito, `comptime`, `comptime if/for/match`, `match` exhaustivo, `guard ... else`.
- **Preferir `enum` a constantes sueltas:** siempre que un conjunto de valores forme un dominio cerrado (modos, estados, niveles, clases, tipos de backend/acelerador, sistemas operativos...), modelarlo como `enum` compartido (`Equatable, ImplicitlyCopyable, Writable`) —en `tux_framework_common/contracts` si lo usan varias capas— en lugar de un grupo de constantes `comptime`/`UInt8` sueltas. Si un consumidor depende de valores numéricos, expón un método estable (p. ej. `code()`) o documenta el mapeo; las constantes sueltas se reservan para cotas o parámetros numéricos únicos.
- Punteros: `MutPointer[T, origin]` / `ImmPointer[T, origin]`; `@inline(.always)` / `@inline(.never)` (no `@always_inline`/`@noinline`).
- `Array[T, N]` de tamaño fijo (no `InlineArray`); `List[T]` solo para buffers temporales de tests/ejemplos, nunca en caliente.
- Closures con lista de captura explícita `{imm, mut, var}`; los punteros register-passable se capturan como `imm`.
- Structs: `@fieldwise_init`, `@align(64)` cuando aplique, `@implicit` solo con justificación, `@staticmethod` para factorías, `__deinit__(deinit self)` (no `__del__`).
- Traits: métodos requeridos con `...`; métodos con implementación usan cuerpo normal. Un struct que se pase/almacene por valor y se copie necesita `Copyable, Movable` (y `ImplicitlyCopyable` solo si todos sus campos lo son; `Array` no lo es — usar `^` o `.copy()`).
- Para parámetros de struct en campos/métodos usa `Self.T`; para convertir cadenas a enteros envuelve `Int(...)` en `try/except`; marca `raises` cualquier función que use `assert_*`, `Int(String)` o APIs que lanzan.
- Tipos de dominio cerrados (`enum`) conforman `Equatable, ImplicitlyCopyable, Writable`; los errores conforman `Copyable, Writable`.
- Los kernels GPU reciben `MutPointer`/`ImmPointer` y escalares `DevicePassable` (`Int32`, `Uint32`, `Float32`); usan `thread_idx`, `block_idx`, `block_dim` y `grid_dim`/`block_dim` como `Int` o tupla (no `Dim(...)`).

### Reglas de arquitectura

- **Detección una sola vez** en `Runtime.discover()`; las sondas leen fuentes reales (`/proc/cpuinfo`, Device Tree, `/dev/*`, `/sys/*`) y nunca simulan resultados.
- **Sin ramas de ISA en código de usuario**: la variabilidad se aísla en `sys/` (detección), `dispatch/specialization.mojo` (KSC) y `backend/` (adaptadores). El código de usuario usa capacidades y `DispatchTable`.
- **KSC**: la especialización por ancho SIMD se hace con `comptime match` + `vectorize`/closures; no añadas ramas por ancho en runtime.
- **Modelo de coste**: el umbral de offload lo calcula `CostModel.break_even_elements()` (default conservador `16384` si el staging no compensa), nunca una constante fija por operación.
- **Memoria**: `Buffer[dtype, space]` codifica el espacio de memoria en el tipo (`type-state`); `ArenaAllocator` es la única fuente de buffers en rutas de control y garantiza alineación de 64 B.
- **Plugins**: `tux_framework_ABI_VERSION` debe coincidir en `src/tux_framework/plugin/driver_abi.mojo`, `sdk/include/tux_framework/tux_framework_abi.h` y cada `plugins/*/plugin.toml`. CI lo verifica.
- **Fachadas**: Tier 0 en `api/hal.mojo`; Tier 1 con tipos explícitos; Tier 2 traits `Allocator`/`PluginHooks`. No expongas detalles internos en Tier 0.
- **Criptografía**: `sys/hwcaps` (detección extendida VAES/VPCLMUL/SHA-NI y predicados de compilación `-Dvaes=true`/`-Dsha_ni=true` + `--target-features`), `crypto/params` (tipos/`AesKey`/zeroización), `crypto/aes_soft` (S-box bitsliced sin tablas dependientes de secretos), `crypto/aes_hw` (compuertas `comptime`; AES-NI, VAES 256, ARM Crypto, Zkne/Zknd), `crypto/ghash` (CLMUL/PMULL o software), `crypto/sha` (SHA-256/384/512 y HMAC; SHA-NI en x86), `crypto/drbg` (CTR_DRBG AES-256 SP 800-90A con `/dev/urandom`), `crypto/engine` (`CryptoPlan`, modos ECB/CTR/CBC/GCM multibloque, comparación de tag en tiempo constante, `crypto_self_test`). La ruta hardware AES/VAES/SHA-NI se activa solo si el binario la compiló y `CapabilitySet.AES_HW`/`VAES`/`SHA_HW` está presente; nunca se añaden tablas indexadas por secretos ni ramas dependientes de clave en software. En SHA-NI x86 no se mezcla AVX-256 con SSE legacy (usar `PSHUFB` 128).

## Pruebas y Validación

- Toda suite Mojo usa `std.testing.TestSuite` con `TestSuite.discover_tests[__functions_in_module()]().run()` y funciones `test_*` marcadas `raises`.
- Categorías obligatorias: `tests/unit`, `tests/kat`, `tests/integration`, `tests/constant_time`, `tests/conformance`, `tests/arch`; benchmarks en `tests/benchmark`.
- **KAT obligatorio** por operación o backend nuevo (p. ej. CRC-32C: `"123456789" -> 0xE3069283`, `"" -> 0`). Si añades aceleración, añade comparativa contra la referencia CPU.
- **Tiempo constante**: toda operación criptográfica/CRC debe tener prueba en `tests/constant_time/`. Criterio estricto `p99 - p50 < 1 %` en entorno aislado con afinidad (`taskset -c 0`) y prioridad en tiempo real; en host compartido la prueba valida independencia del contenido por mínimo/mediana y reporta `p99`.
- **WCET y presupuesto**: `resolve` ≤ 5 µs/op (medido ~8 ns/op), sin asignaciones; documenta los presupuestos en `DispatchSlot.wcet_ns` y `KernelRegistry`.
- **Compuertas obligatorias antes de cerrar un cambio:**
  ```bash
  pixi run check          # check_no_malloc, check_abi_versions, check_traceability, check_selective_compile
  pixi run test           # 69 suites Mojo (incluye test_raw_l2, test_tdma, test_storage_resilience, test_power_tuning, test_corert y las suites DBBridge)
  pixi run test-modes     # 3 modos de consumo (Mojo puro / común / MAX)
  pixi run build && pixi run sdk   # si tocas C, ABI o ejemplos
  ```
- Para pruebas de sondas usa fixtures en `tests/fixtures/` (cpuinfo/compatible/plugin inválido); no dependas de hardware concreto salvo guardas `comptime if` o condicionales de disponibilidad.
- No debilites ni marques como omitidos tests para hacerlos pasar; corrige el contrato o el código.

## Trampas Conocidas de Mojo 1.3 (evitarlas en cambios)

| Error / síntoma | Regla práctica |
|---|---|
| `cannot be implicitly copied, ... ImplicitlyCopyable` | Transferir con `^` o `.copy()`; no añadir `ImplicitlyCopyable` si el struct tiene `Array`/`String` |
| `cannot materialize comptime value of type 'Array[...]'` | Recorrer tablas `comptime` con `comptime for` (ver `DT_RULES`) |
| `register passible value ... can not be captured by 'mut'` | Capturar punteros como `imm` en closures |
| `unqualified access to struct parameter 'T'` | Usar `Self.T` en campos y firmas |
| `trait method with a return type must not use 'pass'` | Usar `...` en métodos requeridos de traits |
| `cannot call function that may raise ...` | Añadir `raises` o `try/except` (incluye `Int(String)` y `assert_*`) |
| `Int and UInt do not conform to DevicePassable` | En kernels MAX usar `Int32`/`Uint32`/`Float32` |
| `List[T]` sin `.sort()` | Usar `Array` fijo u ordenación manual |
| Variable llamada `ref` | Renombrar (`expected`, `resultado`) |

<a id="reglas-c23"></a>
## Reglas C23 (Plugins, ABI y Herramientas Heredadas)

- Cabecera ABI canónica: `sdk/include/tux_framework/tux_framework_abi.h`; el driver de ejemplo debe incluir `"tux_framework/tux_framework_abi.h"` y no duplicar tipos.
- Compilación mínima exigida:
  ```bash
  cc -std=c23 -Wall -Wextra -Werror -Wpedantic \
     -I sdk/include -fsyntax-only plugins/example/csrc/driver_shim.c
  ```
- Sin asignación dinámica ni bloqueos en funciones de la vtable; errores devueltos como códigos `int`; `void` explícito en parámetros no usados.
- Los artefactos heredados del catálogo CRC (`tools/crcgen/`, `tests/kat/test_crc_kat.c`, etc.) se mantienen: si los modificas, conserva KATs y la validación de tiempo constante.

## Documentación y Trazabilidad

- `docs/ESPECIFICACION-FRAMEWORK-TUX-HETEROGENEO.md`: fuente de requisitos (Anexos A–D).
- `docs/MANUAL-DESARROLLO-tux-framework.md`: manual de programación; actualízalo con toda API pública nueva o cambio de flujo.
- `docs/guides/{multiarch,accelerators,plugins,crypto}.md`: guías operativas por dominio.
- `docs/diagrams/*.mmd`: fuentes Mermaid; no incrustes diagramas solo en el informe sin su `.mmd`.
- `tools/ci/check_traceability.py` exige las rutas, imports resueltos y ausencia de sintaxis obsoleta (`fn`, `UnsafePointer`, `@always_inline`, `@noinline`, `@parameter`, `__del__`, `InlineArray`).
- Para consultar el grafo de código (funciones, clases, módulos, dependencias) usa el servidor MCP `codebase-memory-mcp` con el índice `tux-framework-src` (`search_code`, `get_graph_schema`, `get_code_snippet`, `get_file_outline`, `trace_path`, `query_graph`).

## Guía de Consulta por Módulo

Para consultar el código del framework por módulo, usa el servidor MCP `codebase-memory-mcp` con el índice `tux-framework-src`. Los módulos disponibles son:

- `tux_framework`: componente nativo Mojo (HAL, detección, CRC, crypto, IPC, L2 crudo, RT/TDMA, almacenamiento, wire, exec, dispatch, plugins, backend, GPU nativo)
- `tux_framework_common`: componente común runtime-agnóstico (contratos, memoria, integridad/FEC)
- `tux_framework_db`: componente de bases de datos (DBBridge, MariaDB, PostgreSQL, SQLite)
- `tux_framework_gpu`: componente MAX/GPU/inferencia (runtime, kernels, operators, inference, facade)
- `tux_framework_machines`: componente de máquinas (kinematics, compiler, loader, manager, types)

Ejemplo de consulta:
```python
# Buscar la clase HalExecutor en tux_framework
search_code(project="tux-framework-src", pattern="HalExecutor")

# Obtener el esquema del grafo para tux_framework_common
get_graph_schema(project="tux-framework-src")
```
