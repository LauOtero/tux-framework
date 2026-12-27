# Modularización de tux-framework: Mojo nativo, MAX/GPU y núcleo compartido

Este documento describe la separación modular del framework en tres componentes
con dependencias unidireccionales, sus interfaces públicas, sus manifiestos de
dependencias y los procedimientos de build/prueba para los tres modos de uso:

1. **Mojo-only** — `tux-framework` + `tux_framework_common`, sin instalar ni cargar MAX.
2. **MAX-only** — `tux_framework_gpu` + `tux_framework_common`, sin cargar la capa HAL Mojo.
3. **Combinado** — los tres componentes, con una `GpuSession` inyectada en la
   capa HAL mediante el contrato `GpuProvider`.

> **Nota de toolchain (Mojo 1.3.0):** `std.gpu` no existe; el toolchain remite a
> `max.gpu`/`max.gpu.host`/`max.gpu.sync`. Por eso todo lo que necesita GPU MAX o
> inferencia AOT vive en `src/tux_framework_gpu`, y el componente nativo
> `src/tux_framework/gpu/` usa detección y kernels SIMD propios sin importar `max.*`.

---

## 1. Estructura de carpetas

Los nombres físicos de carpeta llevan guion (`tux_framework_common`, `tux_framework_gpu`) y
**no son importables** como paquete en Mojo; cada componente expone su propia
raíz de inclusión (`-I`) con subpaquetes en `snake_case` válidos.

```text
src/
├── tux_framework_common/                  # SIN runtime: solo stdlib de Mojo
│   ├── BUILD.toml                  # manifiesto: packages, deps, interfaces
│   ├── contracts/                  # contratos de dominio y tipos compartidos
│   │   ├── __init__.mojo
│   │   ├── errors.mojo             # HalError, HalErrorKind
│   │   ├── domain.mojo             # Arch, OS, DeviceKind, Vendor, MicroArch,
│   │   │                           # BackendId, MemorySpace, MemorySpaceMask
│   │   ├── capabilities.mojo       # CapabilitySet, DeviceDescriptor, DeviceGraph
│   │   ├── tensor.mojo             # TensorDType, QuantFormat, Tensor
│   │   ├── config.mojo             # Config (auto/realtime/prefer/budget/policy)
│   │   ├── placement.mojo          # PlacementPolicy, choose_policy
│   │   ├── logging.mojo            # LogLevel, LogSink, format_log
│   │   └── gpu_iface.mojo          # GpuMeasure, GpuCalibrator, GpuBackend,
│   │                               # GpuProvider (puente HAL↔MAX)
│   ├── memory/                     # memoria runtime-agnóstica
│   │   ├── buffer.mojo             # Buffer[dtype, space]
│   │   └── arena.mojo              # Allocator, ArenaAllocator (64 B)
│   └── integrity/                  # integridad reutilizable (FEC)
│       └── fec/
│           ├── __init__.mojo
│           ├── gf256.mojo          # GF(2⁸) polinomio 0x11D
│           └── reed_solomon.mojo   # RS(10,8)/RS(16,8) Cauchy, encode/decode
│
├── tux_framework_gpu/                     # MAX: max.gpu / inferencia AOT
│   ├── BUILD.toml
│   ├── runtime/                    # ciclo de vida y calibración del backend
│   │   ├── state.mojo              # GpuState, kernels compilados, BLOCK_SIZE
│   │   ├── session.mojo            # GpuSession (implementa GpuProvider)
│   │   └── calibrate.mojo          # measure_gpu_empirical
│   ├── kernels/                    # kernels optimizados para MAX
│   │   ├── generic.mojo            # map/reduce/fused_linear genéricos
│   │   └── arch/                   # variantes por arquitectura
│   │       ├── nvidia.mojo
│   │       ├── amd.mojo
│   │       └── apple.mojo
│   ├── operators/                  # operadores generales (sin vendor)
│   │   ├── general.mojo            # scale_f32, reduce_f32, fuse_linear_f32,
│   │   │                           # scale_f32_zero_copy, *_on_state, map_buffer…
│   │   ├── plan.mojo               # LaunchPlan, plan_map, plan_reduce
│   │   └── buffer.mojo             # DeviceTensor[dtype] RAII
│   ├── inference/                  # motor de inferencia MAX (libmax)
│   │   └── engine.mojo             # MaxModel, load_model, infer, cuantización
│   └── facade/                     # API pública del componente (Tier 0/GpuSession)
│       ├── __init__.mojo           # re-exports de todo el componente
│       └── api.mojo                # sesión, tensores de dispositivo, inferencia
│
└── tux_framework/                         # HAL Mojo nativo (sin MAX)
    ├── BUILD.toml
    ├── __init__.mojo               # re-exports del paquete tux_framework
    ├── api/hal.mojo                # fachada Tier 0 (incluye discover_with_gpu…)
    ├── core/                       # runtime, telemetría
    │   ├── runtime.mojo            # Runtime (implementa GpuCalibrator)
    │   └── telemetry.mojo
    ├── sys/                        # sondas CPU/OS/hwcaps/topología + power + datapath
    ├── memory/                     # pool (BufferPool + prefault), zero-copy (DMA-BUF/UMA)
    ├── exec/                       # stream, event, task, graph, queue (MpmcQueue/SeqLock/SnapshotAB), reactor, executor, coro_ops
    ├── dispatch/                   # table, cost, fusion, registry, specialization
    ├── plugin/                     # driver_abi, hooks, loader
    ├── backend/                    # cpu_simd, plugin_bridge
    ├── crc/                        # 112 variantes CRC + CLMUL + crc32_combine
    ├── crypto/                     # AES/VAES/GHASH/SHA/DRBG
    ├── gpu/                        # ruta nativa Mojo: hw, init, kernels, driver
    ├── ipc/                        # shm_channel (ABI 0x000230 genérico), uds_client/uds_server (SCM_RIGHTS), shm_page, corert
    ├── net/                        # raw_l2 (sockets L2 crudos AF_PACKET/BPF portables)
    ├── wire/                       # pdu_codec (helpers LE + CRC-32 de dos segmentos)
    ├── storage/                    # resilience (WAL con CRC, golden image atómica)
    └── rt/                         # fastclock + sched (FIFO/CPUs/CpuList) + policy (RT duro/blando) + tdma (TokenBucket/TdmaCycle)
```

