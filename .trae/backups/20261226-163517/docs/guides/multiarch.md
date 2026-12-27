# Guía de programación multi-arquitectura y multi-SO

tux-framework permite escribir una única llamada de alto nivel (`hal.scale_f32`,
`hal.reduce_f32`, `hal.crc32c`) y delegar la detección de la arquitectura, la
selección de ancho SIMD y la ruta de ejecución a `Runtime.discover()`.

## 1. Dónde se aísla cada arquitectura

| Punto único | Archivo | Responsabilidad |
|---|---|---|
| Sonda x86_64 | `src/tux_framework/sys/cpuid.mojo` | `CPUID` nativo (`inlined_assembly`): vendor, familia/modelo, AVX/AVX2/AVX-512/AVX10, AMX, AES/VAES/VPCLMUL, SHA-NI/SHA512; respaldo `/proc/cpuinfo` |
| Sondas nativas ARM/LoongArch/RISC-V | `src/tux_framework/sys/hwcaps.mojo` | `getauxval(AT_HWCAP/2)`, `riscv_hwprobe` (syscall 258), `sysctl` macOS |
| Topología real | `src/tux_framework/sys/topology.mojo` | Cachés L1/L2/L3, híbridos P/E, VRAM y NUMA (sysfs, `/proc/meminfo`, `sysctl`) |
| Sonda ARM/RISC-V/LoongArch | `src/tux_framework/sys/devicetree.mojo` | `DT_RULES` + `probe_arm`, `probe_riscv`, `probe_loongarch` |
| Descubrimiento y grafo | `src/tux_framework/core/runtime.mojo` | `comptime if CompilationTarget.is_x86()/is_arm()/...` |
| Especialización de kernels | `src/tux_framework/dispatch/specialization.mojo` | KSC con `comptime match width` |
| Backend CPU | `src/tux_framework/backend/cpu_simd.mojo` | `vectorize`, alias seguro de punteros |

Ninguna llamada de la fachada Tier 0 consulta `CompilationTarget` ni el sistema
de archivos: todo el trabajo de decisión ocurre una sola vez en `discover()`.

## 2. Flujo de detección

1. `Runtime.discover()` crea un `DeviceDescriptor` para la CPU.
2. Según el objetivo de compilación (`std.sys.info.CompilationTarget`), invoca la
   sonda correspondiente y rellena `arch`, `vendor`, `uarch`, `backend`,
   `caps` y `simd_bytes`.
3. Se añaden capacidades de memoria/zero-copy (`DMA_BUF`, `UNIFIED_MEM`,
   `IO_URING`) con `ZeroCopyInfo.probe()` y se rellena la topología (`Topology.probe()`).
4. Se descubren aceleradores por nodos de dispositivo (`/dev/nvidia0`, `/dev/kfd`,
   `/dev/dri/renderD128`, `/dev/davinci0`, `/sys/class/fpga*`, ...).
5. `_build_table()` registra slots y congela la `DispatchTable` con `freeze()`.

## 3. Cómo añadir una arquitectura nueva

1. Añade el caso en `Arch` (`src/tux_framework_common/contracts/domain.mojo`).
2. Implementa una sonda en `src/tux_framework/sys/` que rellene `DeviceDescriptor` a
   partir de fuentes reales (sysfs, procfs, auxv, `hwprobe`).
3. Engancha la sonda en `_discover_cpu()` mediante `comptime if`.
4. Añade un fixture y una prueba en `tests/arch/`.
5. Si la ISA introduce un ancho SIMD nuevo, añade el brazo en
   `scale_f32_dispatch()` con `comptime match`.

## 4. Linux frente a Apple Silicon

- **Linux**: `CompilationTarget.is_linux()` es el comportamiento por defecto;
  la memoria compartida se detecta por DMA-BUF (`/dev/dma_heap`).
