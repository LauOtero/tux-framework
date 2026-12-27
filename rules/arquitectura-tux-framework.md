# Mapa de Arquitectura de tux-framework (consulta rápida)

**Propósito:** referencia única y de lectura rápida de la arquitectura y de todas las funcionalidades por capa (`tux-framework`, `tux_framework_common`, `tux_framework_gpu`). Consúltala **antes de cualquier modificación en `src/`, `tests/` o `docs/`**, aplica el **checklist obligatorio de máximo aprovechamiento (§3)** y **mantenla actualizada** en el mismo cambio (ver `project.md`).

Versión `0.1.1` · ABI de plugins `1` · Mojo 1.3 · MAX 26.8 · 69 suites (2 live DB con servidor externo, gated) · 3 modos de uso · Linux/macOS · x86_64 · ARM64 · RISC-V 64 · LoongArch64.

---

## 1. Componentes, raíces e include paths

| Componente | Carpeta física | `-I` | Paquetes importables | Dependencias |
|---|---|---|---|---|
| Común (runtime-agnóstico) | `src/tux_framework_common/` | `-I src/tux_framework_common` | `contracts`, `memory`, `integrity` | solo `std.*` |
| HAL Mojo nativo | `src/tux_framework/` | `-I src` | `tux-framework.*` | `tux_framework_common` |
| MAX/GPU/inferencia | `src/tux_framework_gpu/` | `-I src/tux_framework_gpu` | `runtime`, `kernels`, `operators`, `inference`, `facade` | `max.*`, `tux_framework_common` |
| Bases de datos (DBBridge) | `src/tux_framework_db/` | `-I src` | `tux_framework_db.*` (`dbbridge`, `sqlite`, `postgres`, `mariadb`) | `tux_framework_common`, `tux_framework` |

Grafo acíclico obligatorio: `tux-framework → tux_framework_common`; `tux_framework_db → tux-framework + tux_framework_common` (nunca `max.*`, `tux_framework_gpu` ni `threads` desnudo: usar `tux_framework.threads`); `tux_framework_gpu → max.* + tux_framework_common`; `tux_framework_gpu` **nunca** importa `tux-framework`; `tux-framework`/`tux_framework_common` **nunca** importan `max.*`. Manifiesto por componente en `<carpeta>/BUILD.toml`; API pública en `<carpeta>/__init__.mojo` (solo re-exports). `libsqlite3`, `libpq` y `libmariadb` se cargan con `dlopen` vía `tux_framework.sys.dynlib` (sin enlazado en compilación).

Modos de uso:
- **Mojo-only:** `-I src/tux_framework_common -I src` (sin MAX).
- **MAX-only:** `-I src/tux_framework_common -I src/tux_framework_gpu` (sin `tux-framework`).
- **Combinado:** `-I src/tux_framework_common -I src/tux_framework_gpu -I src -I .` (se inyecta `GpuSession` en la fachada HAL).

Compilación: todos los scripts/tareas usan `-O3` explícito (nivel 3, máximo de Mojo 1.3). Mojo elabora en programa completo y **solo emite a IR/código lo alcanzable desde `main`** (aunque `__init__.mojo` re-exporte toda la API; las tablas `comptime` no usadas no se materializan). Invariante verificado por `tools/ci/check_selective_compile.py`.

---

## 2. Funcionalidades por capa

### 2.1 `src/tux_framework_common/` (común, sin runtime)

| Módulo | Responsabilidad / símbolos clave |
|---|---|
| `contracts/domain.mojo` | `Arch`, `Vendor`, `BackendId`, `DeviceKind`, `MicroArch`, `OS`, `MemorySpace`, `MemorySpaceMask` |
| `contracts/errors.mojo` | `HalError`, `HalErrorKind` (`Writable`, sin abort) |
| `contracts/capabilities.mojo` | `CapabilitySet` (64 bits), `DeviceDescriptor`, `DeviceGraph`, `empty_device` |
| `contracts/config.mojo` | `Config` (`auto`, `with_policy`, `with_budget_ns`, `as_realtime`, `with_prefer`) |
| `contracts/placement.mojo` | `PlacementPolicy`, `choose_policy` |
| `contracts/tensor.mojo` | `Tensor`, `TensorDType`, `QuantFormat`, `MAX_TENSOR_RANK` |
| `contracts/gpu_iface.mojo` | `GpuMeasure`, `GpuCalibrator`, `GpuBackend`, `GpuProvider` |
| `contracts/logging.mojo` | `LogLevel`, `LogSink`, `format_log` |
| `memory/buffer.mojo` | `Buffer[dtype, space]` (type-state, `fill`/`copy_from` SIMD, `wrap_host_memory`) |
| `memory/arena.mojo` | `trait Allocator`, `ArenaAllocator` (bump, alineación 64 B, `allocate_buffer`) |
| `integrity/fec/gf256.mojo` | GF(2⁸) poly `0x11D`: `gf8_exp/log/mul/inv`, `gf8_muladd`, `gf8_muladd_vec` (AVX2 `vpshufb` + escalar), tablas `.rodata` |
| `integrity/fec/reed_solomon.mojo` | RS sistemático Cauchy: `rs_encode`, `rs_decode`, `rs_verify`, `rs_valid`, `rs_mode_dims`, `cauchy_coeff`, `cauchy_table_get`, `fec_overhead_percent`; `FEC_MODE_OFF/LIGHT/ROBUST` (0/1/2 → RS(10,8)/RS(16,8)); `RS_TILE=256`, `RS_DECODE_VERIFY=True` |
| `bench/bench.mojo` | Harnais de benchmarks autoalojado para Mojo 1.3: estructuras `Metric`, `Host`, `Benchmark`, `BenchResult`, estaduría de salida JSON/CSV, muestreo por iteración/batched, sondas de estabilidad y calibración. Ubicado en `src/tux_framework_common/bench/`; importable como `from tux_framework_common.bench import Benchmark, BenchResult, Metric`. Se movió desde `docs/` a formar parte del código fuente en el mismo cambio. |