### Criterio de ubicación aplicado

| Necesidad | Componente | Motivo |
|---|---|---|
| Tipos de dominio, errores, capacidades, tensor, config, logging | `tux_framework_common/contracts` | Los usan HAL y GPU; no dependen de runtime |
| `Buffer`, `ArenaAllocator` | `tux_framework_common/memory` | Contratos de memoria sin `DeviceBuffer` de MAX |
| GF(2⁸), Reed-Solomon | `tux_framework_common/integrity` | Algoritmos puros reutilizables por cualquier consumidor (Mojo, MAX, etc.) |
| CRC (112 variantes, incluido CRC-32C) | `tux_framework/crc` | Implementación nativa del framework; no se duplica |
| Sesión/estado GPU, kernels MAX, operadores de dispositivo | `tux_framework_gpu` | Requieren `max.gpu`/`max.*` |
| Motor de inferencia AOT y `DeviceTensor` | `tux_framework_gpu/inference`, `operators/buffer` | Dependen de `libmax` y `max.gpu` |
| Kernel/planificación específicos de NVIDIA/AMD/Apple | `tux_framework_gpu/kernels/arch` | Separados de `operators` (genéricos) |
| HAL determinista, dispatch, CRC/cripto, plugin, IPC/wire/rt | `tux-framework` | Mojo puro, sin MAX |

---

## 2. Interfaces públicas entre módulos

### 2.1 Contrato HAL ↔ MAX (`contracts/gpu_iface.mojo`)

Es el único punto de acoplamiento entre los dos runtimes y evita ciclos:

```mojo
@fieldwise_init
struct GpuMeasure(Copyable, Movable, ImplicitlyCopyable):
    var available: Bool
    var accel_bw: Int     # B/s medidos
    var link_bw: Int      # B/s del enlace host↔device
    var launch_us: Int
    var sync_us: Int

trait GpuCalibrator:
    def measure_gpu(self, host_src: ImmPointer[Float32, MutUntrackedOrigin]) -> GpuMeasure: ...

trait GpuBackend:
    def gpu_available(self) -> Bool: ...
    def offload_scale_f32(self, src, dst, n: Int, factor: Float32) -> Bool: ...
    def offload_reduce_f32(self, src, n: Int) -> Optional[Float32]: ...
    def offload_fuse_linear_f32(self, src, dst, n, scale, bias) -> Bool: ...

trait GpuProvider(GpuCalibrator, GpuBackend): ...
```

- `tux_framework_gpu` **implementa** `GpuProvider` en `runtime/session.mojo` (`GpuSession`).
- `tux-framework` **consume** `GpuProvider` como parámetro genérico
  (`discover_with_gpu[G: GpuProvider]`, `scale_f32_gpu[G: GpuBackend]`,
  `reduce_f32_gpu[G: GpuBackend]`, `fuse_scale_bias_gpu[G: GpuBackend]`) sin
  importar `max.*`.
- El bound compuesto se expresa con `GpuProvider` porque Mojo 1.3 no admite
  `G: GpuBackend + GpuCalibrator`.

### 2.2 API pública de `tux_framework_common`