- **macOS / Apple Silicon**: `is_macos()` activa `OS.macos`, memoria unificada
  (`CapabilitySet.UNIFIED_MEM`), backend `BackendId.metal` y GPU detectada con
  `has_accelerator()`. El fixture `tests/fixtures/compatible_apple.txt` valida
  la regla de Device Tree sin necesidad de hardware Apple.

## 5. Reglas de portabilidad

- No uses rutas absolutas de máquina en los imports (`from tux-framework...` /
  `from contracts...` / `from facade...` según componente).
- No introduzcas ramas de arquitectura en código de usuario; usa capacidades.
- Mantén el código no dependiente de ISA en `contracts/` (`tux_framework_common`),
  `memory/`, `dispatch/`.
- El código sin runtime (tipos, CRC, GF, RS) va en `src/tux_framework_common/`; el
  dependiente de MAX en `src/tux_framework_gpu/`; ver
  [MODULARIZACION-tux-framework.md](../MODULARIZACION-tux-framework.md).
- Verifica con `scripts/run-tests.sh` y `scripts/run-modes.sh` (las suites
  `tests/arch/` cubren fixtures sintéticos y el host actual).

## 6. Tiempo real duro y blando (`tux_framework.rt.policy`)

- **Linux con `PREEMPT_RT` o kernel 7.x:** `detect_kernel_rt()` devuelve nivel
  `REALTIME`/`FULL`; `bind_rt(cls, RtMode.hard)` aplica `SCHED_FIFO`, afinidad
  al núcleo RT del `CorePlan` y `mlockall`. Si falta privilegio o falla algún
  paso, degrada a `RtMode.soft` con `degraded=True`.
- **Linux estándar:** nivel `BASIC` → tiempo real blando (`SCHED_FIFO` y
  afinidad best-effort; `mlockall` opcional).
- **macOS:** nivel `BASIC`; `pin_to_cpu`/`pin_to_cpus` lanzan `not_supported`,
  `mlock_all` devuelve -1 y el enlace solicita QoS `USER_INTERACTIVE` por
  `pthread_set_qos_class_self_np`. No existe tiempo real duro en macOS.
- El seguimiento se compone con `TscClock`, `LatencyHistogram` y `Watchdog`;
  no se duplican sondas ni wrappers FFI (`sys.power`, `sys.fs`, `rt.sched`,
  `rt.fastclock`).
- El broker TuxCoreRT (`tux_framework.rt.corert.CorertSession`) usa el socket UDS en
  Linux y macOS; en macOS la afinidad (`pin_to_cpus`) y el tiempo real duro
  degradan de forma segura a `RtMode.soft`.

## 7. Motor asíncrono determinista (`tux_framework.exec`)

El motor asíncrono (`exec/reactor.mojo`, `exec/executor.mojo`,
`exec/coro_ops.mojo`) es portable Linux/macOS y multiarquitectura:

- **Reloj y relajación por ISA:** `read_hw_cycles()` usa
  `llvm.readcyclecounter` (RDTSC/`RDTSCP` x86_64, `CNTVCT_EL0`/`PMCCNTR_EL0`
  ARM64 Linux y Apple, `RDCYCLE` RISC-V 64); `cpu_relax()` emite `PAUSE`
  (`llvm.x86.sse2.pause`), `YIELD` (`llvm.aarch64.hint(1)`), `Zihintpause`
  (`llvm.riscv.pause`) o `readcyclecounter` como fallback portable
  (LoongArch64/otras ISA en el toolchain actual).
- **Reactores por SO:** en Linux `Reactor.create` intenta `io_uring` (setup 425,
  enter 426, `IORING_SETUP_SQPOLL` con `IORING_ENTER_SQ_WAKEUP`) y degrada a
  `epoll`+`eventfd` (fallback `poll(2)`/`busy`); en macOS usa `kqueue`
  (`EVFILT_USER`, `EV_ADD|EV_ENABLE|EV_CLEAR`, `NOTE_TRIGGER`) con fallback
  `busy`. `poll_fd` y `wait_flag` (3 etapas: instantánea, micro-spin
  `SPIN_BUDGET_CYCLES=4000`, park `PARK_SLICE_NS=50_000`) son comunes.