> CRC **no** vive aquí: las 112 variantes están en `tux_framework/crc` (nativas).

### 2.2 `src/tux_framework/` (HAL Mojo nativo)

| Capa | Módulos y símbolos clave |
|---|---|
| `api/hal.mojo` | Fachada Tier 0: `discover(calibrate)`, `discover_with_gpu`, `diagnose`, `device_count`, `has_gpu`; `scale_f32`/`map_f32`/`reduce_f32` (+ `_gpu`); `crc`, `crc32c`, `crc_backend`, `has_crc_hw`; `aes_*`, `sha*`, `hmac_*`, `random_bytes`, `Csprng`, `crypto_backend`, `crypto_self_test`, `has_aes_hw/vaes/vpclmulqdq/sha_hw`; `stats`, `telemetry_enabled`, `calibrate` |
| `core/runtime.mojo` | `Runtime.discover(calibrate)/refresh/diagnose`, `_build_table` (única que añade slots), cuarentena de dispositivos |
| `core/telemetry.mojo` | `ENABLE_TELEMETRY`, `Telemetry`, `begin_cycles`/`elapsed_cycles` (coste cero sin flag) |
| `sys/cpuid.mojo` | Sonda x86 `probe_x86`/`probe_x86_text` (CPUID vía `inlined_assembly` + respaldo `/proc/cpuinfo`) |
| `sys/devicetree.mojo` | `DT_RULES`, `probe_arm`, `probe_riscv`, `probe_loongarch` |
| `sys/hwcaps.mojo` | Capacidades extendidas: `getauxval`, `riscv_hwprobe`, `sysctl` (VAES/VPCLMUL/SHA-NI, ARM, RISC-V) |
| `sys/topology.mojo` | `Topology.probe()`: cachés L1/L2/L3, memoria, NUMA, P/E, VRAM |
| `sys/fs.mojo` | `path_exists`, `read_text_or_empty` |
| `sys/dynlib.mojo` | Carga dinámica portable: `executable_dir`, `find_library`, `library_candidates`, `open_library` (`OwnedDLHandle`; busca `$CONDA_PREFIX/lib`, subdir, junto al ejecutable y nombre desnudo), `resolve_symbol[FT]`; errores `HalError.not_found`/`plugin_load_failed` (reutilizado por SQLite/PostgreSQL/MariaDB) |
| `threads/{__init__,ffi,atomic,thread,mutex,parallel,pool}.mojo` | Promoción del tin `threads` en `tux_framework.threads`: `ThreadHandle`/`ThreadGroup`, `Mutex`/`MutexRef`, `CondVar`/`CondVarRef` (con `wait`, `timed_wait`, `signal`, `broadcast`), `Mutex`/`CondVar` como blobs de 64 B en heap, `AtomicCounter`/`AtomicFlag`/`atomic_fetch_add`, `parallel_for` (forma tipada y por `OpaquePtr`), `spawn_n`/`join_all`, `TypedPool`/`WorkerPool`, `num_cpus`, `yield_now`, `current_thread_id`, `pin_current_to_cpu`; errores `HalError` tipados |
| `sys/power.mojo` | `KernelInfo`, `parse_kernel_version`, `kernel_probe`, `kernel_supported`, `cpu_governor`, `set_cpu_governor`, `turbo_disabled`, `rt_runtime_us`, `irq_lines` |
| `sys/tuning.mojo` | Ajuste dinámico del kernel Linux: `TuneOutcome`, `TuningState` (cgroup v2 `cpuset` `isolated`→`root`, IRQ fuera de CPUs dedicadas + `default_smp_affinity`, governor `performance` por CPU, C-states vía `/dev/cpu_dma_latency`, THP `madvise`, `sched_rt_runtime_us=-1`, `workqueue/cpumask`), `write_sysfs`, `parse_cpumask_hex`, `format_cpumask_hex/list`, `parse_thp_policy`, `online_cpu_ids`; sondas genéricas de topología/ajuste: `cgroup_v2_available`, `cgroup_writable`, `smt_siblings[NG]` (`thread_siblings_list`), `irq_affinity_cpus[NG]` (índice por `/proc/interrupts`, respaldo barrido 0..1023), `cmdline_isolated_cpus[NG]` (`isolcpus=` de `/proc/cmdline`), `housekeeping_cpus[NG]` (hermanos SMT de CPU0 + CPUs con IRQ); estado previo en tablas fijas (256 CPUs / 128 IRQs), `apply`/`restore` idempotentes y `unavailable` en macOS |
| `sys/datapath.mojo` | `simd_hash` (hash no criptográfico determinista 32 bits) |
| `sys/signals.mojo` | `SIGNAL_SIGINT=2`, `SIGNAL_SIGTERM=15`, `SIGNAL_SIGPIPE=13`, `SIGNAL_PIPE_WRITE_FD=200`; `StopWatcher` (`create`, `pending`, `last_signal`, `close`) con self-pipe + `SA_RESTART` para parada ordenada sin tocar el bucle principal; `install_sigpipe_ignore()` |
| `sys/log.mojo` | `Logger(module_name, min_level)` (`from_verbose`, `would_emit`, `emit`, `debug`/`info`/`warn`/`error`): logs `[NIVEL] módulo: mensaje\n` por `write(2)` a stderr; `would_emit()` evita construir `String` si el nivel no se emite |
| `memory/zerocopy.mojo` | `ZeroCopyInfo`, `ZeroCopyKind`, `DmaBufAllocator`, `UnifiedAppleAllocator` |
| `memory/pool.mojo` | `BufferPool` (slots fijos 64/128 B, LIFO O(1)), `MAX_POOL_SLOTS=64`, `POOL_ALIGN`, `prefault()` |
| `exec/stream.mojo`, `exec/event.mojo`, `exec/task.mojo`, `exec/graph.mojo` | `Stream` (ruta síncrona + `submit_graph_async`/`wait_graph_async`), `Event` (inline o atómico: `from_atomic_addr`, `Atomic.load/store`, `flag_addr`), `Task[T]`, `CommandGraph`/`CommandNode` (32 nodos, `record`/`prepare`/`replay`/`cancel`) |
| `exec/reactor.mojo` | `read_hw_cycles` (RDTSC/CNTVCT/RDCYCLE), `cpu_relax` (PAUSE/YIELD/Zihintpause), `SPIN_BUDGET_CYCLES=4000`, `PARK_SLICE_NS=50_000`; `ReactorKind` (`busy`/`epoll`/`io_uring`/`kqueue`), `Reactor.create` (`io_uring` SQPOLL→`epoll`+`eventfd` en Linux, `kqueue` en macOS), `notify`, `park_ns`, `poll_fd`, `wait_flag`, `describe` |
| `exec/executor.mojo` | `trait Executor`, `HalExecutor` (anillo fijo 64 `TaskSlot` `@align(64/128)`, 4/8 KiB, `TaskRingBuffer`, `TaskState`/`TaskPriority`/`TaskKind`/`TaskResult`), `first_set_bit` (`cttz.i64`), `popcount64` (`ctpop.i64`), `submit_event_wait`/`submit_graph_replay`/`submit_noop`, `poll_once`/`poll_all`, `wait_slot`, `cancel_slot`/`reap`/`shutdown`, watchdog WCET (`wcet_exceeded`/`timeout`), cuarentena, `constant_time`, `realtime_cpu_hint`/`numa_node_hint`/`device_numa_node`, `replay_graph_exec` |
| `exec/coro_ops.mojo` | Únicas `__async`/`__await` del framework: `await_event_deterministic`, `await_join_array[N]`, `await_race_array[N]` (tabla escalar, devuelven `Int`), `event_word`/`event_words`, `AwaitOutcome`, `run_await_event`/`run_await_join`/`run_await_race`, fachadas síncronas `await_event`/`await_join`/`await_race` (`HalError` tipado) |
| `exec/queue.mojo` | `MpmcQueue` (Vyukov, en memoria externa/atómica), `SeqLock`, `SnapshotAB` (`SNAPSHOT_HDR_BYTES=16`) |
| `dispatch/table.mojo` | `OpId`, `Tier`, `DispatchSlot`, `DispatchTable` (congelada, `resolve_with_config`) |
| `dispatch/cost.mojo` | `CostModel`, `break_even_elements`, `measure_empirical` |
| `dispatch/specialization.mojo` | KSC: `scale_impl`, `scale_f32_dispatch` |
| `dispatch/fusion.mojo` | `fuse_map2`, `fuse_scale_bias`, `fuse_scale_bias_gpu`, `op_*` |
| `dispatch/registry.mojo` | `KernelRegistry`, `KernelSpec` |
| `plugin/driver_abi.mojo`, `hooks.mojo`, `loader.mojo` | `tux_framework_ABI_VERSION=1`, `PluginManifest`, `PluginInfo`, `PluginHooks`, `GenericHooks`, `load_manifest`, `resolve_library_path` |
| `backend/cpu_simd.mojo` | `scale_f32`, `scale_f32_scalar`, `sum_f32`, `crc32c` (referencia) |
| `backend/plugin_bridge.mojo` | `PluginBridge`, `PluginBackend` (RAII con `OwnedDLHandle`, probe + KAT) |
| `crc/params.mojo`, `software.mojo`, `engine.mojo`, `hw.mojo`, `clmul.mojo`, `catalog.mojo` | 112 variantes: `CrcAlgorithm`, `crc_params`, `crc_compute*`, `crc32c_hardware`, `crc_compute_plan`, `crc_compute_clmul`, `crc32c_slicing8`, `crc32_ieee_slicing8`, `crc32_combine` (GF(2)), `is_crc32c_reflected` |
| `crypto/params.mojo`, `aes_soft.mojo`, `aes_hw.mojo`, `ghash.mojo`, `sha.mojo`, `drbg.mojo`, `engine.mojo` | AES-128/192/256 (AES-NI/VAES/ARM/RISC-V/Zkne-Zknd + software bitsliced), modos ECB/CTR/CBC/GCM, GHASH (CLMUL/PMULL), SHA-256/384/512 + HMAC (SHA-NI), `CtrDrbg` (SP 800-90A), `CryptoPlan`, `crypto_self_test` |
| `ipc/shm_channel.mojo` | ABI SHM v2.3 `SHM_ABI_VERSION=0x000230`, `SHM_MAGIC=0x54555857`; layout header 64 B + ring ctrl 128 B + slots 1600 B (`SHM_PAYLOAD_BYTES=1536`); `ShmHeader`, `ShmRingCtrl`, `ShmSlot`, `ShmSlotMeta`, `ShmTicket`, `ShmChannel` (`init_from_region`, `claim_slot`, `commit_slot`, `peek_slot`, `release_slot`, `write_slot`, `copy_slot_payload`, `read_slot_meta`, `read_daemon_hb`, `write_client_hb`, `tsc_freq_hz`, `sync_mode`), `shm_header_new` |
| `ipc/uds_client.mojo` | `DEFAULT_UDS_PATH="/run/tux-framework-ipc.sock"`, `build_sockaddr_un` (Linux/macOS), `connect_unix`, `recv_fd` (`SCM_RIGHTS`), `map_shm_fd`, `UdsClient` (`connect`, `receive_shm_fd`, `map_shm`, `close`) |
| `ipc/uds_server.mojo` | Lado servidor UDS reutilizable (Linux/macOS): `PeerCred(pid, uid)`, `build_listen_socket(path, backlog=64, mode=0660)`, `accept_client`, `get_peer_credentials` (`SO_PEERCRED` / `LOCAL_PEERPID`+`getpeereid`), `set_nonblock_cloexec`, `close_fd`, `unlink_path`, `poll_entries_fill`/`poll_entries_revents`/`poll_wait` (`pollfd` como 2 palabras `UInt32`, constantes `POLLIN/OUT/ERR/HUP/NVAL`), `write_all`; sin asignación dinámica |
| `ipc/shm_page.mojo` | Página SHM por fichero: `ShmPage` (`create(path, size, mode=0666)`, `open_reader(path, size)`, `ok()`, `base()`, `close()`) con `open(O_RDWR|O_CREAT)`+`ftruncate`+`mmap(MAP_SHARED)` sobre `/dev/shm`; degrada inactivo en macOS |
| `ipc/corert.mojo` | Protocolo POD v0.4 del broker de núcleos TuxCoreRT (704 B, `CORERT_PROTO_MAGIC=0x54585244`, `CORERT_PROTO_VERSION=0x0004`, `CORERT_MAX_CPUS=128`, sockets `/run/tuxcorertd.sock`, `/var/run`, `/tmp`): `CorertMsg`, `CorertCmd`, `CorertProfile`/`CorertState`/`CorertCoreState`/`CorertError`, `corert_msg_init`/`valid`/`encode`/`decode`/`set_text` (copias de `cpus` y `text` con `unsafe_memcpy`), `corert_msg_send`/`write_all`, `corert_ok_response`/`corert_error_response`/`corert_response_init`, `corert_cmd_from_code`, `corert_text_from_msg`/`corert_set_text_from_app_name`/`corert_set_text_from_detail`, `corert_set_app_name_from_string`/`corert_app_name_to_string`/`corert_detail_to_string`, `corert_profile_name`/`corert_state_name`/`corert_core_state_name`, `corert_socket_path`/`corert_available`/`corert_strerror`, `CorertCoreTopology`/`corert_parse_core_topology` (hermanos SMT) y `CorertClient` (`connect`, `acquire`, `restore_kernel`, `status`, `query`, `core_info`, `core_topology`, `disconnect`) |
| `wire/pdu_codec.mojo` | `write_u16/32/64_le`, `read_u16/32/64_le` (`u64` desenrollado en 8 accesos explícitos), `crc32_ieee_two_segments` (delega en `crc_compute_alg` + `crc32_combine`) |
| `net/raw_l2.mojo` | Sockets L2 crudos portables: `RawL2Socket` (`open`, `close`, `send`, `send_at` con `SO_TXTIME`, `recv` con plazo), `RawL2Backend` (`none`/`af_packet`/`bpf`), `bpf_next_record`, `interface_mac`, `link_bps`, `raw_l2_available`; Linux `AF_PACKET` (promiscuo, multicast broadcast, `PACKET_QDISC_BYPASS`, `SO_RCVBUF`, `SO_PRIORITY`) y macOS `/dev/bpf*` (`openat`, `BIOCSBLEN`/`BIOCSETIF`/`BIOCGDLT`/`BIOCGBLEN`/`BIOCIMMEDIATE`/`BIOCSHDRCMPLT`/`BIOCSETF` filtro EtherType); `poll(2)` no bloqueante + reloj monótono; sin asignación dinámica en caliente. **Memoria:** `bpf_buf` es `List[UInt8]` perezosa, asignada solo al abrir BPF en macOS (`RawL2Socket` = 64 B en Linux en lugar de 32 KiB embebidos por socket) |
| `rt/fastclock.mojo` | `read_tsc`, `TscClock` (`from_freq`, `calibrate`, `cycles_to_ns`, `delta_ns`), `heartbeat_expired`, `LatencyHistogram` (`record`, `min_ns_observed`, `mean_ns`, `stddev_ns`, `spike_count`, `p50/p99/p999/wcet_ns`; `BUCKET_NS=25`, `HIST_BUCKETS=4096`, `SPIKE_THRESHOLD_NS=10_000`), `Watchdog` (`create`, `kick`, `elapsed_ns`, `expired`), `mlock_all` (macOS devuelve -1), `affinity_cpu_mask`, `affinity_mask_for_cpus`, `pin_to_cpu`, `pin_to_cpus` (conjunto de CPUs/hermanos SMT; en macOS `not_supported`) |
| `rt/sched.mojo` | `CpuList`, `parse_cpu_list` (`MAX_CPU_IDS=256`), `online_cpus`, `isolated_cpus`, `cpu_is_isolated`, `set_fifo_current` |
| `rt/policy.mojo` | Tiempo real duro/blando: `RtSupport` (`none`/`basic`/`realtime`/`full` + `code()`), `RtMode` (`none`/`soft`/`hard`), `RtClass` (8 clases; `rt_priority()` 1..99), `KernelRtInfo`, `parse_kernel_rt`, `detect_kernel_rt` (`PREEMPT_RT`, `isolcpus`, `nohz_full`, `rcu_nocbs`), `CorePlan`, `plan_cores` (N≥3 → 1 RT; N≥5 → control dedicado; CPU0 nunca RT), `effective_mode`, `select_cpu`, `RtBinding`, `bind_current`, `bind_rt` (hard exige FIFO+afinidad+mlock; macOS QoS `USER_INTERACTIVE`; degrada a soft) |
| `rt/tdma.mojo` | Primitivas TDMA reutilizables: `TokenBucket` (`create`, `create_by_rate`, `refill` UInt128, `try_consume`, `available`, `occupancy_percent`, `reset`), `TdmaCycle` (`set_windows`, `phase_ns` sin división, `window_at`, `window_remaining_ns`), `MAX_TDMA_WINDOWS=4`; sin asignación ni división en caliente, portable a todas las ISA |
| `rt/corert.mojo` | `CorertSession`: lease de núcleo aislado con TuxCoreRT v0.1 (`acquire` automático o CPU explícita con `COREINFO` SMT, `session`/`state`/`active`/`attempted`), `bind_rt` (plan RT de tux-framework + `pin_to_cpus` para todos los hilos reales del núcleo físico) y `close` (`RELEASE`); degradación segura al plan local sin broker |
| `storage/resilience.mojo` | `record_crc` (CRC-32C de `seq_le8 || payload`), `WalWriter`/`wal_replay_count` (WAL `[u32 len][u32 crc][u64 seq]` + fsync por lotes), `golden_save`/`golden_load`/`golden_crc` (`tmp`+`fsync`+`rename`, trailer `[u32 len][u32 crc]`), `WAL_HDR_BYTES=16`, `GOLDEN_TRAILER_BYTES=8`; banderas de `open` Linux/macOS por `comptime`; sin buffers dinámicos persistentes |
| `gpu/*` | Ruta GPU nativa sin MAX: `probe_native_gpu`, `native_gpu_descriptor`, `GpuInitPlan`, `init_native_gpu`, `NativeGpuDriver`, kernels `native_scale_f32`/`native_fuse_linear_f32`/`native_reduce_f32` |