| Paquete | Módulos y símbolos principales |
|---|---|
| `contracts.errors` | `HalError`, `HalErrorKind` |
| `contracts.domain` | `Arch`, `OS`, `DeviceKind`, `Vendor`, `MicroArch`, `BackendId`, `MemorySpace`, `MemorySpaceMask` |
| `contracts.capabilities` | `CapabilitySet` (64 bits), `DeviceDescriptor` (`@align(64)`), `DeviceGraph`, `empty_device` |
| `contracts.tensor` | `TensorDType`, `QuantFormat`, `Tensor`, `MAX_TENSOR_RANK`, `TENSOR_NAME_BYTES` |
| `contracts.config` | `Config.auto/as_realtime/with_prefer/with_budget_ns/with_policy` |
| `contracts.placement` | `PlacementPolicy`, `choose_policy` |
| `contracts.logging` | `LogLevel`, `LogSink`, `format_log` |
| `contracts.gpu_iface` | `GpuMeasure`, `GpuCalibrator`, `GpuBackend`, `GpuProvider` |
| `memory.buffer` / `memory.arena` | `Buffer[dtype, space]`, `Allocator`, `ArenaAllocator` |
| `integrity.fec.gf256` | `gf8_mul`, `gf8_inv`, `gf8_exp`, `gf8_log`, `gf8_muladd`, `gf8_muladd_vec` |
| `integrity.fec.reed_solomon` | `rs_encode`, `rs_decode`, `cauchy_coeff`, `rs_mode_dims`, `FEC_MODE_OFF/LIGHT/ROBUST` |

### 2.3 API pública de `tux_framework_gpu` (`from facade import …`)

- **Sesión y dispositivo:** `GpuSession`, `create_session`, `gpu_available`,
  `gpu_profile`, `alloc_device_tensor`, `copy_to_device`, `copy_from_device`,
  `map_f32_device`, `reduce_f32_device`, `synchronize_device`.
- **Operadores generales:** `scale_f32`, `scale_on_state`, `scale_f32_zero_copy`,
  `reduce_f32`, `reduce_on_state`, `fuse_linear_f32`, `fuse_linear_on_state`,
  `make_device_tensor`, `map_buffer`, `reduce_buffer`, `synchronize`.
- **Planificación/perfil:** `plan_map`, `plan_reduce`, `BLOCK_SIZE`,
  `active_vendor`, `active_block_size`, `active_profile`.
- **Inferencia AOT:** `load_model`, `infer`, `MaxModel`, `inference_available`,
  `engine_status`, `detect_quantization`.
- **Subpaquetes internos:** `runtime.{state,session,calibrate}`,
  `kernels.{generic,arch}`, `operators.{general,plan,buffer}`,
  `inference.engine`, `facade.api`.

### 2.4 API pública de `tux-framework` (`from tux_framework.api.hal import …` / `tux-framework`)

- `discover`, `discover_with_gpu`, `diagnose`, `device_count`, `has_gpu`.
- `scale_f32`, `map_f32`, `reduce_f32` (CPU/KSC SIMD) y variantes GPU genéricas:
  `scale_f32_gpu`, `reduce_f32_gpu`, `fuse_scale_bias_gpu`.
- `crc32c`, `crc`, `crc_backend`, `has_crc_hw`.
- Cripto: `aes_*`, `sha256/384/512`, `hmac_*`, `crypto_self_test`, `Csprng`.
- Telemetría/calibración: `telemetry_enabled`, `stats`, `calibrate`, `Config`.
- Módulos Tier 1: `tux_framework.dispatch.*`, `tux_framework.crypto.*`, `tux_framework.crc.*`,
  `tux_framework.exec.*`, `tux_framework.plugin.*`, `tux_framework.gpu.*`, `tux_framework.ipc.*`,
  `tux_framework.wire.*`, `tux_framework.rt.*`, `tux_framework.memory.{pool,zerocopy}`.

---

## 3. Dependencias versionadas y dirección de imports

```text
        tux-framework (HAL Mojo nativo)        tux_framework_gpu (MAX)
                   │                            │
                   │                            │  max-all >=26.8.0,<27
                   ▼                            ▼
              tux_framework_common  (contracts, memory, integrity)
                   ▲                            │
                   └────────────────────────────┘
```

| Componente | Raíz `-I` | Paquetes | Dependencias permitidas | Prohibido |
|---|---|---|---|---|
| `tux_framework_common` | `src/tux_framework_common` | `contracts`, `memory`, `integrity` | `mojo >=1.3.0,<2` | `max.*`, `tux-framework` |
| `tux_framework_gpu` | `src/tux_framework_gpu` | `runtime`, `kernels`, `operators`, `inference`, `facade` | `mojo`, `max-all >=26.8.0,<27`, `tux_framework_common` | `tux-framework` |
| `tux-framework` | `src` | `tux-framework` | `mojo`, `tux_framework_common` | `max.*`, `tux_framework_gpu` |

- No hay acoplamientos circulares: `tux-framework` y `tux_framework_gpu` solo pueden importar
  `contracts.*`, `memory.*`, `integrity.*` (raíz común), nunca entre sí.