- **Anillo y alineación:** `TaskRingBuffer` tiene 64 `TaskSlot` con
  `@align(64)` en Linux/ARM64/RISC-V/LoongArch64 (4 KiB) y `@align(128)` en
  Apple Silicon (8 KiB), verificado con `size_of` en `test_executor`.
- **Afinidad híbrida y NUMA:** con `CapabilitySet.HYBRID_CORES` se calcula el
  P-Core de `rt.policy` (`realtime_cpu_hint`) y se fija afinidad en Linux
  (`pin_to_cpu`/`pin_to_cpus` para un núcleo físico con hermanos SMT); en macOS
  no hay afinidad por hilo y se degrada de forma segura.
  `numa_node_hint`/`device_numa_node` exponen la localidad.
- **Corrutinas confinadas:** `__async`/`__await` solo existen en
  `exec/executor.mojo` y `exec/coro_ops.mojo` (compuerta CI); las primitivas
  usan escalares `Int`/`Bool` (`event_word`/`event_words`) por las
  restricciones del ABI de Mojo 1.3 y las fachadas `await_event`/`await_join`/
  `await_race` ofrecen la API estable con `HalError`.
- **Verificación cruzada:** `pixi run mojo build --emit llvm --target-triple
  {aarch64-unknown-linux-gnu,arm64-apple-macos14,riscv64-unknown-linux-gnu}`
  emite IR sin errores (el enlazador cruzado no está instalado; LoongArch64 no
  está soportado por este toolchain y usa el fallback portable). En host:
  `tests/unit/test_executor.mojo`, `tests/constant_time/test_executor_jitter.mojo`
  y `tests/benchmark/bench_async.mojo`.

## 8. Red L2 cruda, TDMA y almacenamiento (`tux_framework.net` / `rt` / `storage`)

- **`net/raw_l2.mojo` (Linux/macOS × todas las ISA):** rutas aisladas con
  `comptime if`. En **Linux** usa `AF_PACKET`/`SOCK_RAW` (`sockaddr_ll`),
  promiscuo/multicast (`PACKET_ADD_MEMBERSHIP`), `PACKET_QDISC_BYPASS`,
  `SO_RCVBUF`, `SO_PRIORITY` y `SO_TXTIME` (`send_at` degrada a envío
  inmediato si falla). En **macOS** abre `/dev/bpf*` con `openat` (evita el
  conflicto de firma FFI de `open`), configura `BIOCSBLEN`/`BIOCSETIF`/
  `BIOCGDLT` (`DLT_EN10MB`)/`BIOCGBLEN`/`BIOCIMMEDIATE`/`BIOCSHDRCMPLT`/
  `BIOCPROMISC` y filtro BPF de EtherType; `recv` decodifica `bpf_hdr`
  alineado a palabra y usa `poll(2)` no bloqueante (leyendo `revents` para
  evitar DSE con `-O3`) acotado por reloj monótono. **Memoria:** `bpf_buf` es
  `List[UInt8]` perezosa: 32 KiB solo si se abre BPF en macOS; en Linux
  `size_of[RawL2Socket]()` = 64 B (antes 32 KiB por socket).
- **`rt/tdma.mojo`:** aritmética `UInt128`/sin división en caliente, portable
  a x86_64/ARM64/RISC-V/LoongArch sin FPU (`TokenBucket`, `TdmaCycle`).
- **`storage/resilience.mojo`:** WAL con CRC-32C y golden image atómica
  (`tmp`+`fsync`+`rename`); banderas de `open` Linux/macOS por `comptime if`.
- **Pruebas:** `tests/unit/test_raw_l2.mojo`, `test_tdma.mojo`,
  `test_storage_resilience.mojo`; la compilación cruzada de IR de las tres
  capacidades está verificada para los tres triples de la sección 7.