### 2.3 `src/tux_framework_gpu/` (MAX/GPU/inferencia)

| Módulo | Responsabilidad / símbolos clave |
|---|---|
| `runtime/state.mojo` | `GpuState`, `BLOCK_SIZE`, `gpu_profile_name` (contexto y kernels persistidos) |
| `runtime/session.mojo` | `GpuSession` (implementa `GpuProvider`/`GpuBackend` del contrato común) |
| `runtime/calibrate.mojo` | `measure_gpu_empirical` |
| `kernels/generic.mojo`, `kernels/arch/{nvidia,amd,apple}.mojo` | Kernels MAX genéricos y perfiles por fabricante (`active_vendor`, `active_profile`, `active_block_size`) |
| `operators/general.mojo`, `plan.mojo`, `buffer.mojo` | `scale_f32`, `reduce_f32`, `fuse_linear_f32`, `scale_on_state`, `map_buffer`, `reduce_buffer`, `scale_f32_zero_copy`; `LaunchPlan`, `plan_map`, `plan_reduce`; `DeviceTensor` |
| `inference/engine.mojo` | `MaxModel` (RAII), `load_model`, `inference_available`, `engine_status`, `detect_quantization` |
| `facade/api.mojo`, `facade/__init__.mojo` | API pública: `create_session`, `gpu_available`, `gpu_profile`, `alloc_device_tensor`, `copy_to/from_device`, `map_f32_device`, `reduce_f32_device`, `synchronize_device`, `load_model`, `infer` |