- Los manifiestos `BUILD.toml` de cada carpeta formalizan versiones, raíces de
  inclusión, paquetes e interfaces públicas.
- La dirección de dependencias se verifica en CI estático con
  `scripts/run-modes.sh` (grep de `max.*`/`tux-framework` por componente) y
  `tools/ci/check_traceability.py` (resolución de imports en las cuatro raíces).

---

## 4. Procedimientos de build y prueba por modo

### 4.1 Compilación/ejecución directa con `-I`

```bash
# Modo 1: Mojo-only (no requiere max-all ni src/tux_framework_gpu en el include path)
pixi run mojo run -I src/tux_framework_common -I src mi_programa_mojo.mojo
pixi run mojo build -I src/tux_framework_common -I src -o build/bin/app mi_programa_mojo.mojo

# Modo 2: MAX-only (no requiere src/ ni el paquete tux-framework)
pixi run mojo run -I src/tux_framework_common -I src/tux_framework_gpu mi_programa_max.mojo
pixi run mojo build -I src/tux_framework_common -I src/tux_framework_gpu -o build/bin/app_max mi_programa_max.mojo

# Modo 3: Combinado
pixi run mojo run -I src/tux_framework_common -I src/tux_framework_gpu -I src mi_programa_full.mojo
```

### 4.2 Tareas del workspace

```bash
pixi run check        # CI: no malloc, ABI 1, trazabilidad (210 rutas), modularidad y confinamiento de corrutinas
pixi run test         # 69 suites (unit, kat, integration, constant_time,
                      # conformance, arch, performance)
pixi run test-modes   # aislamiento estático + ejecución de los 3 modos
pixi run build        # ejemplos + driver C23 del plugin (usa las 3 raíces)
pixi run sdk          # empaqueta sdk/ (requiere build)
pixi run bench        # matriz de benchmarks
```

`scripts/run-tests.sh` compila/ejecuta cada suite con las tres raíces
(`-I src/tux_framework_common -I src/tux_framework_gpu -I src -I .`) y compila AOT
`test_phase3_engine.mojo` (API C de MAX). `scripts/run-modes.sh` ejecuta
`tests/modes/{test_mojo_only,test_max_only,test_combined}.mojo` con solo las
raíces que cada modo necesita.

### 4.3 Ejemplo de los tres usos

```mojo
# modo Mojo-only
from tux_framework.api.hal import discover, crc32c, scale_f32

def main() raises:
    var rt = discover()               # sin MAX involucrado
    print(rt.diagnose())
```

```mojo
# modo MAX-only
from facade import create_session, scale_on_state, load_model, infer

def main() raises:
    var gpu = create_session()        # sin importar tux-framework
    print(gpu.gpu_available())
```

```mojo
# modo combinado: sesión MAX inyectada en la capa HAL
from tux_framework.api.hal import discover_with_gpu, scale_f32_gpu
from facade import create_session

def main() raises:
    var gpu = create_session()
    var rt = discover_with_gpu(gpu, calibrate=True)
    # rt.table resuelve slots Tier.accelerator para map_f32/reduce_f32/infer
    scale_f32_gpu(gpu, src, dst, n, 2.0)
```

---

## 5. Tareas de separación ejecutadas

| Fase | Tarea | Verificación |
|---|---|---|
| 0 | Backup íntegro por SHA-256 en `.trae/backups/20261225-114100/` | 176/176 hashes coincidentes |
| 1 | Auditoría de dependencias por archivo (imports `max.*`, `tux-framework.*`, `std.*`) | Inventario en `auditoria.log` |
| 2 | Cuarentena de módulos obsoletos/duplicados (21 archivos) | SHA-256 + `CUARENTENA` en `movimientos.log` |
| 3 | Migración controlada: `tux_framework_common/*` → `src/tux_framework_common/{contracts,memory,integrity}`; `tux_framework_gpu/*` → `src/tux_framework_gpu/{runtime,kernels,operators,inference,facade}` | Registro `MOVE`/`REORGANIZADO` |
| 4 | Actualización de imports en 86 archivos (`-I` comunes + `-I .`) | `check_traceability.py`: 147 rutas, 0 errores |
| 5 | Interfaces públicas y contrato `GpuProvider` (`contracts/gpu_iface.mojo`) | Compila en los 3 modos |
| 6 | Manifiestos `BUILD.toml` por componente | Versionados y sin ciclos |
| 7 | Pruebas de modos aislados y combinados | `pixi run test-modes` → 3 modos OK |
| 8 | Pruebas de rendimiento sin sobrecarga | `tests/performance/test_modular_overhead.mojo` (4/4) |
| 9 | Documentación (este documento, README, manuales, guías) | Referencias actualizadas |

### Reutilización del Reed-Solomon de `tuxcorertd`

- Polinomio GF(2⁸) **0x11D** idéntico a `tuxcorertd___/include/hwaccel/gf_common.h`
  (`GF_POLY 0x11Du`).
- Matriz de Cauchy `cauchy_coeff(k, j, m) = gf8_inv((k + j) ^ m)` compatible con
  `src/hwaccel/hwaccel.c`; modos `FEC_MODE_OFF/LIGHT/ROBUST` → RS(10,8)/RS(16,8).
- `rs_decode` usa Gauss-Jordan en pila (`Array[UInt8, 64*128]`), sin asignación
  dinámica ni dependencia de runtime, por lo que funciona igual en Mojo y MAX.
- ABI de IPC (`ShmHeader` 64 B, `ShmRingCtrl` 128 B, `ShmSlot` 1600 B,
  versión `0x000230`) y CRC-32C mediante el motor nativo (112 variantes)
  verificados contra el daemon.
- **Interfaz genérica**: tras la auditoría de universalidad, todo lo incorporado
  usa nombres neutros y contratos abiertos (p. ej. `FEC_MODE_*`, `DEFAULT_UDS_PATH`,
  ABI SHM `v2.3`) y el código en `src/` y `tests/` no referencia proyectos
  consumidores; los valores numéricos y el layout binario se mantienen para que
  cualquier consumidor (incluido `tuxcorertd`) funcione sin cambios.

---

## 6. Pruebas y compuertas

| Prueba | Archivo | Qué valida |
|---|---|---|
| Núcleo compartido | `tests/unit/test_common.mojo` | domain/capabilities/tensor/GF/RS con kernel AVX2 y verificación |
| Códec wire genérico | `tests/unit/test_wire_codec.mojo` | Helpers LE, `crc32_ieee_two_segments` y `crc32_combine` nativos |
| IPC SHM | `tests/unit/test_ipc_shm.mojo` | offsets ABI v2.3, heartbeats, ring, copia rápida |
| Reloj RT | `tests/unit/test_rt_clock.mojo` | TSC Q32.32, calibración, histograma+spikes, watchdog |
| Sondas y scheduling | `tests/unit/test_power_probe.mojo` | kernel/governor/turbo/IRQ, aislamiento, SCHED_FIFO |
| Concurrencia/datapath | `tests/unit/test_concurrency.mojo` | MPMC Vyukov, seqlock, snapshot A/B, `simd_hash` |
| GPU nativo Mojo | `tests/unit/test_gpu_native.mojo` | detección/perfil/kernels nativos |
| GPU MAX autónomo | `tests/integration/test_tux_framework_gpu_standalone.mojo` | `facade` sin `tux-framework` |
| Motor MAX AOT | `tests/integration/test_phase3_engine.mojo` | `load_model`/`infer` (AOT) |
| Combinado | `tests/integration/test_phase3_gpu.mojo` | sesión + `discover_with_gpu` |
| Modos | `tests/modes/test_{mojo_only,max_only,combined}.mojo` | 3 include paths |
| Rendimiento | `tests/performance/test_modular_overhead.mojo` | resolve ~7 ns/op, sin sobrecarga |

Compuertas antes de cerrar un cambio:

```bash
pixi run check && pixi run test && pixi run test-modes
```

---

## 7. Afectación a determinismo, alineación y WCET

- **Determinismo:** el dispatch sigue congelándose en `Runtime.discover()` /
  `discover_with_gpu()`; `tux_framework_gpu` no introduce estado global nuevo y los
  dominios se separan por tipo (sin dispatch dinámico).
- **Alineación:** `DeviceDescriptor` y `ArenaAllocator` preservan 64 B;
  `DeviceTensor` delega en `DeviceBuffer` de `max.gpu`.
- **WCET:** la indirección estática por `-I` no añade coste en runtime; el
  presupuesto de `DispatchTable.resolve` (~7 ns/op, límite ≤ 5 µs) queda
  verificado en `tests/performance/test_modular_overhead.mojo`.

---

## 8. Auditoría de incorporaciones de `tuxcorertd` (sin duplicar el framework)

Regla aplicada: **antes de incorporar nada de `tuxcorertd___`, comprobar la base
nativa de tux-framework y reutilizarla**; los protocolos EtherTux/EtherCAT permanecen
solo en el daemon.

### 8.1 Funcionalidades nativas del framework que se mantienen y reutilizan