### 2.4 `src/tux_framework_db/` (Bases de datos: DBBridge + clientes nativos)

| Módulo | Responsabilidad / símbolos clave |
|---|---|
| `dbbridge/connection.mojo` | Fachada portable: `Connection` (`execute`/`query`/`select`/`insert`/`update`/`delete`, `begin`/`begin_with`, `tables`/`table_columns`, `ping`/`is_open`/`close`, `stats`, `last_error`, `last_insert_id`, `enable_metrics`/`metrics`/`reset_metrics`, `set_retry_policy`/`retry_policy`), `Transaction` RAII, `ConnectionStats`, `connect(config|backend,dsn|dsn)`, `resolve_backend`; timeout determinista con `Event` + `Reactor.wait_flag` + `TscClock` (hilo temporizador que llama `sqlite3_interrupt`/`PQcancel`); reintentos con `RetryPolicy` (backoff acotado vía `Reactor.park_ns`) |
| `dbbridge/pool/pool.mojo` | Pool portable thread-safe: `Pool`, `PoolRef`, `Lease` RAII, `PoolConfig` (`max_size`, `validate_on_acquire`, `acquire_timeout_ms`), `PoolStats`; `Mutex`/`CondVar` (+ `timed_wait`), `ArcPointer` compartido, descarte y reconexión (failover), `DbMetrics` de adquisición y `Logger` con `would_emit` |
| `dbbridge/core/*.mojo` | `types.mojo` (`Backend`, `DbErrorKind`, `DbError`, `Value`, `IsolationLevel`), `config.mojo` (`EngineConfig`), `params.mojo` (`Params`), `result.mojo` (`Result`/`Row`/`make_result`), `dialect.mojo` (`quote_identifier`, `translate_placeholders`, `validate_sql`, `redact_dsn`, `redact_secrets`), `options.mojo` (`QueryOptions`, `RetryPolicy`), `metrics.mojo` (`DbMetrics`, `db_clock`, `db_now_ms`), `runtime_profile.mojo` (`DbRtProfile`: `bind_current` + `TuningState` con `restore`), `bytes.mojo` (copias SIMD con `vectorize` y `unroll_factor=4`) |
| `dbbridge/ffi/detection.mojo` | `available_backends`, `backend_from_env`, `detect_backend_from_dsn`, `sqlite_available`/`postgres_available`/`mariadb_available` (detección real de carga) |
| `dbbridge/drivers/{sqlite,postgres,mariadb}/adapter.mojo` | Traducción de parámetros/resultados y mapeo completo de errores a `DbError`/`DbErrorKind` (con redacción de secretos); `_map_postgres_error`, `_map_mariadb_error`, `_map_sqlite_error` |
| `sqlite/` | Cliente SQLite con `dlopen` (`core/ffi.mojo`, `core/database.mojo`, `session/connection.mojo` con caché de sentencias + `simd_hash`, `query/statement.mojo`, `session/transaction.mojo`, `types/*`) |
| `postgres/` | Cliente PostgreSQL con `dlopen` (`core/_ffi.mojo` 33 símbolos libpq, `session/connection.mojo`, `query/{params,result,copy,copyfmt}.mojo`, `types/{config,text,sqlstate}.mojo` con `decode_bytea`/`encode_bytea` de reserva única, `pool/pool.mojo` con `ConnectionPool`/`PoolRef`/`Lease` y `CondVar.timed_wait`) |
| `mariadb/` | Cliente MariaDB/MySQL con `dlopen` (`core/_ffi.mojo` + `secure_zero` de la contraseña en el búfer temporal, `core/_exec.mojo`, `session/connection.mojo`, `query/{params,result}.mojo`, `types/*`) |
| Pruebas y benchmarks | `tests/unit/test_dbbridge_{core,detection,memory,simd,rt,resilience}.mojo`, `tests/integration/test_dbbridge_{sqlite,mariadb,postgres,metrics,pool}.mojo`, `tests/constant_time/test_db_jitter.mojo`, `tests/benchmark/bench_db.mojo`, `bench_db_simd.mojo`; scripts `scripts/run-tests-db.sh`, `tools/bench/run_db_matrix.py` y `tools/ci/check_docs.py` |