| Capacidad | Implementación nativa | Uso tras la auditoría |
|---|---|---|
| CRC de **112 variantes** (incluye CRC-32C, CRC-32/ISO-HDLC) | `src/tux_framework/crc/{params,engine,software,hw,clmul,catalog}.mojo` | `wire.crc32_ieee_two_segments` usa `crc_compute_alg`; la combinación GF(2) se añadió como `crc32_combine` en `engine.mojo` |
| CRC-32C por hardware/CLMUL/slicing-by-16 | `tux_framework.crc.hw`, `tux_framework.crc.software`, `tux_framework.backend.cpu_simd.crc32c` | Sustituye a las implementaciones duplicadas en `tux_framework_common` |
| Relleno/copia SIMD de buffers | `Buffer.fill` / `Buffer.copy_from` (`memory/buffer.mojo`, `vectorize`) | Se elimina `simd_zero`/`simd_copy` de `sys/datapath.mojo` |
| Reloj Q32.32, histograma y `mlockall`/afinidad | `rt/fastclock.mojo` | Se amplía in situ (no se duplica) con recíproco, estadísticos, picos y watchdog |
| Anillo SPSC lock-free | `ipc/shm_channel.mojo` | Se elimina `SpscRing` de `exec/queue.mojo` |
| Criptografía AES/GHASH/SHA/DRBG | `tux_framework/crypto/*` | AF_ALG (solo Linux) no se incorpora |
| Topología y capacidades | `sys/topology.mojo`, `sys/hwcaps.mojo` | Las sondas nuevas de kernel/energía/IRQ son complementarias |

### 8.2 Implementaciones duplicadas eliminadas

- `src/tux_framework_common/integrity/crc32c.mojo` (duplicaba CRC-32C nativo; borrado).
- `tux_framework.wire`: wrappers `crc32_ieee`, `crc32_ieee_raw`, `crc32_ieee_fold` y
  `crc32_ieee_combine` (sustituidos por `crc_compute_alg`, `crc32_combine` y
  `crc32_ieee_two_segments`).
- `tux_framework.sys.datapath`: `simd_zero` y `simd_copy` (equivalen a
  `Buffer.fill`/`Buffer.copy_from`); se conserva solo `simd_hash`, ausente en
  el framework.
- `tux_framework.exec.queue`: `SpscRing` (duplicaba el anillo SPSC de
  `ipc/shm_channel`); se conservan `MpmcQueue`, `SeqLock` y `SnapshotAB`.

### 8.3 Funcionalidades nuevas incorporadas desde `tuxcorertd` (no existían)

- **CRC:** `crc32_combine(params, crc1, crc2, len2)` en `tux_framework/crc/engine.mojo`
  (operador GF(2) para variantes CRC-32 reflejadas sobre el catálogo nativo) y
  helpers LE + `crc32_ieee_two_segments` en `tux_framework/wire/pdu_codec.mojo`.
- **IPC:** ABI SHM v2.3 (`0x000230`) con validación `>=`, lectura de
  `tsc_freq_hz`/`sync_mode`/`slot_stride`, heartbeats atómicos
  (`read_daemon_hb`/`write_client_hb`), copia de payload en bloques de 8 B y
  `sockaddr_un` correcto en macOS.
- **FEC:** tablas Cauchy RS(10,8)/RS(16,8) en `.rodata`, kernel AVX2 `vpshufb`
  (`gf8_muladd_vec`), trabajo por tiles de 256 B y verificación de paridad
  post-decode (`RS_DECODE_VERIFY`).
- **RT:** `TscClock.calibrate`, histograma con índice por recíproco (sin
  `idiv`), `min/media/desvío` y picos > 10 µs, `Watchdog`, `SCHED_FIFO`
  (`rt/sched.mojo`), CPUs online/aisladas.
- **Sondas:** `sys/power.mojo` (versión de kernel, governor, turbo, RT
  throttling, líneas IRQ) y `sys/tuning.mojo` (ajuste dinámico Linux: cgroup v2
  `cpuset`, IRQ, governor, C-states, THP, RT throttling y workqueue con estado
  previo y `restore` idempotente; sondas genéricas `cgroup_v2_available`,
  `cgroup_writable`, `smt_siblings`, `irq_affinity_cpus`,
  `cmdline_isolated_cpus`, `housekeeping_cpus`).
- **Servicios de proceso genéricos:** `sys/signals.mojo` (`StopWatcher` con
  self-pipe y `install_sigpipe_ignore`), `sys/log.mojo` (`Logger` por módulo
  con `would_emit`), `ipc/uds_server.mojo` (servidor UDS + credenciales del
  peer + `poll`/`write_all`) e `ipc/shm_page.mojo` (`ShmPage` para snapshots
  SHM), todos reutilizables por cualquier consumidor sin acoplarse a él.
- **Concurrencia:** `MpmcQueue` (Vyukov sin locks), `SeqLock`, `SnapshotAB`.
- **Datapath:** `simd_hash` determinista (incluye cola < 4 B).
- **Memoria:** `BufferPool.prefault`.
- **Net L2 crudo:** `tux_framework.net.raw_l2` (`RawL2Socket` con `AF_PACKET` en Linux
  y `/dev/bpf*` en macOS vía `openat`, filtro EtherType, `SO_TXTIME` y
  `poll(2)` acotado leyendo `revents`) para que cualquier consumidor de Ethernet
  en tiempo real lo reutilice; los protocolos EtherTux/EtherCAT viven solo en
  el proyecto consumidor. Memoria: `bpf_buf` es `List[UInt8]` perezoso que solo
  se asigna (32 KiB) al abrir BPF en macOS; `size_of[RawL2Socket]()` = 64 B en
  Linux.
- **TDMA:** `tux_framework.rt.tdma` (`TokenBucket` con recarga `UInt128` y
  `TdmaCycle` con fase sin división) como base de planificadores
  time-triggered deterministas y portables a todas las ISA sin FPU.
- **Almacenamiento resiliente:** `tux_framework.storage.resilience` (`WalWriter` con
  CRC-32C de `seq||payload`, `fsync` por lotes, `wal_replay_count`;
  `golden_save`/`golden_load` atómicos `tmp`+`fsync`+`rename`), portable
  Linux/macOS con banderas de `open` por `comptime`.
- **Descartadas razonablemente:** AF_ALG (solo Linux y solapa con la
  criptografía nativa), protocolos EtherTux/EtherCAT (viven solo en el proyecto
  consumidor), `CNTVCT_EL0`/GFNI (no verificables en el toolchain x86 de este
  entorno).
- **Estado:** las funcionalidades genéricas de IPC, FEC, wire, RT, net L2
  crudo, TDMA, almacenamiento resiliente y GPU nativa están completas y
  cubiertas por pruebas (`test_ipc_shm`, `test_common`, `test_wire_codec`,
  `test_rt_clock`, `test_tdma`, `test_storage_resilience`, `test_raw_l2`,
  `test_gpu_native`), por lo que los informes de planificación iniciales quedan
  superados por esta auditoría y por los manuales vigentes.

### 8.4 Política de tiempo real duro y blando (`tux_framework.rt.policy`)

Integración genérica de la capa de tiempo real de `tuxrt` sin duplicar el
framework:

- **Reutilizado de tux-framework:** `sys.power` (`parse_kernel_version`,
  `KERNEL_MIN_MAJOR`), `sys.fs` (`read_text_or_empty`), `rt.sched`
  (`online_cpus`, `isolated_cpus`, `set_fifo_current` y el nuevo
  `parse_cpu_list`/`CpuList` fijo) y `rt.fastclock` (`mlock_all`, `pin_to_cpu`,
  `pin_to_cpus`/`affinity_mask_for_cpus`).
- **Nuevo (adaptado y genérico):** `RtSupport` (`none`/`basic`/`realtime`/`full`),
  `RtMode` (`none`/`soft`/`hard`), `RtClass` + prioridades 1..99, `KernelRtInfo`/`detect_kernel_rt`/
  `parse_kernel_rt`, `CorePlan`/`plan_cores`, `effective_mode`, `select_cpu`,
  `RtBinding`, `bind_current`/`bind_rt`; portabilidad macOS (QoS, sin afinidad
  ni `mlockall`) y degradación `hard→soft`.
- **Broker TuxCoreRT v0.1 (promovido al framework):** `ipc/corert.mojo`
  (protocolo POD de 704 B y `CorertClient` UDS) y `rt/corert.mojo`
  (`CorertSession`: lease de núcleo aislado, `COREINFO` SMT, afinidad
  `pin_to_cpus` y `bind_rt`); reutilizable por cualquier consumidor con app
  name propio. Otros brokers/leases específicos permanecen en el consumidor.
- **Pruebas:** `tests/unit/test_rt_policy.mojo` (8 tests).

### 8.5 Motor asíncrono determinista (`tux_framework.exec`)

Implementación del motor asíncrono de ultra baja latencia en el componente
nativo (`src/tux_framework/exec/`), Linux/macOS y multiarquitectura:

- **Reutilizado de tux-framework:** `TscClock`/`LatencyHistogram`/`Watchdog`
  (`rt.fastclock`), `HalError`/`HalErrorKind`, `CapabilitySet` (`IO_URING`,
  `HYBRID_CORES`, `DMA_BUF`, `UNIFIED_MEM`), `Runtime.quarantine_device`,
  `CommandGraph` (`record`/`prepare`/`replay`/`cancel`), `Event`/`Task`/
  `Stream`, `rt.policy` (`detect_kernel_rt`/`plan_cores`/`select_cpu`/`RtClass`)
  y `pin_to_cpu`/`pin_to_cpus`.
- **Nuevo:** `exec/reactor.mojo` (intrínsecos `read_hw_cycles`/`cpu_relax`,
  `Reactor` con `io_uring` SQPOLL→`epoll`+`eventfd`→`busy` en Linux y `kqueue`
  en macOS), `exec/executor.mojo` (`trait Executor`, `HalExecutor`, anillo de
  64 `TaskSlot` `@align(64/128)`, máscaras `cttz`/`ctpop`, watchdog WCET,
  cuarentena, `constant_time`, afinidad P-Core/NUMA) y `exec/coro_ops.mojo`
  (únicos `__async`/`__await`: primitivas escalares `await_event_deterministic`,
  `await_join_array[N]`, `await_race_array[N]`, runners y fachadas síncronas
  `await_event`/`await_join`/`await_race`).