---

## 3. Mandato de máximo aprovechamiento del framework (obligatorio)

**Toda alta, actualización, corrección o refactorización de funcionalidad** (en `src/`, `tests/` o `docs/`) debe **explotar toda la potencia de tux-framework** y estar diseñada para **Linux y macOS** y para **todas las arquitecturas soportadas** (`x86_64`, `ARM64` Linux y Apple Silicon, `RISC-V 64`, `LoongArch64`; GPU MAX `nvidia`/`amd`/`apple`). **No se acepta cerrar un cambio** que reimplemente capacidades existentes, que omita una arquitectura/SO soportado o que renuncie a las rutas aceleradas, seguras o deterministas del framework.

Checklist obligatorio antes de cerrar cualquier cambio:

### 3.1 Portabilidad total (Linux/macOS × todas las arquitecturas)
- [ ] Rutas por SO aisladas con `comptime if CompilationTarget.is_linux()`/`is_macos()` (o `io_os_*`) y **fallback portable equivalente** (`io_uring`→`epoll`→`busy`, `kqueue`→`busy`, `pin_to_cpu`/`mlock_all` en macOS, QoS `USER_INTERACTIVE`).
- [ ] Rutas por ISA con `comptime if CompilationTarget.is_x86()`/`is_arm()`/`is_riscv()`; selección en **tiempo de compilación**, jamás ramas de ISA en caliente.
- [ ] Emisión de IR cruzada verificada: `pixi run mojo build --emit llvm --target-triple {aarch64-unknown-linux-gnu,arm64-apple-macos14,riscv64-unknown-linux-gnu}` (LoongArch64 vía fallback portable `readcyclecounter`).
- [ ] Pruebas con guardas por SO/ISA (`comptime if CompilationTarget.is_*()`); ninguna funcionalidad queda sin ruta lógica equivalente en el otro SO/ISA.