- **Adaptación al ABI de Mojo 1.3:** `__await` aplana errores a `Error` y las
  funciones con `__await` solo admiten escalares `Int`/`Bool` sin structs/
  `Array`/`UInt64`/`Int32` ni estado mutable a través de la suspensión; se
  usan tablas escalares (`event_word`/`event_words`) y resultados codificados
  en `Int` que los runners decodifican a `AwaitOutcome`, mientras las fachadas
  síncronas propagan `HalError` tipado. `Stream` añade `submit_graph_async`/
  `wait_graph_async`.
- **Compuertas:** `check_traceability.py` (160 rutas) confina `__async`/
  `__await`/`Coroutine` y los futuros `async`/`await` a `exec/executor.mojo` y
  `exec/coro_ops.mojo`; `check_no_malloc.py` vela por 0 `malloc/free`.
- **Preparación para Structured Async:** la migración está confinada al bloque
  `[FRONTERA DE MIGRACIÓN]` de `coro_ops.mojo` (`executor.mojo` sólo
  documenta/consume la API); la API pública y el resto de componentes no
  contienen tokens ni tipos de corrutina. Herramienta:
  `python3 tools/ci/migrate_async_tokens.py --to-stable` (con `--to-unstable`,
  `--check`, `--dry-run` y `--root`), que reescribe únicamente código y omite
  docstrings/cadenas/comentarios. `check_traceability.py` (160 rutas) escanea
  código real, bloquea ambas familias (`__async`/`__await`/`Coroutine` y futuro
  `async`/`await`), exige la marca de frontera con todos los tokens en/tras
  ella, prohíbe sintaxis mixta y rechaza tokens en código de `executor.mojo`.
  Al estabilizarse: ejecutar la herramienta, opcionalmente eliminar la
  codificación escalar (`event_word`/`Int` → `Event`/`HalError` tipado), quitar
  los patrones obsoletos/actualizar allowlist en `check_traceability.py` y
  revalidar 54 suites, 3 modos, cross-compile IR y `bench_async`.
- **Pruebas y benchmark:** `tests/unit/test_executor.mojo` (7 tests),
  `tests/constant_time/test_executor_jitter.mojo` (jitter `p99−p50`) y
  `tests/benchmark/bench_async.mojo` (submit ~13 ns/op, footprint 4/8 KiB,
  inicialización/jitter); cross-compile de IR para `aarch64`, `arm64-apple-
  macos14` y `riscv64`.

---

## Componente opcional `tux_framework_db` (DBBridge unificado)

`src/tux_framework_db/` incorpora la abstracción de bases de datos (informe y
plan en `docs/INFORME-TECNICO-IMPLEMENTACION-DBBRIDGE.md` y
`docs/TAREAS-IMPLEMENTACION-DBBRIDGE.md`), con `-I src` como único include
necesario (paquetes `tux_framework_db.*`).

- **Grafo:** `tux_framework_db → tux_framework + tux_framework_common`; nunca
  `max.*`, `tux_framework_gpu` ni `threads` desnudo. Cargado con `dlopen` vía
  `tux_framework.sys.dynlib` (`libsqlite3`, `libpq`, `libmariadb`); degrada con
  `DbError(Kind.unsupported)` si un motor no está disponible.
- **Fachada portable:** `dbbridge.connection` (`Connection`, `Transaction`,
  `connect`, `QueryOptions`, `RetryPolicy`, timeout determinista con `Event` +
  `Reactor.wait_flag` + `TscClock`), `dbbridge.pool` (`Pool`, `PoolRef`,
  `Lease` RAII, `PoolStats`, `Mutex`/`CondVar.timed_wait`, salud/reconexión),
  `dbbridge.core` (`DbMetrics`, `DbRtProfile`, `redact_dsn`/`redact_secrets`,
  `translate_placeholders`, `quote_identifier`, copias SIMD `bytes.mojo`).
- **Motores nativos:** `sqlite/` (caché de sentencias con `simd_hash`),
  `postgres/` (`ConnectionPool` con `Lease`/`PoolRef`/reap/recycle,
  `decode_bytea`/`encode_bytea` de reserva única), `mariadb/`
  (`secure_zero` de la contraseña en el búfer temporal).
- **Pruebas/benchmarks:** 12 suites en `tests/{unit,integration,constant_time}`
  y 2 benchmarks (`bench_db`, `bench_db_simd`), orquestados por
  `scripts/run-tests-db.sh` y `tools/bench/run_db_matrix.py`; las dos suites
  live (`test_dbbridge_{mariadb,postgres}`) requieren servidor/DSN.