### 3.2 Máximo rendimiento y optimización extrema
- [ ] **Reutilizar la ruta acelerada canónica** antes de escribir código nuevo: CRC `tux_framework/crc` (HW/CLMUL/slicing8/`crc32_combine`), crypto `tux_framework/crypto` (AES-NI/VAES/ARM/Zkne-Zknd, GHASH CLMUL/PMULL, SHA-NI, DRBG), SIMD `Buffer.fill/copy_from` y KSC `dispatch/specialization` (`comptime match` + `vectorize`), `dispatch/table` congelada + `dispatch/cost` (`CostModel.break_even_elements`), `dispatch/fusion`, `memory/zerocopy` + `memory/pool` (`BufferPool`), `sys/datapath.simd_hash`, `exec/queue` (`MpmcQueue`/`SeqLock`/`SnapshotAB`), `integrity/fec` (GF(2⁸) AVX2 `vpshufb` + escalar), `net/raw_l2` (Ethernet L2 crudo `AF_PACKET`/BPF), `rt/tdma` (`TokenBucket`/`TdmaCycle`) y `storage/resilience` (WAL + golden image).
- [ ] **Cero asignación dinámica:** `Array[T, N]` fijos, `ArenaAllocator`, sin `List` ni creación de objetos en caliente; `check_no_malloc` en verde.
- [ ] **Alineación** 64 B (128 B Apple Silicon) en descriptores, buffers y ranuras; layout verificado con `size_of`.
- [ ] Intrínsecos LLVM y SIMD explícitos (`llvm.cttz.i64`, `ctpop.i64`, `readcyclecounter`, `prefetch`...), kernel especializado por ancho, fusión de operaciones y paralelización cuando aplique; **medir con benchmark** (`tests/benchmark/bench_*.mojo`) y reportar cifras (ns/op, bytes/ciclo, p50/p99).
- [ ] Evitar copias y staging innecesarios (zero-copy, DMA-BUF, Unified Apple) y coste de dispatch constante O(1).

### 3.3 Resiliencia absoluta
- [ ] Errores tipados `HalError`/`HalErrorKind` en toda frontera y `TaskResult` en el planificador; **nunca `abort`** salvo invariante rota.
- [ ] **Escalera de degradación** documentada y probada (HW→software, específico de SO→portable, reactor→`epoll`/`busy`, ISA→genérica) con resultado equivalente (bit a bit cuando aplique).
- [ ] Cuarentena de dispositivos (`Runtime.quarantine_device`), watchdog/WCET en rutas de ejecución y verificación de integridad (CRC/FEC/KAT/`crypto_self_test`) donde corresponda.
- [ ] Concurrencia segura con `Atomic` (`acquire`/`release`), `Event` atómico, `MpmcQueue`/`SeqLock`; secretos y tags comparados en **tiempo constante**; sin estado global mutable sin protección.

### 3.4 Tiempo real determinista (cuando se requiera)
- [ ] Política `rt/policy`: `detect_kernel_rt`, `plan_cores`, `RtMode`, `RtClass`, `bind_rt`/`bind_current` (`hard` solo con `PREEMPT_RT`+plan+FIFO+afinidad+`mlockall`; degrada a `soft` con `degraded=True`).
- [ ] Planificador `exec/executor`: `HalExecutor` con prioridad realtime, watchdog WCET (`wcet_exceeded`/`timeout`), modo `constant_time`, afinidad P-Core (`CapabilitySet.HYBRID_CORES` + `pin_to_cpu`) y NUMA (`numa_node_hint`/`device_numa_node`).
- [ ] Esperas con `exec/reactor` (`read_hw_cycles`, `cpu_relax`, protocolo de 3 etapas) y corrutinas a través de las **fachadas estables** (`await_event`/`await_join`/`await_race`/`run_await_*`); nunca bucles de espera propios.
- [ ] Medición con `rt/fastclock` (`TscClock`, `LatencyHistogram` p50/p99/wcet, `Watchdog`); prueba de jitter (`p99−p50 < 1 %`) en `tests/constant_time/` y huella/presupuesto documentados en `DispatchSlot.wcet_ns`/`KernelRegistry`.

### 3.5 Reutilización total, verificación y cierre
- [ ] Inventario en las tres raíces (protocolo de `project.md`) y **cero duplicación**: el módulo canónico se amplía, no se clona.
- [ ] Idiomas Mojo 1.3: `enum` para dominios cerrados, `@fieldwise_init`, `Self.T`, `MutPointer`/`ImmPointer`, `comptime`; sin trampas de la tabla de `project.md`.
- [ ] Pruebas en el mismo cambio: `unit` + `kat` + `integration` + `constant_time` + `arch` + `benchmark` si toca rendimiento; `pixi run check`, `pixi run test` (69 suites; 2 live DB con servidor externo) y `pixi run test-modes` en verde; `build`/`sdk` si toca C/ABI/ejemplos.
- [ ] Documentación en el mismo cambio: este mapa, `project.md`, `docs/MANUAL-*`, `ESPECIFICACION`, `MODULARIZACION`, `docs/guides/*`, `BUILD.toml` y `__init__.mojo`; indicar rutas Linux/macOS y por arquitectura, fallbacks y efecto en determinismo/alineación/WCET.
- [ ] Reglas de actualización: tras cualquier alta, corrección o refactorización en `src/`, `tests/` o `docs/`, actualizar este mapa (`arquitectura-tuxhal.md`) siguiendo su formato de dos columnas (`Módulo | Responsabilidad`) y los skills correspondientes en `skills/`; verificar que `check_traceability.py` incluya nuevas rutas.

> Una implementación que no supere este checklist se considera **incompleta** (ver `project.md` §«Máximo Aprovechamiento del Framework»).

---

## 4. Flujo de decisión rápida ("¿dónde implemento X?")

1. **Buscar** con `Grep`/`Glob` en las tres raíces y leer el `BUILD.toml`/`__init__.mojo` de la capa candidata.
2. **¿Existe?** → reutilizar (`tux_framework/crc` para CRC, `tux_framework/crypto` para cripto, `Buffer.fill/copy_from` para relleno/copia, `ipc/shm_channel` para anillo SPSC, `rt/fastclock` para TSC/histograma, `rt/policy` para tiempo real duro/blando y plan de núcleos, `integrity/fec` para GF/RS, `exec/reactor` para esperas/reactores, `exec/executor` para el planificador determinista, `exec/coro_ops` para esperas corrutina, `net/raw_l2` para tramas L2 crudas Linux/macOS, `rt/tdma` para cubetas/fases TDMA y `storage/resilience` para WAL/golden image).
3. **¿Parcial?** → ampliar el módulo existente (parámetro, variante, método) conservando firmas y ABI.
4. **¿Falta?** → ubicar por tipo:
   - tipo de dominio/contrato/memoria genérica/FEC → `tux_framework_common/<capa>/`;
   - detección/sistema, algoritmo, IPC, L2 crudo (`net`), RT/TDMA, almacenamiento (`storage`), wire, exec, dispatch, plugin, backend, GPU nativo → `tux_framework/<capa>/`;
   - `max.*`, kernels MAX, inferencia → `tux_framework_gpu/<capa>/`.
5. **Registrar** el módulo en `BUILD.toml` y re-exportar en `__init__.mojo`; añadir test en `tests/<categoría>/test_<módulo>.mojo`; actualizar docs (`MANUAL-*`, `ESPECIFICACION`, este mapa).
6. **Cerrar solo tras el checklist de §3** (portabilidad Linux/macOS × todas las ISA, máximo rendimiento, resiliencia, RT determinista si aplica, pruebas/benchmarks y docs en el mismo cambio); si falta algún punto, el cambio está incompleto.

---

## 5. Pruebas y compuertas

- `pixi run check` → `check_no_malloc`, `check_abi_versions`, `check_traceability` (210 rutas + imports + modularidad + sintaxis Mojo 1.3 + confinamiento de tokens inestables `__async`/`__await`/`Coroutine` y futuros estables `async`/`await` a `exec/{executor,coro_ops}.mojo`) y `check_selective_compile` (compila `examples/map_cpu.mojo` con `--emit llvm -O3` y verifica que solo se emite lo usado: sin símbolos de cripto, CRC, IPC, wire, executor, GPU nativa, política RT, FEC, plugins, UDS, DB ni threads).
- `pixi run test` → 69 suites (`unit` 33, `kat` 6, `integration` 17, `arch` 6, `constant_time` 5, `conformance` 1, `performance` 1); las 2 suites live DB (`test_dbbridge_{mariadb,postgres}`) requieren servidor/dsn y se ejecutan vía `pixi run test-db-mysql|postgres|all` o con `TUX_FRAMEWORK_DB_LIVE=1`.
- `pixi run test-modes` → aislamiento estático + `tests/modes/{test_mojo_only,test_max_only,test_combined}.mojo`.
- `pixi run test-db` / `test-db-mysql` / `test-db-postgres` → `scripts/run-tests-db.sh` (suites DBBridge por motor; PostgreSQL requiere `DBBRIDGE_TEST_PG_DSN`).
- `pixi run bench-db` → `tools/bench/run_db_matrix.py` (`bench_db.mojo`: SELECT puntual/lote + pool; `bench_db_simd.mojo`: copias SIMD vs escalar y helpers SQL).
- `pixi run doc-gate` → `tools/ci/check_docs.py` (12 documentos obligatorios, 4 manifiestos `BUILD.toml` y docstrings de módulos DB/threads).
- `pixi run build` / `pixi run sdk` → ejemplos + driver C23 + paquete SDK.
- Suites nuevas clave: `test_ipc_shm`, `test_wire_codec`, `test_corert` (incluye helpers de protocolo y `uds_server`: listen/accept/credenciales), `test_rt_clock`, `test_rt_policy`, `test_tdma`, `test_storage_resilience`, `test_raw_l2`, `test_executor`, `test_executor_jitter`, `test_power_probe` (incluye `Logger` y `StopWatcher`), `test_power_tuning` (incluye sondas `smt_siblings`/`housekeeping_cpus`/`cgroup_*`), `test_concurrency`, `test_common`, `test_crypto_engine`, `test_aes_kat`, `test_sha_kat`, `test_drbg_kat`, `test_constant_time`.
- Benchmark: `tests/benchmark/bench_async.mojo` (submit ~13 ns/op, footprint 4/8 KiB, jitter p50/p99) y `tests/benchmark/bench_crc.mojo`, `bench_crypto.mojo`, `bench_gpu_persistent.mojo`.
- Cross-compile de referencia: `pixi run mojo build --emit llvm --target-triple {aarch64-unknown-linux-gnu,arm64-apple-macos14,riscv64-unknown-linux-gnu} <probe>.mojo`.
- **Frontera de estabilidad y migración a Structured Async:** el único bloque con `__async`/`__await` en código está en `exec/coro_ops.mojo` (marcado `[FRONTERA DE MIGRACIÓN]`); `exec/executor.mojo` sólo los documenta/consume y no puede declarar tokens. `check_traceability.py` (160 rutas) escanea código real (ignora docstrings/cadenas/comentarios), bloquea ambas familias (`__async`/`__await`/`Coroutine` y futuro `async def`/`await`), exige todos los tokens en/tras la marca, prohíbe sintaxis mixta y rechaza tokens en código de `executor.mojo`. La migración es mecánica con `python3 tools/ci/migrate_async_tokens.py --to-stable` (`--to-unstable`, `--check`, `--dry-run`, `--root`; ida/vuelta verificada, solo código). Después (opcionalmente eliminar `event_word`/`Int` si el nuevo ABI lo permite) se actualizan `check_traceability.py` y la documentación y se revalidan 53 suites, 3 modos, cross-compile IR y `bench_async`, sin tocar la API pública (`HalExecutor`, `Executor`, `Event`, `Task`, `Stream`, `CommandGraph`, `await_event`/`await_join`/`await_race`, `run_await_*`).

---

## 6. Documentación de referencia

- `docs/ESPECIFICACION-FRAMEWORK-TUX-HETEROGENEO.md` — requisitos y arquitectura (Anexos A–D).
- `docs/MANUAL-DESARROLLO-tux-framework.md` — guía de programación y contribución.
- `docs/MANUAL-FUNCIONALIDADES-tux-framework.md` — catálogo funcional completo y fichas.
- `docs/MODULARIZACION-tux-framework.md` — separación en 3 componentes, auditoría y interfaces.
- `docs/CRYPTO-PERFORMANCE-REPORT.md` — rendimiento y validación criptográfica.
- `docs/guides/{multiarch,accelerators,plugins,crypto,dbbridge}.md` — guías operativas.
- `docs/INFORME-TECNICO-IMPLEMENTACION-DBBRIDGE.md` — análisis y correspondencias de DBBridge con tux-framework.
- `docs/TAREAS-IMPLEMENTACION-DBBRIDGE.md` — plan de tareas T-001…T-503 y métricas objetivo.

> **Mantenimiento obligatorio:** todo cambio que añada, mueva, renombre o elimine un módulo, símbolo público, capa, suite o comando debe actualizar este archivo y el resto de documentación afectada en el mismo cambio.
