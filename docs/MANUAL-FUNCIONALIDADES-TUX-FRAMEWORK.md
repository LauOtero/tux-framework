# Manual de Funcionalidades de tux-framework

**Subsistema:** `tux-framework` · **Paquete Mojo:** `tux-framework` `0.1.0` · **ABI de plugins:** `1`
**Base tecnológica:** Mojo 1.3 · MAX 26.8 · Pixi · Python 3.12+ (tooling) · C23 (ABI de plugins)
**Ámbito:** x86_64 · ARM64 (Linux / Apple Silicon) · RISC-V 64 · LoongArch64
**Fecha:** 2026-12-24
**Estado:** Manual funcional de referencia sobre el código implementado

---

## Propósito y alcance

Este documento describe **todas las funcionalidades implementadas** en el proyecto
tux-framework (`tux-framework`): qué ofrece cada módulo, cómo se invoca, qué contratos
respeta, qué resultados produce y qué partes están completas o pendientes.

Documentos relacionados:

| Documento | Uso |
|---|---|
| [Especificación técnica](ESPECIFICACION-FRAMEWORK-TUX-HETEROGENEO.md) | Requisitos, arquitectura, decisiones, fases y anexos A–D |
| [Manual de desarrollo](MANUAL-DESARROLLO-tux-framework.md) | Guía de programación, internos, recetario y depuración para contribuir |
| [Guía multi-arquitectura](guides/multiarch.md) | Portabilidad entre ISA y sistemas operativos |
| [Guía de aceleradores](guides/accelerators.md) | Integración de GPU, NPU, FPGA, DSP y vectoriales |
| [Guía de plugins](guides/plugins.md) | ABI, manifiesto, hooks y conformidad de plugins |

Cómo leerlo:

- **Usuario de la API**: secciones [3](#f3) y [16](#f16).
- **Integrador de plugins o aceleradores**: secciones [11](#f11), [12](#f12) y [18](#f18).
- **Mantenedor**: secciones [4](#f4)–[9](#f9), [13](#f13)–[17](#f17) y [19](#f19).

---

## Índice

1. [Resumen de funcionalidades](#f1)
2. [Instalación, entorno y primeros pasos](#f2)
3. [API pública Tier 0](#f3)
4. [Modelo de dominio y capacidades](#f4)
5. [Detección y descubrimiento de hardware](#f5)
6. [Configuración y políticas de colocación](#f6)
7. [Memoria heterogénea y arenas](#f7)
8. [Ejecución asíncrona determinista](#f8)
9. [Planificación, dispatch y KSC](#f9)
10. [Kernels y operaciones CPU](#f10)
11. [Aceleración GPU e inferencia con MAX](#f11)
12. [Plugins y ABI C23](#f12)
13. [Errores y degradación segura](#f13)
14. [Programación multi-arquitectura y multi-SO](#f14)
15. [Herramientas, automatización y servidor MCP](#f15)
16. [Pruebas, KAT, validación continua y ejemplos](#f16)
17. [Catálogo de ejemplos ejecutables](#f17)
18. [Matriz de estado de funcionalidades](#f18)
19. [Referencia rápida de API y comandos](#f19)
20. [Glosario y preguntas frecuentes](#f20)
21. [Apéndice: mapa de archivos y documentación](#f21)
22. [Fichas detalladas de funcionalidades](#f22)
23. [Subsistemas de plataforma: IPC, wire, RT, concurrencia y FEC](#f23)

---

<a id="f1"></a>
## 1. Resumen de funcionalidades

| Familia funcional | Qué ofrece | Punto de entrada |
|---|---|---|
| Detección de hardware | Sondeo de CPU (x86, ARM, RISC-V, LoongArch, Apple), aceleradores y mecanismos zero-copy | `tux_framework.api.hal.discover`, `Runtime.diagnose` |
| Modelo de capacidades | Enums cerrados, máscara de capacidades de 64 bits, descriptores alineados y grafo fijo | `contracts.domain`, `contracts.capabilities` |
| Dispatch determinista | Tabla congelada con tiers y umbrales, fallback en escalera y resolución O(slots) sin asignación | `tux_framework.dispatch.table` |
| Modelo de coste | Cálculo del umbral de rentabilidad del offload y default conservador `16384` | `tux_framework.dispatch.cost` |
| Especialización de kernels | KSC con `comptime match`, `vectorize` y closures por ancho SIMD | `tux_framework.dispatch.specialization` |
| Cómputo CPU | `scale_f32` vectorizado, `scale_f32_scalar`, `sum_f32`, `crc32c` | `tux_framework.backend.cpu_simd` |
| GPU MAX 26.8 | Sesión persistente, kernels de mapa/reducción/fusión, tensores de dispositivo y degradación a CPU | `tux_framework_gpu` (`facade`, `operators.general`, `runtime.session`) |
| Inferencia MAX | Carga AOT de modelos, cuantización NVFP4/MXFP4/MXFP8, ejecución con degradación GPU→CPU y estado del subsistema | `tux_framework_gpu` (`facade.load_model`, `facade.infer`, `inference.engine`), `contracts.tensor` |
| Memoria heterogénea | `Buffer[dtype, space]` type-state, arena alineada a 64 B, DMA-BUF Linux, UMA Apple 16 KiB y envoltura GPU sin copia | `memory.*`, `tux_framework.memory.{zerocopy,pool}`, `facade.scale_f32_zero_copy` |
| Asincronía determinista | `Event`, `Task[T]`, `Stream`, `CommandGraph` ejecutable de 32 nodos con replay FIFO y slots pre-resueltos | `tux_framework.exec.*` |
| Motor asíncrono determinista | `Reactor` (`io_uring`/`epoll` Linux, `kqueue` macOS, `busy`), `HalExecutor` con anillo fijo de 64 ranuras (4/8 KiB), bitsets `cttz`/`ctpop`, watchdog WCET, cuarentena, `constant_time`, afinidad híbrida P/E y NUMA; primitivas `__async`/`__await` confinadas en `coro_ops` | `tux_framework.exec.{reactor,executor,coro_ops}` |
| Concurrencia sin bloqueo | `MpmcQueue` (Vyukov), `SeqLock`, `SnapshotAB` sobre memoria externa atómica | `tux_framework.exec.queue` |
| IPC SHM/UDS | Anillo SPSC sobre SHM ABI `0x000230` (header 64 B, ring 128 B, slot 1600 B), heartbeats, copia de payload; cliente UDS con `SCM_RIGHTS` Linux/macOS | `tux_framework.ipc.*` |
| Codec wire genérico | Helpers little-endian sin copias y CRC-32/ISO-HDLC de dos segmentos con recombinación GF(2) | `tux_framework.wire.pdu_codec` |
| Tiempo real duro/blando | `RtMode` (`none`/`soft`/`hard`), detección de kernel RT (`PREEMPT_RT`, `isolcpus`, `nohz_full`, `rcu_nocbs`), plan housekeeping/RT, prioridades por `RtClass`, enlace con degradación hard→soft; `TscClock`, `LatencyHistogram`, `Watchdog`, `mlockall`, afinidad, `SCHED_FIFO`, QoS macOS | `tux_framework.rt.*` |
| Sondas de plataforma | Kernel, governor, turbo, `sched_rt_runtime_us`, líneas IRQ y `simd_hash` | `tux_framework.sys.{power,datapath}` |
| FEC compartida | GF(2⁸) `0x11D` con kernel AVX2 `pshufb` y Reed-Solomon Cauchy RS(10,8)/RS(16,8) con verificación | `integrity.fec.*` |
| Motor asíncrono determinista | Completo | `Reactor` Linux/macOS (`io_uring→epoll→busy`, `kqueue`), `HalExecutor` (anillo 64 slots, máscaras O(1), watchdog, cuarentena, `constant_time`, afinidad P-Core/NUMA), `coro_ops` (primitivas corrutina + fachadas síncronas); submit ~13 ns/op, 0 malloc |
| Modelo de errores | `HalError` tipado y `Writable`, degradación sin abortar | `contracts.errors` |
| Plugins | Manifiesto `plugin.toml`, targets, hooks, validación ABI, puente y conformidad | `tux_framework.plugin.*`, `plugins/example` |
| ABI C23 | Cabecera `tux_framework_abi.h`, vtable `tux-frameworkDriverVTable`, driver de ejemplo y CMake | `sdk/include/tux_framework/tux_framework_abi.h` |
| Catálogo CRC | 112 variantes estándar (CRC-3 … CRC-64, incluidas CRC-15/17/21/24 no byte-aligned), motor bitwise, tabla 256 optimizada, slicing-by-16, aceleración hardware CRC-32C (multistream) y CLMUL (4 cadenas), y plan de ejecución | `tux_framework.crc.*` |
| Pruebas y calidad | 54 suites TestSuite + 3 modos de uso, 15 fixtures, KAT masivos (117 pruebas CRC), tiempo constante, 7 benchmarks y 3 compuertas CI | `tests/`, `tools/ci/` |
| Automatización y SDK | Tareas Pixi, scripts de test/build/SDK, MCP local, empaquetado y trazabilidad | `pixi.toml`, `scripts/`, `tools/` |
| Documentación y skills | Especificación, 2 manuales + guía de modularización, 4 guías, 6 diagramas fuente, 14 skills del proyecto | `docs/`, `skills/` |

---

<a id="f2"></a>
## 2. Instalación, entorno y primeros pasos

### 2.1. Requisitos

- **Pixi** con acceso a los canales `conda-forge`, `modular-community` y `max`.
- Manifiesto `pixi.toml` del workspace (proyecto `tux-framework`, versión `0.1.0`):
  - `mojo >= 1.3.0,<2`
  - `max-all >= 26.8.0,<27`
  - `python >= 3.12`
- Plataformas declaradas: `osx-arm64`, `linux-64`, `linux-aarch64`; el código
  detecta además RISC-V 64 y LoongArch64.
- Compilador C (`cc`/`gcc`/`clang`) solo para validar el driver C23 del plugin.

### 2.2. Tareas disponibles

```bash
pixi run test       # 54 suites TestSuite (scripts/run-tests.sh)
pixi run test-modes # 3 modos de uso: Mojo-only, MAX-only, combinado
pixi run check      # check_no_malloc + check_abi_versions + check_traceability + check_selective_compile (-O3)
pixi run build      # mojo build de examples/ + libtux_framework_example_driver.so
pixi run sdk        # empaqueta sdk/ (requiere build previo)
pixi run bench      # matriz de benchmarks (tools/bench/run_matrix.py)
pixi run format     # mojo format src/tux_framework src/tux_framework_common src/tux_framework_gpu examples tests plugins/example
pixi run mojo run -I src/tux_framework_common -I src/tux_framework_gpu -I src -I . archivo.mojo
```

### 2.3. Primer programa

```mojo
from tux_framework.api.hal import crc32c, device_count, diagnose, discover, reduce_f32, scale_f32

def main() raises:
    var rt = discover()
    print(diagnose(rt))
    print("dispositivos:", device_count(rt))

    var src: List[Float32] = [1.0, 2.0, 3.0, 4.0]
    var dst = List[Float32](length=len(src), fill=0.0)
    scale_f32(rt, src.unsafe_ptr(), dst.unsafe_ptr(), len(src), 2.0)
    print("dst =", dst[0], dst[1], dst[2], dst[3])

    print("suma =", reduce_f32(rt, src.unsafe_ptr(), len(src)))

    var data: List[UInt8] = [49, 50, 51, 52, 53, 54, 55, 56, 57]  # "123456789"
    print("CRC-32C =", crc32c(rt, data.unsafe_ptr(), len(data)))
```

Salida esperada (los dispositivos dependen del host):

```text
tux-framework 0.1
  os=OS.linux
  devices=2
  [0] kind=DeviceKind.cpu backend=BackendId.cpu_simd simd=32B caps=...
  [1] kind=DeviceKind.gpu backend=BackendId.cuda simd=16B caps=...
dispositivos: 2
dst = 2.0 4.0 6.0 8.0
suma = 10.0
CRC-32C = 3808858755
```

Notas de uso:

- `discover()` se ejecuta **una vez** y el `Runtime` resultante se reutiliza.
- Los imports de plugins/tests requieren `-I .` además de `-I src`.
- `scale_f32`, `reduce_f32` y `crc32c` lanzan `HalError`; el llamador debe ser
  `raises` o capturar el error.

### 2.4. Ejecutar ejemplos y pruebas concretas

```bash
pixi run mojo run -I src examples/map_cpu.mojo
pixi run mojo run -I src examples/map_gpu_max.mojo
pixi run mojo run -I src examples/crc_pipeline.mojo
pixi run mojo run -I src examples/infer_model.mojo
pixi run mojo run -I src examples/plugin_custom.mojo
pixi run mojo run -I src -I . tests/unit/test_tux-framework.mojo
pixi run mojo run -I src -I . tests/conformance/test_plugin_conformance.mojo
```

---

<a id="f3"></a>
## 3. API pública Tier 0

Archivo: `src/tux_framework/api/hal.mojo`. Re-exportada parcialmente en
`src/tux_framework/__init__.mojo`.

### 3.1. Funciones

| Función | Firma | Semántica |
|---|---|---|
| `discover` | `discover(calibrate: Bool = False) -> Runtime` | Sondea CPU y aceleradores; construye grafo y congela la tabla de dispatch; con `calibrate=True` la reconstruye con `CostModel.measure_empirical` |
| `discover_with_gpu` | `discover_with_gpu[G: GpuProvider](mut gpu: G, calibrate: Bool = False) -> Runtime` | Modo combinado: descubre con el backend GPU dado y habilita slots `Tier.accelerator` (incluido `OpId.infer`) si está disponible |
| `diagnose` | `diagnose(rt: Runtime) -> String` | Informe determinista de SO, número de dispositivos, kind, backend, SIMD y capacidades |
| `device_count` | `device_count(rt: Runtime) -> Int` | Número de dispositivos registrados en `rt.graph` |
| `has_gpu` | `has_gpu(rt: Runtime) -> Bool` | `True` si el grafo contiene un dispositivo GPU sano |
| `scale_f32` | `scale_f32(mut rt, src: ImmPointer[Float32, _], dst: MutPointer[Float32, _], n: Int, factor: Float32 = 2.0) raises HalError` | Calcula `dst[i] = src[i] * factor` en CPU SIMD (Tier 0 no depende de MAX); registra telemetría si está compilada |
| `scale_f32_gpu` | `scale_f32_gpu[G: GpuBackend](mut rt, mut gpu: G, src, dst, n, factor = 2.0) raises HalError` | Offload GPU según la tabla con degradación a CPU SIMD si el proveedor devuelve `False` o el slot no es acelerador |
| `reduce_f32` | `reduce_f32(mut rt, src: ImmPointer[Float32, _], n: Int) raises HalError -> Float32` | Suma secuencial determinista de `n` elementos Float32 en CPU; registra telemetría si está compilada |
| `reduce_f32_gpu` | `reduce_f32_gpu[G: GpuBackend](mut rt, mut gpu: G, src, n) raises HalError -> Float32` | Suma con offload GPU determinista y fallback determinista a CPU |
| `crc32c` | `crc32c(mut rt, src: ImmPointer[UInt8, _], n: Int) raises HalError -> UInt32` | CRC-32C (Castagnoli) de `n` bytes por la ruta del plan; registra telemetría si está compilada |
| `stats` | `stats(rt: Runtime) -> String` | Informe de telemetría (`calls`, `fallbacks`, `bytes`, `cycles`) o aviso de desactivada |
| `telemetry_enabled` | `telemetry_enabled(rt: Runtime) -> Bool` | `True` si el binario se compiló con `-Dtux_framework_TELEMETRY=true` |
| `calibrate` | `calibrate(mut rt: Runtime) -> CostModel` | Ejecuta el micro-benchmark empírico acotado y devuelve el `CostModel` medido |
| `load_model`¹ | `load_model(path: String, allow_accelerator: Bool = True) raises HalError -> MaxModel` | Carga un artefacto AOT MEF/`.m`, con degradación GPU/NPU→CPU y detección de cuantización |
| `infer`¹ | `infer(mut model: MaxModel, inputs: Span[Tensor, ...]) raises HalError -> List[Tensor]` | Ejecuta el grafo y devuelve vistas de salida sobre la arena del modelo |

¹ En el componente `tux_framework_gpu` (`from facade import ...`); la capa HAL Mojo no
importa MAX y recibe el proveedor por `GpuProvider`.

Contrato de argumentos:

| Condición | Comportamiento |
|---|---|
| `n < 0` en `scale_f32`, `reduce_f32`, `crc32c` | Lanza `HalError` con `kind=invalid_argument` |
| `n == 0` | `scale_f32` no escribe; `reduce_f32` devuelve `0.0`; `crc32c` devuelve `0` |
| `n > 0` | Ejecuta el plan (CPU SIMD o GPU si el slot y umbral lo permiten) |

### 3.2. `Config`

`Config` es un struct inmutable por valor para expresar preferencias de
planificación. Campos: `policy: PlacementPolicy`, `prefer: BackendId`,
`budget_ns: UInt32`, `realtime: Bool`.

| Método | Efecto | Valor resultante |
|---|---|---|
| `Config.auto()` | Configuración por defecto | `policy=auto`, `prefer=unknown`, `budget_ns=0`, `realtime=False` |
| `with_policy(policy)` | Devuelve copia con política | Campo `policy` actualizado |
| `with_budget_ns(ns)` | Devuelve copia con presupuesto WCET | Campo `budget_ns` actualizado |
| `as_realtime()` | Modo tiempo real | `realtime=True` y `policy=staging` |

```mojo
from tux_framework.api.hal import Config
from contracts.placement import PlacementPolicy

var cfg = Config.auto()
var timed = cfg.with_budget_ns(5000)
var rt_cfg = cfg.as_realtime()
var staged = cfg.with_policy(PlacementPolicy.staging)
```

> **Estado actual:** `Config` está implementado y probado
> (`tests/integration/test_fallback.mojo`), pero las operaciones Tier 0 aún no
> reciben `Config` como parámetro; actúa como contrato de configuración Tier 1
> para el planificador y las pruebas. Ver [§18](#f18).

### 3.3. Uso con errores

```mojo
from tux_framework.api.hal import discover, scale_f32
from contracts.errors import HalError, HalErrorKind

def ejecutar() raises:
    var rt = discover()
    var src: List[Float32] = [1.0, 2.0]
    var dst = List[Float32](length=2, fill=0.0)
    try:
        scale_f32(rt, src.unsafe_ptr(), dst.unsafe_ptr(), -1, 2.0)
    except HalError as error:
        if error.kind == HalErrorKind.invalid_argument:
            print("entrada invalida:", error)
        else:
            raise error^
```

---

<a id="f4"></a>
## 4. Modelo de dominio y capacidades

Archivos: `src/tux_framework_common/contracts/domain.mojo`, `src/tux_framework_common/contracts/capabilities.mojo`.

### 4.1. Enums de dominio

Todos conforman `Equatable, ImplicitlyCopyable, Writable` (salvo los enums de
dispatch `OpId`/`Tier`, que conforman `Equatable, ImplicitlyCopyable`).

| Enum | Casos |
|---|---|
| `Arch` | `x86_64`, `arm64`, `riscv64`, `loongarch64`, `unknown` |
| `OS` | `linux`, `macos`, `other` |
| `DeviceKind` | `cpu`, `gpu`, `fpga`, `dsp`, `accelerator` |
| `Vendor` | `intel`, `amd`, `hygon`, `zhaoxin`, `apple`, `hisilicon`, `phytium`, `rockchip`, `allwinner`, `broadcom`, `nvidia`, `qualcomm`, `mediatek`, `samsung`, `ampere`, `nxp`, `ti`, `loongson`, `spacemit`, `sophgo`, `starfive`, `thead`, `unknown` |
| `MicroArch` | `generic`, `intel_haswell_broadwell`, `intel_skylake_comet`, `intel_alder_raptor`, `intel_meteor_arrow_lunar`, `amd_zen3`, `amd_zen4`, `amd_zen5`, `apple_m_series`, `rockchip_rk3588`, `rockchip_rk3576`, `arm_cortex_a76`, `riscv_x100`, `unknown` |
| `BackendId` | `software`, `cpu_simd`, `cuda`, `rocm`, `level_zero`, `metal`, `vaapi`, `video_toolbox`, `rkmpp`, `v4l2_stateless`, `cedrus`, `nvdec`, `cann`, `sophon`, `opencl`, `xrt`, `unknown` |
| `MemorySpace` | `host`, `device`, `managed`, `pinned`, `dmabuf`, `shared_virtual` |

### 4.2. `MemorySpaceMask`

`@fieldwise_init struct MemorySpaceMask(Copyable, Movable, ImplicitlyCopyable)`
con campo `bits: UInt32`.

| Constante | Bit |
|---|---|
| `HOST` | `1 << 0` |
| `DEVICE` | `1 << 1` |
| `MANAGED` | `1 << 2` |
| `PINNED` | `1 << 3` |
| `DMABUF` | `1 << 4` |
| `SHARED_VIRTUAL` | `1 << 5` |

Métodos: `has(mask) -> Bool`, `join(other: UInt32) -> MemorySpaceMask`,
`without(mask) -> MemorySpaceMask`.

### 4.3. `CapabilitySet`

Struct sobre `bits: UInt64` con `has(cap)`, `add(cap)`, `join(other)`,
`without(cap)`, todos `@inline(.always)`.

| Grupo | Constantes (bit) |
|---|---|
| ISA vectorial/matricial | `AVX` (0), `AVX2` (1), `AVX512` (2), `AVX10` (3), `AMX` (4), `NEON` (5), `SVE` (6), `SVE2` (7), `SME` (8), `RVV` (9), `LSX` (10), `LASX` (11), `FP64` (12), `CRC32_HW` (13), `PCLMUL` (14), `PMULL` (15) |
| Aceleradores | `GPU_COMPUTE` (16), `NPU` (17), `FPGA` (18), `DSP` (19) |
| Sistema | `DMA_BUF` (24), `UNIFIED_MEM` (25), `IO_URING` (26), `HYBRID_CORES` (27) |

### 4.4. `DeviceDescriptor`

`@fieldwise_init @align(64) struct DeviceDescriptor(Copyable, Movable, ImplicitlyCopyable)`:

| Campo | Tipo | Uso |
|---|---|---|
| `id` | `UInt32` | Índice en el grafo |
| `kind` | `DeviceKind` | CPU, GPU, FPGA, DSP o acelerador |
| `arch` | `Arch` | Arquitectura de la CPU asociada |
| `vendor`, `uarch` | `Vendor`, `MicroArch` | Fabricante y microarquitectura |
| `backend` | `BackendId` | Backend preferente |
| `caps` | `CapabilitySet` | Capacidades detectadas |
| `simd_bytes`, `cache_line` | `Int` | Ancho vectorial y línea de caché (64 B, 128 B en Apple) |
| `mem_spaces` | `UInt32` | Máscara de espacios de memoria |
| `memory_bytes` | `UInt64` | Memoria del dispositivo (0 si no se mide) |
| `mem_bandwidth_gbps`, `compute_gflops` | `UInt16` | Parámetros de coste declarativos |
| `numa_node` | `Int16` | Nodo NUMA |
| `healthy` | `Bool` | Dispositivo utilizable |

Método `optimal_width[dtype: DType](self) -> Int` =
`max(self.simd_bytes // size_of[dtype](), 1)`.
`empty_device()` devuelve un descriptor neutro (`healthy=False`).

### 4.5. `DeviceGraph`

Colección fija (`MAX_DEVICES = 8`) de descriptores:

| Método | Comportamiento |
|---|---|
| `add(mut self, dev)` | Inserta si hay hueco; si está lleno, ignora silenciosamente |
| `len()`, `get(i)` | Longitud y acceso seguro (`get` fuera de rango devuelve `empty_device()`) |
| `has_kind(kind)` | `True` si existe un dispositivo sano de ese tipo |
| `preferred(kind)` | Primer dispositivo sano del tipo; si no, primera CPU; si no, descriptor vacío |
| `first_cpu()`, `first_accelerator()` | Atajos deterministas |

```mojo
from contracts.capabilities import CapabilitySet, DeviceGraph, empty_device
from contracts.domain import Arch, DeviceKind

var graph = DeviceGraph()
var cpu = empty_device()
cpu.kind = DeviceKind.cpu
cpu.arch = Arch.x86_64
cpu.healthy = true
cpu.simd_bytes = 32
graph.add(cpu)
print(graph.first_cpu().optimal_width[DType.float32]())  # 8
```

---

<a id="f5"></a>
## 5. Detección y descubrimiento de hardware

### 5.1. `Runtime`

Archivo: `src/tux_framework/core/runtime.mojo`.

```mojo
@fieldwise_init
struct Runtime(Copyable, Movable):
    var graph: DeviceGraph
    var table: DispatchTable
    var cost: CostModel
    var os: OS
    var ready: Bool
```

Métodos:

| Método | Comportamiento |
|---|---|
| `Runtime.discover() -> Runtime` | Descubre CPU y aceleradores, detecta zero-copy/io_uring y construye la tabla congelada |
| `refresh(mut self)` | Reejecuta `discover()` y sustituye grafo, tabla, coste, SO y estado |
| `diagnose() -> String` | Genera el informe textual |

### 5.2. Flujo de `discover()`

1. `_discover_cpu()` construye el descriptor CPU según el objetivo de compilación.
2. `ZeroCopyInfo.probe()` añade `DMA_BUF` y/o `UNIFIED_MEM` y actualiza `mem_spaces`.
3. Se consulta `/proc/sys/kernel/io_uring_disabled`: si existe y empieza por `"0"`,
   se añade `IO_URING`.
4. `_probe_accelerators()` agrega GPU/NPU/FPGA/DSP al grafo.
5. `_build_table()` registra slots, calcula el umbral GPU y llama a `freeze()`.
6. Devuelve `Runtime(..., ready=True)` con `OS.linux` o `OS.macos`.

### 5.3. Sondas por arquitectura

| Objetivo | Función | Fuente real | Resultado |
|---|---|---|---|
| x86_64 | `probe_x86(mut desc)` y `probe_x86_text(desc, cpuinfo)` (`sys/cpuid.mojo`) | `/proc/cpuinfo` | Vendor (`AuthenticAMD`, `GenuineIntel`, `HygonGenuine`, `Zhaoxin`/`Shanghai`), familia/modelo, flags AVX/AVX2/AVX-512/AVX10/AMX, `CRC32_HW` si `sse4_2`, `PCLMUL` si `pclmulqdq`, SIMD 16/32/64 B y `BackendId.cpu_simd` si hay AVX |
| ARM64 | `probe_arm(mut desc, compat, cpuinfo)` (`sys/devicetree.mojo`) | Device Tree + `/proc/cpuinfo` | `NEON` base; `SVE`/`SVE2` si aparecen; `CRC32_HW` si `crc32`; `PMULL` si `pmull`; `DT_RULES` fija vendor/uarch/backend/caps |
| RISC-V 64 | `probe_riscv(mut desc, cpuinfo)` | `/proc/cpuinfo` | Vendor (spacemit, sophgo, starfive, thead), `RVV` si aparece `rv64gcv`, `rvv` o `vector`; reglas DT de RISC-V |
| LoongArch64 | `probe_loongarch(mut desc, cpuinfo)` | `/proc/cpuinfo` | `Vendor.loongson`, `LSX`/`LASX`, SIMD 16/32 B |
| macOS / Apple Silicon | rama `is_macos()` de `_discover_cpu()` + `probe_arm` con regla Apple | `CompilationTarget` + Device Tree | `arm64`, `Vendor.apple`, `apple_m_series`, `metal`, `NEON`, `UNIFIED_MEM`, `CRC32_HW`, `PMULL`, caché 128 B |

Heurísticas x86 de microarquitectura (`probe_x86`):

- Intel (`family == 6`): `model >= 0xAA` → Meteor/Arrow/Lunar; `>= 0x97` →
  Alder/Raptor; `>= 0x7D` → Skylake/Comet; `>= 0x3C` → Haswell/Broadwell.
- AMD: familia `0x1A` → Zen 5; `0x19` con `model >= 0x60` → Zen 4, si no Zen 3;
  otras familias → `generic`.
- `HYBRID_CORES` se añade por topología real (`Topology.probe()`: sysfs
  `cpu_core`/`cpu_atom` o asimetría de `cpu_capacity`, `hw.nperflevels` en macOS).

Reglas Device Tree (`DT_RULES`, 21 entradas, recorridas con `comptime for`):

| Patrón `compatible`/cpuinfo | Vendor / MicroArch | Backend |
|---|---|---|
| `apple,` | Apple / `apple_m_series` | `metal` |
| `hisilicon,` | HiSilicon / `generic` | `cann` |
| `rockchip,rk3588` | Rockchip / `rockchip_rk3588` | `rkmpp` |
| `rockchip,rk3576` | Rockchip / `rockchip_rk3576` | `v4l2_stateless` |
| `rockchip,rk356` | Rockchip / `rockchip_rk3588` | `rkmpp` |
| `sun55i`, `sun50i` | Allwinner / `generic` | `cedrus` |
| `bcm2712` | Broadcom / `arm_cortex_a76` | `v4l2_stateless` |
| `bcm2711` | Broadcom / `generic` | `software` |
| `tegra` | NVIDIA / `generic` | `nvdec` |
| `qcom,` | Qualcomm / `generic` | `v4l2_stateless` |
| `mediatek,` | MediaTek / `generic` | `v4l2_stateless` |
| `samsung,exynos` | Samsung / `generic` | `v4l2_stateless` |
| `ampere,` | Ampere / `generic` | `software` |
| `fsl,imx` | NXP / `generic` | `v4l2_stateless` |
| `ti,k3` | TI / `generic` | `v4l2_stateless` |
| `spacemit,` | SpacemiT / `riscv_x100` | `cpu_simd` |
| `sophgo,` | SOPHGO / `generic` | `sophon` |
| `starfive,` | StarFive / `generic` | `cpu_simd` |
| `thead,` | T-Head / `generic` | `cpu_simd` |
| `loongson,` | Loongson / `generic` | `cpu_simd` |

Cada regla añade sus capacidades (NEON, SVE/SVE2, NPU, DMA-BUF, UNIFIED_MEM,
GPU_COMPUTE, HYBRID_CORES, RVV, LSX/LASX según plataforma).

Las sondas ARM/RISC-V/LoongArch reciben cadenas, por lo que se prueban con
fixtures en `tests/fixtures/` sin hardware real.

### 5.4. Descubrimiento de aceleradores

`_probe_accelerators()` (Linux):

| Clase | Condición | Vendor / Backend | Capacidad añadida |
|---|---|---|---|
| GPU NVIDIA | `/dev/nvidia0` o `/proc/driver/nvidia/version` | NVIDIA / `cuda` | `GPU_COMPUTE` |
| GPU AMD | `/dev/kfd` | AMD / `rocm` | `GPU_COMPUTE` |
| GPU DRM genérica | `/dev/dri/renderD128` | unknown / `level_zero` | `GPU_COMPUTE` |
| GPU macOS | `CompilationTarget.is_macos()` y `has_accelerator()` | Apple / `metal` | `GPU_COMPUTE` |
| NPU Huawei | `/dev/davinci0` | HiSilicon / `cann` | `NPU` |
| NPU SOPHGO | `/dev/bm-tpu0` | SOPHGO / `sophon` | `NPU` |
| NPU genérica | `/dev/accel/accel0` | unknown / `unknown` | `NPU` |
| FPGA | `/sys/class/fpga` o `/sys/class/fpga0` | unknown / `opencl` | `FPGA` |
| DSP Qualcomm | `/dev/fastrpc-cdsp` o `/dev/fastrpc-sdsp` | Qualcomm / `unknown` | `DSP` |

Todos los aceleradores heredan las capacidades CPU, usan `simd_bytes=16`,
`cache_line=64`, y espacios `DEVICE | MANAGED` (+ `DMABUF` si la CPU lo soporta).

### 5.5. Zero-copy y diagnóstico

`ZeroCopyInfo.probe()` (`src/tux_framework/memory/zerocopy.mojo`) devuelve:

- `dma_buf_available`: `/dev/dma_heap/system` existe y se puede abrir (`open`/`close`).
- `unified_available`: `True` solo en compilación macOS (`CompilationTarget.is_macos()`).
- `kind()` selecciona `ZeroCopyKind.dmabuf`, `unified` o `none`.

Formato de `diagnose(rt)`:

```text
tux-framework 0.1
  os=OS.linux
  devices=2
  [0] kind=DeviceKind.cpu backend=BackendId.cpu_simd simd=32B caps=...
  [1] kind=DeviceKind.gpu backend=BackendId.cuda simd=16B caps=...
```

`Runtime.refresh()` se invoca con `var rt`:

```mojo
from tux_framework.api.hal import discover

def main() raises:
    var rt = discover()
    rt.refresh()
```

### 5.6. Sondas nativas y topología (Fase V)

- x86_64: `probe_x86_native` ejecuta `CPUID` con `std.sys.inlined_assembly`
  (leaf 0/1/7/7.1/0x24: vendor, familia/modelo, AVX/AVX2/AVX-512/AVX10, AMX,
  AES-NI/VAES/VPCLMULQDQ, SHA-NI/SHA512, SSE4.2); `probe_x86` complementa con
  `/proc/cpuinfo` como respaldo.
- ARM64 Linux: `detect_arm_hwcaps_native` llama `getauxval(AT_HWCAP/AT_HWCAP2)`
  y decodifica NEON, AES, PMULL, SHA2/SHA3/SHA512, CRC32, DotProd, SVE/SVE2 y
  SME (`parse_arm_hwcaps` puro para fixtures).
- RISC-V Linux: `detect_riscv_hwcaps_native` invoca `syscall(258)` con
  `RISCV_HWPROBE_KEY_IMA_EXT_0=4` y decodifica RVV, Zbc, Zkne/Zknd, Zknh y Zvbc
  (`parse_riscv_hwprobe_ima_ext_0`).
- LoongArch64 Linux: `detect_loongarch_hwcaps_native` lee `getauxval(AT_HWCAP)`
  (LSX/LASX/CRC32) y lo une a `/proc/cpuinfo`.
- macOS: `sysctl` (`hw.optional.arm.FEAT_SHA512/SHA3/DotProd/SME` y
  `machdep.cpu.*` en Intel) con respaldo por `CompilationTarget`.
- Topología (`sys/topology.mojo`): L1d (`cache/index0/size`), L2 (`index2`),
  L3 (`index3`), NUMA (`node/online`), híbridos (`cpu_core`/`cpu_atom` o
  `cpu_capacity`), VRAM (`mem_info_vram_total`) y `/proc/meminfo`; en macOS
  `hw.l1dcachesize`, `hw.l2cachesize`, `hw.l3cachesize`, `hw.memsize` y
  `hw.nperflevels`. `Runtime.discover()` rellena `l1/l2/l3_cache_bytes`,
  `numa_nodes`, `memory_bytes` y `HYBRID_CORES`.
- No se leen PCI ni afinidad NUMA por dispositivo; el modelo de memoria
  compartida se cubre en §7.

---

<a id="f6"></a>
## 6. Configuración y políticas de colocación

`PlacementPolicy` (`src/tux_framework_common/contracts/placement.mojo`):

| Caso | Significado |
|---|---|
| `auto` | Sin preferencia explícita (valor de `Config.auto()`) |
| `managed` | Memoria gestionada/unificada entre host y dispositivo |
| `zerocopy` | Compartición sin copia (DMA-BUF) |
| `staging` | Copia por buffers intermedios; determinista para tiempo real |
| `device_resident` | Residencia completa en dispositivo |

`choose_policy(available: UInt32, realtime: Bool) -> PlacementPolicy`:

```text
realtime == True                    -> staging
realtime == False y MANAGED         -> managed
realtime == False y DMABUF          -> zerocopy
resto                               -> staging
```

`choose_policy` no selecciona `auto` ni `device_resident`: son valores de
configuración/preferencia del usuario, no resultados de la heurística.

`Config` ([§3.2](#f3)) transporta `policy`, `prefer`, `budget_ns` y `realtime`.
Su consumo por parte de `discover()`/`scale_f32` está pendiente (ver [§18](#f18)).

---

<a id="f7"></a>
## 7. Memoria heterogénea y arenas

### 7.1. `Buffer[dtype, space]`

Archivo: `src/tux_framework_common/memory/buffer.mojo`. El espacio de memoria es un parámetro
de compilación (`type-state`): el tipo impide mezclar espacios.

```mojo
struct Buffer[dtype: DType, space: MemorySpace](Movable):
    var _ptr: MutPointer[Scalar[Self.dtype], MutUntrackedOrigin]
    var _len: Int
    var _version: UInt32
```

| Método | Firma / efecto |
|---|---|
| `__init__(out self, ptr, len, version=0)` | Vue no propietaria sobre memoria ya asignada |
| `unsafe_ptr()` | `MutPointer[Scalar[Self.dtype], MutUntrackedOrigin]` |
| `len()` | Número de elementos |
| `memory_space()` | Devuelve el parámetro `Self.space` |
| `version()`, `bump_version()` | Versión lógica para dependencias asíncronas |
| `copy_from(src: ImmPointer[...])` | Copia con cargas/almacenes SIMD vectorizados (`unroll_factor=4`) y cola escalar |
| `fill(value: Scalar[Self.dtype])` | Rellena con splat SIMD vectorizado y cola escalar |

Ejemplo verificado:

```mojo
from contracts.domain import MemorySpace
from memory.arena import ArenaAllocator

def ejemplo() raises:
    var arena = ArenaAllocator(capacity=4096, alignment=64)
    var buf = arena.allocate_buffer[DType.float32, MemorySpace.host](len=16)
    buf.fill(1.0)
    buf.unsafe_ptr().unsafe_store(0, Float32(2.5))
    print(buf.len(), buf.memory_space(), buf.version())   # 16 MemorySpace.host 0
    buf.bump_version()
    print(buf.version())                                   # 1
    print(arena.used_bytes())                              # 64
```

### 7.2. `ArenaAllocator`

Archivo: `src/tux_framework_common/memory/arena.mojo`. Arena *bump* determinista sobre
`Allocation[UInt8]` (`std.memory.alloc`), alineación por defecto 64 B.

```mojo
trait Allocator:
    def allocate(mut self, bytes: Int, align: Int) raises HalError -> MutPointer[UInt8, MutUntrackedOrigin]: ...
    def deallocate(self, ptr: MutPointer[UInt8, MutUntrackedOrigin]) -> None: ...
```

| Método | Comportamiento |
|---|---|
| `ArenaAllocator(capacity, alignment=64)` | Reserva un `Allocation[UInt8, alignment=64 B]` propio (base alineada a 64 B) |
| `allocate(mut self, bytes, align) raises HalError` | Rechaza `bytes < 0` (`invalid_argument`); calcula `next = align_up(offset, max(align, self._align))` con `_align >= 64`; si no cabe, `HalErrorKind.out_of_memory` |
| `deallocate(ptr)` | No-op: liberación colectiva |
| `allocate_buffer[dtype, space](len) raises HalError` | Reserva `len * size_of[dtype]()` bytes alineados y devuelve `Buffer` con versión 0 |
| `used_bytes()`, `capacity_bytes()` | Estado de la arena |
| `__deinit__(deinit self)` | Llama a `dealloc(self._storage^)` |

Ejemplo de agotamiento:

```mojo
from memory.arena import ArenaAllocator
from contracts.errors import HalError, HalErrorKind

def probar() raises:
    var arena = ArenaAllocator(capacity=64, alignment=64)
    try:
        _ = arena.allocate(bytes=128, align=64)
    except HalError as error:
        print(error.kind == HalErrorKind.out_of_memory)  # True
```

### 7.3. Políticas y zero-copy

- `PlacementPolicy` y `choose_policy` en [§6](#f6).
- `ZeroCopyInfo` en [§5.5](#f5).
- `DmaBufAllocator` (Linux): `open` + `ioctl(DMA_HEAP_IOCTL_ALLOC)` +
  `mmap(MAP_SHARED)`; expone `fd()` compartible, `ptr()`, `len()`,
  `capacity_bytes()`, `begin_cpu_access()`/`end_cpu_access()` (`DMA_BUF_IOCTL_SYNC`)
  y `to_buffer`. Si el heap no es accesible degrada a `mmap` anónimo.
- `UnifiedAppleAllocator`: memoria alineada a 16 KiB (página de Apple Silicon)
  con `to_buffer` sobre `MemorySpace.managed`.
- `Buffer.is_shared_memory()` distingue vistas `dmabuf`/`managed`.
- `scale_f32_zero_copy` envuelve punteros de estos asignadores con
  `DeviceContext.wrap_host_memory` y ejecuta el kernel sin staging; devuelve
  `False` si el dispositivo no soporta el envolvimiento.
- Reglas de alineación: `DeviceDescriptor` está `@align(64)`; la arena alinea
  por defecto a 64 B; `MemorySpaceMask` propaga espacios a descriptores.

### 7.4. BufferPool intrusivo (F4)

`src/tux_framework/memory/pool.mojo`: `BufferPool(slot_bytes, num_slots=64)` reserva
en construcción un bloque contiguo con `Allocation` alineado a `POOL_ALIGN`
(64 B Linux, 128 B Apple Silicon); cada slot ocupa `slot_stride =
align_up(slot_bytes, POOL_ALIGN)`. Los huecos se gestionan con una pila
intrusiva `Array[Int16, MAX_POOL_SLOTS]` y `_top`:

- `acquire()`/`try_acquire()`: O(1), sin syscalls; `acquire()` lanza
  `out_of_memory` si está agotado.
- `release(ptr)`: valida offset/estrón y pertenencia (devuelve `False` para
  punteros ajenos o doble liberación); la pila es LIFO determinista.
- `acquire_buffer[dtype, space](len)` / `release_buffer(buf)` devuelven vistas
  `Buffer` validadas contra `slot_bytes`.
- `reset()` restablece todos los slots; `__deinit__` hace `dealloc` del bloque.
- Orden de adquisición inicial determinista (slot 0 primero); tras liberar,
  LIFO. Sin `malloc` en operación ni fragmentación.

### 7.5. Límites actuales de memoria

- `Buffer` es una vista no propietaria sobre punteros mutables; `DmaBufAllocator`
  y `UnifiedAppleAllocator` son los propietarios RAII de la memoria compartida.
- El fd DMA-BUF se expone para consumidores externos (V4L2/RKMPP/GPU); MAX 26.8
  no expone aún importación de fd en su API de host, por lo que el backend GPU
  usa `wrap_host_memory` para zero-copy y conserva el staging como fallback.
- `ArenaAllocator` usa `alloc`/`dealloc` de `std.memory` solo en construcción y
  destrucción; no hay `malloc`/`free` en rutas de ejecución.
- El backend GPU crea `HostBuffer`/`DeviceBuffer` MAX para sus propias
  operaciones, además de envolver memoria compartida.

---

<a id="f8"></a>
## 8. Ejecución asíncrona determinista

Archivos: `src/tux_framework/exec/`. El modelo es determinista y síncrono: las
operaciones se completan de forma controlada, sin hilos ni colas reales.

### 8.1. `Event`

```mojo
@fieldwise_init
struct Event(Copyable, Movable, ImplicitlyCopyable):
    var _ready: Bool
```

| Método | Semántica |
|---|---|
| `query() -> Bool` | Estado actual |
| `wait()` | No bloquea en el backend síncrono |
| `record()`, `signal()` | Marcan el evento como listo |
| `Event.completed()` | Evento listo (`True`) |
| `Event.pending()` | Evento no listo (`False`) |

### 8.2. `Task[T]`

Restricción `T: Copyable & Defaultable & Deinitable`; campos `_value: Self.T`,
`_ready: Bool`.

| Método | Semántica |
|---|---|
| `ready() -> Bool` | Si el resultado está disponible |
| `wait(mut self) raises HalError -> Self.T` | Devuelve copia del valor; si no está lista lanza `HalErrorKind.timeout` |
| `cancel(mut self) -> Bool` | Si estaba pendiente la marca lista y devuelve `True`; si ya estaba lista, `False` |
| `Task.completed(value)` / `Task.pending(value)` | Factorías |

### 8.3. `Stream`

Campos `device_id: Int32`, `pending: Int`.

| Método | Semántica |
|---|---|
| `__init__(out self, device_id: Int32 = -1)` | Inicializa `pending = 0` |
| `enqueue_event(mut self) -> Event` | Incrementa `pending` y devuelve evento completado |
| `wait(self, ev: Event)` | Acepta el evento (no bloquea) |
| `synchronize(mut self)` | Reinicia `pending = 0` |
| `capture(mut self) -> CommandGraph` | Devuelve grafo vacío asociado al `device_id` |
| `enqueue_graph(mut graph, rt) raises HalError -> Event` | Reproduce el grafo y devuelve evento completado |
| `submit_graph(mut graph, rt) raises HalError -> Task[Int]` | Reproduce el grafo y devuelve tarea con nº de nodos |
| `cancel(mut self) -> Bool` | Descarta `pending` (estado consistente) |

### 8.4. `CommandGraph`

`CommandNode` (copiable): `op: OpId`, `src_addr: UInt64`, `dst_addr: UInt64`,
`count: Int`, `scalar_arg: Float32`. `CommandGraph` es `Movable` y contiene
`_nodes: Array[CommandNode, 32]`, `_slots: Array[DispatchSlot, 32]`, `_len` y
`_prepared`.

| Método | Semántica |
|---|---|
| `__init__(device_id: Int32 = -1)` | Crea un grafo vacío |
| `record(node) raises HalError` | Añade un nodo; `count<0` → `invalid_argument`; lleno → `out_of_memory` ("grafo lleno (32 nodos)") |
| `count() -> Int` | Número de nodos grabados |
| `node(index) raises HalError -> CommandNode` | Acceso validado a un nodo |
| `prepare(rt)` | Resuelve `DispatchSlot` de cada nodo una sola vez |
| `replay(rt) raises HalError -> Int` | Ejecuta en orden FIFO sobre slots pre-resueltos y devuelve nodos ejecutados |
| `cancel() -> Bool` | Descarta nodos pendientes (`True` si había) y deja el grafo reutilizable |
| `is_prepared() -> Bool` | Indica si los slots ya están resueltos |

Operaciones soportadas en `replay`: `map_f32` y `generic` (`dst[i] =
src[i] * scalar_arg`, GPU por `scale_on_state` si el slot es
acelerador, con fallback CPU), `reduce_f32` (suma en `dst_addr` como Float32),
`crc32c`/`crc` (CRC-32C en `dst_addr` como UInt32) y `infer` (lanza
`not_supported`). Direcciones nulas o `count<0` → `invalid_argument`.

Ejemplo:

```mojo
from std.memory import unsafe_stack_allocation
from tux_framework.core.runtime import Runtime
from tux_framework.core.telemetry import ENABLE_TELEMETRY, Telemetry, TelemetrySnapshot
from tux_framework.dispatch.table import OpId
from tux_framework.exec.graph import CommandNode
from tux_framework.exec.stream import Stream
from tux_framework.exec.task import Task

def main() raises:
    var rt = Runtime.discover()
    var src = unsafe_stack_allocation[4, Float32]()
    var dst = unsafe_stack_allocation[4, Float32]()
    src.unsafe_store(0, 2.0)

    var stream = Stream(device_id=2)
    var graph = stream.capture()
    graph.record(
        CommandNode(OpId.map_f32, UInt64(Int(src)), UInt64(Int(dst)), 4, 2.0)
    )
    print(graph.replay(rt), dst.unsafe_load(0))  # 1 4.0
    var task = stream.submit_graph(graph, rt)
    print(task.wait())                           # 1
```

### 8.5. Límites actuales de asincronía

- No hay hilos, `parallelize` ni colas de dispositivo reales; los tipos son
  abstracciones deterministas para contratos y futuras integraciones.
- `Stream.pending` es un contador lógico; `synchronize()` lo reinicia.
- `Task.wait()` devuelve copia; no hay cancelación cooperativa en vuelo.
- `CommandGraph` ejecuta de forma síncrona en el hilo llamador y no admite
  captura asíncrona de kernels GPU (`infer` no está soportado).

---

<a id="f9"></a>
## 9. Planificación, dispatch y KSC

### 9.1. Tipos de dispatch

Archivo: `src/tux_framework/dispatch/table.mojo`.

| Tipo | Definición |
|---|---|
| `OpId` | `map_f32`, `reduce_f32`, `crc32c`, `infer`, `generic` |
| `Tier` | `software` (rank 0), `cpu_simd` (rank 1), `accelerator` (rank 2) |
| `DispatchSlot` | `op`, `tier`, `backend`, `threshold: Int`, `wcet_ns: UInt32`, `enabled: Bool` |
| `DispatchTable` | `Array[DispatchSlot, 16]` + `_count` + `_frozen`; `MAX_SLOTS = 16` |

Métodos de `DispatchTable`:

| Método | Comportamiento |
|---|---|
| `add(mut self, slot)` | Añade si hay hueco (<16); si está lleno, ignora |
| `freeze(mut self)` | Marca la tabla congelada |
| `is_frozen() -> Bool` | Estado |
| `len() -> Int` | Slots registrados |
| `resolve(op, elems) -> DispatchSlot` | `@inline(.always)`; si no está congelada, `abort`; elige mejor tier con `threshold <= elems`; si ninguno, menor tier habilitado; si la op no tiene slots, fallback `software` universal |

### 9.2. Slots construidos por `Runtime.discover()`

`_build_table()` en `core/runtime.mojo`:

| Slot | Condición | Tier / Backend | Umbral |
|---|---|---|---|
| `OpId.map_f32` | siempre | `cpu_simd` / `cpu_simd` | 0 |
| `OpId.reduce_f32` | siempre | `cpu_simd` / `cpu_simd` | 0 |
| `OpId.crc32c` | siempre | `cpu_simd` / `cpu_simd` | 0 |
| `OpId.map_f32` | GPU con backend MAX (`cuda`, `rocm`, `level_zero`, `metal`) | `accelerator` / backend GPU | `cost.break_even_elements(4)` |
| `OpId.infer` | dispositivo `accelerator` o GPU con backend MAX | `accelerator` / backend preferente | 0 |

No se registran slots para `OpId.generic` ni slots de `Tier.software`; el
fallback universal de `resolve()` cubre operaciones no planificadas.

### 9.3. `CostModel`

Archivo: `src/tux_framework/dispatch/cost.mojo`.

```mojo
@fieldwise_init
struct CostModel(Copyable, Movable, ImplicitlyCopyable):
    var cpu_bw_mb_s: Int
    var accel_bw_mb_s: Int
    var link_mb_s: Int
    var launch_us: Int
    var sync_us: Int
```

`CostModel.calibrated()`: `20000`, `300000`, `12000`, `10`, `5`.

`break_even_elements(bytes_per_elem: Int = 4) -> Int`:

1. Calcula `num = accel_b * link_b - cpu_b * link_b - 2 * cpu_b * accel_b`.
2. Si `num <= 0` (el staging no deja ventaja neta), devuelve **16384** (default conservador).
3. Si `num > 0`:
   `elements = (overhead * cpu_b * accel_b * link_b) // (bpe * num)` con
   `overhead = launch_us + sync_us`, acotado a `[1024, 1_048_576]`.

Además: `estimated_cpu_us(elems, bpe=4)` y `estimated_accel_us(elems, bpe=4)`
(ancho de banda, coste de enlace 2× y overhead de lanzamiento/sincronización).

Calibración empírica (F5): `CostModel.measure_empirical[P: GpuCalibrator](mut provider)`
ejecuta un micro-benchmark acotado (< 2 ms típico; bucle CPU de 2..64 iteraciones
hasta 200 µs):

1. Mide `scale_f32_dispatch` sobre dos buffers de 128 KiB en `ArenaAllocator`
   (256 KiB de tráfico por iteración) con `perf_counter_ns` → `cpu_bw_mb_s`.
2. Consulta `provider.measure_gpu(src.as_imm()) -> GpuMeasure`. En modo
   combinado, `GpuSession` mide con `measure_gpu_empirical` sobre 64 KiB:
   sincronizaciones vacías (`sync_us`), copia host→device (`link_bw`), kernel
   `map_mul` (`launch_us`) y copia device→device (`accel_bw`). El componente
   Mojo (`Runtime`) devuelve `available=False` (no ejecuta kernels GPU).
3. La arena permanece viva durante todo el micro-benchmark (los punteros de
   `allocate_unchecked` no tienen origen rastreado y Mojo destruye la arena en
   su último uso directo).
4. Si no hay GPU (`available=False`), conserva `accel_bw_mb_s`, `link_mb_s`,
   `launch_us` y `sync_us` de `CostModel.calibrated()`.

`hal.calibrate(rt)` expone la medición y `hal.discover(calibrate=True)` la aplica
reconstruyendo `table` y `registry` con el `CostModel` resultante.

### 9.4. KSC: `specialization.mojo`

`scale_impl[policy: InlineLevel, width: Int, unroll: Int]` con `@inline(policy)`:

- Guarda `n > 0`; closure `_body[w](i)` captura `{imm dst, imm src, factor}`.
- Escribe `dst[i] = src[i] * factor` usando `unsafe_load[width=w]`/`unsafe_store[width=w]`
  y `vectorize[width, unroll_factor=unroll](n, _body)`.

`scale_f32_dispatch` o `comptime width = simd_width_of[DType.float32]()`:

| Ancho compilación | Llamada `scale_impl` | Unroll |
|---|---|---|
| 16 (AVX-512 f32) | `scale_impl[.always, 16, 2]` | 2 |
| 8 (AVX2/NEON f32) | `scale_impl[.always, 8, 4]` | 4 |
| 4 (NEON/SSE f32) | `scale_impl[.always, 4, 4]` | 4 |
| otro | `scale_impl[.always, 1, 1]` | 1 |

### 9.5. Fusión de kernels (F1): `dispatch/fusion.mojo`

`fuse_map2[dtype, F1, F2](src, dst, n, a, b, f1, f2)` aplica
`dst[i] = f2(f1(src[i], a), b)` en un único `vectorize[width, unroll_factor=4]`
(maneja la cola). `F1`/`F2` son tipos de función paramétrica
`def[w: Int](v: SIMD[dtype, w], a: Scalar[dtype]) -> SIMD[dtype, w]` y se pasan
como argumentos; las closures capturan punteros como `imm`.

- `op_scale_f32`, `op_bias_f32` y atajos `fuse_scale_bias` (CPU).
- GPU: `GpuState.fused_linear` (`fused_linear_kernel`, en `tux_framework_gpu`) se
  compila una vez en `GpuSession.create()`; `fuse_linear_on_state(state, ...)` y
  `fuse_linear_f32(...)` ejecutan `dst = src*scale + bias` y devuelven `False`
  para degradar a CPU; `fusion.fuse_scale_bias_gpu(gpu, ...)` envuelve la ruta
  del proveedor. Paridad CPU bit-exacta y GPU dentro de tolerancia IEEE-754.

### 9.6. `KernelRegistry`

Archivo: `src/tux_framework/dispatch/registry.mojo`. `MAX_KERNELS = 8`.

| Tipo/método | Comportamiento |
|---|---|
| `KernelSpec` | `op: OpId`, `required_caps: CapabilitySet`, `wcet_ns: UInt32` |
| `register(mut self, spec)` | Inserta hasta 8; si está lleno, ignora |
| `len()`, `get(i)`, `find(op)` | Acceso acotado; no encontrado → spec vacía (`wcet_ns=0`) |

> **Estado actual:** el registro es una instalación de metadatos para kernels
> con capacidades y WCET; `_build_table()` todavía no lo consulta. Ver [§18](#f18).

### 9.7. Telemetría de coste cero (F2): `core/telemetry.mojo`

`comptime ENABLE_TELEMETRY = get_defined_bool["tux_framework_TELEMETRY", False]()`.
Sin `-Dtux_framework_TELEMETRY=true`, `TELEMETRY_BUCKETS`, `TELEMETRY_OPS` y
`TELEMETRY_META` valen 0: los `Array[UInt64, 0]` no ocupan bytes,
`size_of[Telemetry]() == 0`, `begin_cycles()`/`elapsed_cycles()` se pliegan a 0
y `Telemetry.record()` no emite código.

Con el flag habilitado:

- `Telemetry` almacena en `Runtime.telemetry` (no hay variables globales):
  - `calls[6 × 3 × 17]` indexado por `(OpId, Tier, BackendId)`;
  - `fallbacks[6]` por `OpId` (degradaciones acelerador → CPU);
  - `meta[3]`: ciclos acumulados, bytes procesados y llamadas totales.
- `_read_cycles()` usa `rdtsc` en x86 (`std.sys.inlined_assembly`) y
  `perf_counter_ns()` en el resto.
- `TelemetrySnapshot` (con `@fieldwise_init`) expone `calls_for(op, tier,
  backend)`, `total_calls()`, `total_fallbacks()`, `total_cycles()`,
  `total_bytes()` y `format()`; `Telemetry.snapshot()`, `reset()` y `format()`.
- La fachada `hal.scale_f32/map_f32/reduce_f32/crc/crc32c` (que ahora reciben
  `mut rt`) miden `begin_cycles()`/`elapsed_cycles()` y registran `(op, tier,
  backend, bytes, ciclos, fallback)`; si el plan pide GPU y falla, se registra
  la llamada efectiva en CPU SIMD con `fallback=True`.
- `hal.stats(rt)` devuelve el informe y `hal.telemetry_enabled(rt)` el estado.
- Impacto: sin flag, 0 bytes y 0 ns; con flag, un `rdtsc` y tres incrementos
  por operación de frontera. La prueba `tests/integration/test_telemetry.mojo`
  se ejecuta con `-Dtux_framework_TELEMETRY=true` (caso especial en `run-tests.sh`) y
  `test_telemetry_zero_cost_by_default` en `unit/test_tux-framework.mojo` verifica el
  modo apagado.

---

<a id="f10"></a>
## 10. Kernels y operaciones CPU

Archivo: `src/tux_framework/backend/cpu_simd.mojo`.

| Función | Firma | Notas |
|---|---|---|
| `scale_f32` | `scale_f32(src, dst, n, factor=2.0)` | `@inline(.always)`; delega en `scale_f32_dispatch` |
| `scale_f32_scalar` | `scale_f32_scalar(src, dst, n, factor)` | Referencia escalar para KAT y benchmarks |
| `sum_f32` | `sum_f32(src, n) -> Float32` | Reducción secuencial determinista |
| `crc32c` | `crc32c(src: ImmPointer[UInt8, _], n: Int, init: UInt32 = 0xFFFFFFFF, xorout: UInt32 = 0xFFFFFFFF) -> UInt32` | CRC-32C bitwise reflejado, polinomio `0x82F63B78` |

### 10.1. Valores KAT de CRC-32C

| Entrada | `init` / `xorout` | Resultado |
|---|---|---|
| `"123456789"` | `0xFFFFFFFF` / `0xFFFFFFFF` | `0xE3069283` (`3808858755`) |
| vacío | `0xFFFFFFFF` / `0xFFFFFFFF` | `0x00000000` |
| `"The quick brown fox jumps over the lazy dog"` | estándar | `0x22620404` |
| `"tux-framework"` | estándar | `0x2C42E4AA` |
| `"123456789"` | `0xFFFFFFFF` / `0` | `0x1CF96D7C` |

### 10.2. Rendimiento de referencia

Mediciones en host AMD Ryzen 7 4800H (Mojo 1.3):

- `scale_f32` KSC: ~63 GB/s; escalar: ~16–22 GB/s (speedup ~2,9–4×).
- `DispatchTable.resolve`: ~8 ns/op.
- Matriz reproducible con `pixi run bench`.

### 10.3. Catálogo CRC completo (Mojo)

El catálogo Mojo (`.mojo`, `src/tux_framework/crc/`) implementa **las 112 variantes
estándar de 3 a 64 bits** del catálogo CRC RevEng (actualizado 2024-12-11):
CRC-3/4/5/6/7, CRC-8 (20), CRC-10/11/12/13/14/15, CRC-16 (31), CRC-17/21,
CRC-24 (8, incluidas FlexRay-A/B, LTE-A/B, OpenPGP), CRC-30/31, CRC-32 (12,
incluidas ISO-HDLC, iSCSI, AUTOSAR, MPEG-2, BZIP2) y CRC-64 (7). Queda excluida
CRC-82/DARC por exceder el registro `UInt64` del motor.

| Módulo | Contenido |
|---|---|
| `src/tux_framework/crc/params.mojo` | `CrcParams`, `width_mask` |
| `src/tux_framework/crc/engine.mojo` | `crc_compute` (bitwise sin ramas), `crc_compute_table` (tabla 256), `crc_compute_auto`, `crc_validate_params`, `crc_compute_checked`, `is_crc32c_reflected`, `is_crc32_ieee_reflected`, `reflected_init32`, `crc32_combine` |
| `src/tux_framework/crc/software.mojo` | Tablas slicing-by-16 precomputadas en `.rodata` (`global_constant`, 16 KiB por polinomio) para CRC-32C e IEEE; `crc32c_slicing8`/`crc32_ieee_slicing8` (nombres históricos, núcleo de 16 B) |
| `src/tux_framework/crc/hw.mojo` | Aceleración CRC-32C por hardware (`llvm.x86.sse42.crc32.*` / `llvm.aarch64.crc32*`), dual/multistream GF(2) con tablas de chunks de 2 bits (16 KiB), `CrcPath` (`hardware`, `clmul`), `CrcPlan`, `crc32c_hardware`, `crc_compute_plan`, `crc_compute_alg_plan`, `crc_compute_named_plan` |
| `src/tux_framework/crc/clmul.mojo` | Folding CLMUL genérico 16 B/iter (`PCLMULQDQ` x86 / `PMULL` ARM64), 4 cadenas independientes (64 B/grupo) y reducción con `K64 = x^64 mod P`: `clmul_available_compiled`, `clmul_supported_params`, `crc_compute_clmul`, `crc_compute_clmul_alg` para cualquier ancho 1..64 con polinomio impar |
| `src/tux_framework/crc/catalog.mojo` | `CrcAlgorithm` (112 casos), `CRC_COUNT`, `all_crc_algorithms`, `crc_name`, `crc_params`, `crc_clmul_constants`, `crc_fold_constants`, `crc_k64`, `crc_winit`, `crc_find`, `crc_compute_alg` (optimizado), `crc_compute_alg_table`, `crc_compute_named` |
| `tools/crcgen/crc_catalog.csv` | Fuente autoritativa: nombre, ancho, poly, init, refin, refout, xorout, check |
| `tools/crcgen/generate_mojo_crc.py` | Generador determinista que valida cada KAT y emite catálogo (constantes CLMUL `x^128..x^576 mod P`, `K64` y `W0`) + tests |
| `tests/kat/test_crc_catalog_kat.mojo` | 117 pruebas: una KAT por variante + metadatos, tabla, alias, vacío y cruce CRC-32C |
| `tests/unit/test_crc_engine.mojo` | 9 pruebas: validación, slicing-by-16, planes, init personalizado, hardware dual/multistream condicional, determinismo y equivalencia CLMUL para las 112 variantes y familias de protocolo |
| `tests/constant_time/test_crc_engine_ct.mojo` | 3 pruebas: independencia de contenido por ruta (bitwise, slicing-by-16, hardware, CLMUL) y reporte de p99 |
| `tests/benchmark/bench_crc.mojo` | Benchmark de throughput y ciclos TSC/op: CRC-32C hardware vs slicing-by-16 vs tabla vs bitwise y familias de protocolo CLMUL vs software |

Uso rápido (catálogo software):

```mojo
from tux_framework.crc.catalog import CrcAlgorithm, crc_compute_alg, crc_compute_named

var data: List[UInt8] = [49, 50, 51, 52, 53, 54, 55, 56, 57]  # "123456789"
var crc_modbus = crc_compute_alg(CrcAlgorithm.crc_16_modbus, data.unsafe_ptr(), len(data))
var crc_openpgp = crc_compute_named("CRC-24/OPENPGP", data.unsafe_ptr(), len(data))
```

Uso con plan de ejecución y aceleración hardware/SIMD automática:

```mojo
import tux_framework.api.hal as hal
from tux_framework.crc.catalog import CrcAlgorithm, crc_params
from tux_framework.crc.hw import CrcPlan, crc_compute_plan

var rt = hal.discover()                      # detecta CRC32_HW/PCLMUL/PMULL y congela
var plan = CrcPlan.from_caps(rt.graph.first_cpu().caps)
var params = crc_params(CrcAlgorithm.crc_32_iscsi)
var got = crc_compute_plan(plan, params, data.unsafe_ptr(), len(data))
print(hal.crc_backend(rt), got == UInt64(0xE3069283))
# Cualquier variante del catálogo según la CPU detectada:
var modbus = hal.crc(rt, CrcAlgorithm.crc_16_modbus, data.unsafe_ptr(), len(data))
```

Parámetros oficiales y vectores KAT de las 112 variantes: ver la tabla completa
en [§22.42](#f22-42). Reglas técnicas:

- `poly` se expresa en representación normal; `refin` refleja cada byte de
  entrada; `refout` refleja el registro al final; `xorout` es la máscara final.
- La ruta bitwise (`crc_compute`) es sin ramas dependientes del contenido y
  soporta cualquier ancho 1..64; con parámetros fuera de rango devuelve `0` sin
  leer memoria. La validación estricta de frontera usa `crc_validate_params` y
  `crc_compute_checked`.
- La ruta de tabla (`crc_compute_table`) aplica anchos múltiplos de 8 y
  construye su tabla de 256 entradas en pila (2 KiB) en cada llamada.
- `crc_compute_auto` usa slicing-by-16 precomputado para CRC-32C y
  CRC-32/ISO-HDLC reflejados, tabla para otros anchos byte-alineados con
  `n >= 512` (construida por duplicación en ~255 pasos) y bitwise en caso
  contrario. `crc_compute_alg` delega en `crc_compute_auto` (ruta software).
- La detección la realiza `Runtime.discover()` una sola vez:
  `/proc/cpuinfo` con `sse4_2`/`pclmulqdq` (x86_64), `crc32`/`pmull` (ARM64) y
  Apple Silicon por su ISA ARM64 base; se componen `CapabilitySet.CRC32_HW`,
  `PCLMUL` y `PMULL`. `CrcPlan.from_caps` congela la ruta:
  `CrcPath.hardware` si `CRC32_HW` está compilada y presente; si no
  `CrcPath.clmul` si hay `PCLMUL`/`PMULL`; si no `CrcPath.slicing8`.
- Todo CRC del catálogo con polinomio impar (los 112) se acelera con folding
  CLMUL (`PCLMULQDQ` x86 / `PMULL` ARM64, 4 cadenas independientes de 16 B =
  64 B/grupo) en la ruta `hardware`/`clmul`; `crc_compute_alg_plan` usa
  constantes precomputadas por variante (`crc_clmul_constants`, `crc_k64`,
  `crc_winit`) generadas en `catalog.mojo`, y reduce el estado de 128 bits con
  plegados `K64` para anchos <= 48. Para entradas menores que el umbral
  (`n < 16`, `n < 32` en anchos > 32; `n < 1024` para CRC-32/32C con
  slicing-by-16) se usa la ruta software óptima.
- La ruta hardware x86 usa la instrucción CRC32 de SSE4.2 (`llvm.x86.sse42.crc32.*`);
  ARM64 usa `llvm.aarch64.crc32x/b`. Solo se materializa si el objetivo de
  compilación tiene la extensión; un build genérico (`--target-cpu=x86-64`)
  elimina el código hardware y mantiene el fallback software.
- La ruta hardware CRC-32C usa dos flujos independientes para `n >= 512` y
  cuatro flujos para `n >= 1024`, combinados con las matrices GF(2)
  precomputadas en `.rodata` (64 potencias × 16 chunks de 2 bits = 16 KiB, 16
  accesos por aplicación), rompiendo la dependencia serial de la instrucción.
- La instrucción CRC32 (SSE4.2/ARM CRC32) se usa para CRC-32C reflejados
  (`width=32`, `poly=0x1EDC6F41`, `refin=true`, `refout=true`); en el mismo
  plan `hardware` cualquier otra variante usa folding CLMUL. El resultado
  canónico con `init` no simétrico se obtiene reflejando `init` a estado
  reflejado (`reflected_init32`) para CRC-32C, o por el dominio desplazado
  `W = reg * x^-w mod P` en CLMUL.
- Para tiempo constante estricto se usa `CrcPlan.constant_time()` (bitwise sin
  ramas), hardware o CLMUL; slicing-by-16 tiene un número fijo de operaciones
  pero sus accesos a tabla dependen del contenido (caché L1). CLMUL no usa
  tablas indexadas por datos ni ramas por contenido. Todas las rutas son
  deterministas, sin asignación dinámica ni consultas al sistema en caliente.
- Benchmark reproducible y mediciones de ciclos: `pixi run bench` incluye
  `tests/benchmark/bench_crc.mojo`; detalle y cifras en [§22.62](#f22-62).
  Los artefactos C heredados (`tests/kat/test_crc_kat.c`, etc.) permanecen como
  legado y no forman parte del paquete Mojo ni de `scripts/run-tests.sh`.

---

<a id="f11"></a>
## 11. Aceleración GPU e inferencia con MAX (`tux_framework_gpu`)

Todo lo que depende de MAX vive en `src/tux_framework_gpu/` (raíz `-I src/tux_framework_gpu`):
`runtime/` (estado y sesión), `kernels/` (genéricos + perfiles por arquitectura),
`operators/` (operadores generales, planes y `DeviceTensor`), `inference/`
(motor AOT) y `facade` (API pública). No importa `tux-framework`; el puente con la capa
HAL es el trait `GpuProvider` de `contracts.gpu_iface`. Estructura y build de
los tres modos en [MODULARIZACION-tux-framework.md](MODULARIZACION-tux-framework.md).

### 11.1. Sesión, estado y operadores (`runtime/`, `operators/`)

| Función | Firma | Semántica |
|---|---|---|
| `GpuSession.create` | `create() -> GpuSession` | Compila `GpuState`: `DeviceContext` + `generic_map_kernel[.float32, _op_mul]`, `reduce_partial_kernel`, `reduce_final_kernel` |
| `gpu_available` | `gpu_available() -> Bool` | Crea una sesión y sincroniza en `try/except`; nunca lanza |
| `scale_on_state` | `(state, src, dst, n, factor) -> Bool` | Usa el estado persistente con staging host→device→host |
| `reduce_on_state` | `(state, src, n) -> Optional[Float32]` | Suma determinista en GPU (warp + shared + parciales) |
| `scale_f32` | `(src, dst, n, factor) -> Bool` | Ruta autocontenida (crea estado si hace falta) |
| `alloc_device_tensor[dtype]` | `(session, n) raises HalError -> DeviceTensor[dtype]` | Reserva `DeviceBuffer[dtype]` persistente con RAII |
| `map_buffer` | `(state, src, dst, factor) -> Bool` | Encola mapa sobre tensores residentes (sin sincronizar) |
| `reduce_buffer` | `(state, src) -> Optional[Float32]` | Reduce un tensor residente |
| `synchronize` | `(state) -> Bool` | Sincroniza el stream del contexto persistente |
| `measure_gpu_empirical` | `(state, host_src) raises -> GpuMeasure` | Mide ancho de banda y latencias para el modelo de coste |

Kernel genérico de mapa:

```mojo
def generic_map_kernel[
    dtype: DType,
    op: def(Scalar[dtype], Scalar[dtype]) thin -> Scalar[dtype],
](
    src: MutPointer[Scalar[dtype], MutUntrackedOrigin],
    dst: MutPointer[Scalar[dtype], MutUntrackedOrigin],
    n: Int32,
    arg: Scalar[dtype],
):
    var i = Int32(block_idx.x * block_dim.x + thread_idx.x)
    guard i < n else:
        return
    dst.unsafe_store(Int(i), op(src.unsafe_load(Int(i)), arg))
```

La reducción usa `warp.sum` y `unsafe_stack_allocation[..., address_space=.shared]`
con `barrier()`: fase 1 escribe `partials[block]` (un acumulador por chunk) y
fase 2 reduce los parciales en un bloque con orden fijo. Sin atomics ni orden
dependiente del planificador.

Requisitos de MAX 26.8 que el adaptador respeta:

- Punteros de buffer de dispositivo como `MutPointer`/`ImmPointer`.
- Escalares `DevicePassable` (`Int32`, `Uint32`, `Float32`); `Int`/`UInt` fallan.
- Índice global con `thread_idx`, `block_idx`, `block_dim`.
- `grid_dim`/`block_dim` como `Int` o tupla; no se usa `Dim(...)`.
- `enqueue_copy` admite puntero host directo (`enqueue_copy(d_buf, src_ptr)` y
  `enqueue_copy(dst_ptr, d_buf)`) sin `HostBuffer` intermedio.
- Kernels precompilados en `GpuState` con `type_of(...compile_function[...]())`;
  se lanzan con `enqueue_function(st.map_mul, d_src, d_dst, Int32(n), arg, ...)`.
- `synchronize()` tras copias/lanzamientos en las rutas que devuelven datos.

Flujo de degradación:

1. `scale_f32`/`map_f32` (Tier 0) resuelve `OpId.map_f32` con `elems = n`.
2. En modo combinado, si el slot es `accelerator`, no hay `cfg.realtime` y la
   `GpuSession` está disponible, `hal.scale_f32_gpu(gpu, ...)` delega en
   `GpuSession.offload_scale_f32` (que usa `scale_on_state`).
3. Si el offload devuelve `True`, termina; si no (o sin proveedor), ejecuta
   `cpu_simd.scale_f32(...)`.
4. `hal.reduce_f32_gpu(gpu, ...)` delega en `offload_reduce_f32`; el fallback
   CPU es bit-idéntico a `cpu_simd.sum_f32`. La GPU es determinista pero puede
   diferir por asociatividad Float32 (medido ~0,7 % a 1M).

Rendimiento medido (1M Float32, `bench_gpu_persistent`): mapa host persistente
~3,3 ms vs ~3,6 ms legacy (dominado por copias PCIe); cadena de 8 mapas en
tensores de dispositivo ~0,77 ms/op vs ~3,3 ms/op con staging host (~4,4×);
reduce GPU ~1,6 ms vs CPU ~1,1 ms (el staging domina). La corrección nunca
depende del rendimiento: la degradación a CPU garantiza el resultado.

### 11.2. Inferencia (`src/tux_framework_gpu/inference/engine.mojo`, `facade`)

| Función | Retorno | Comportamiento |
|---|---|---|
| `inference_available() -> Bool` | `True` si el binario es AOT y `libmax` es localizable | Indica si el motor MAX puede cargarse |
| `engine_status() -> String` | `"max.engine: listo (...)"`, `"max.engine: no disponible en JIT ..."` o sin `libmax` | Estado legible |
| `load_model(path, allow_accelerator=True)` | `MaxModel` | Compila e inicializa el MEF con `M_compileModelSync`/`M_initModel`; degrada a host si falla el acelerador |
| `MaxModel.infer(inputs)` / `infer(model, inputs)` | `List[Tensor]` | Ejecuta con `M_executeModelSync`, copia salidas de dispositivo y las deposita en la arena propia |
| `detect_quantization(path)` | `QuantFormat` | Heurística por marcadores (`f4e2m1`+`e8m0` MXFP4, `f4e2m1` NVFP4, `f8e4m3`/`f8e5m2`/`e8m0` MXFP8) |

`facade` re-exporta la API del motor (`from facade import load_model, infer,
inference_available, engine_status, detect_quantization, MaxModel`). La capa HAL
Mojo no importa MAX: en modo combinado se inyecta una `GpuSession` en
`hal.discover_with_gpu(gpu)`. `Tensor` (`contracts.tensor`) es un descriptor
`ImplicitlyCopyable` con dtype, forma fija de 8 ejes, puntero, numel y nombre.

Notas operativas:

- El JIT de Mojo y `libmax` registran opciones LLVM duplicadas: la inferencia
  debe compilarse con `mojo build` (AOT) y ejecutarse bajo Pixi.
- `MaxModel.__deinit__` vacía los globals de KGEN antes de liberar contexto y
  modelo compilado (sus destructores apuntan a código del modelo); sin ello,
  el teardown de Mojo provoca un fallo de segmento al salir.
- Las vistas `Tensor` devueltas por `infer` son válidas mientras el modelo
  viva: el destructor ASAP de Mojo puede liberar la arena si no se usa después.

### 11.3. Límites actuales de GPU e inferencia

- El adaptador GPU implementa mapa genérico y reducción determinista con
  contexto persistente y tensores de dispositivo; no hay gestión de streams/eventos
  GPU múltiples ni captura asíncrona de kernels en `CommandGraph` (su replay es
  síncrono y FIFO sobre slots pre-resueltos).
- Las rutas sobre punteros host siguen haciendo staging host↔device por
  llamada; para memoria compartida existe `DmaBufAllocator`/`UnifiedAppleAllocator`
  + `scale_f32_zero_copy` (`wrap_host_memory`, sin copia).
- El motor de inferencia (`inference/engine.mojo`) carga artefactos AOT y
  ejecuta con degradación GPU→CPU; el motor no expone streaming incremental.
- La detección de NPU/FPGA/DSP es de dispositivo; no hay backend de ejecución
  para esas clases (solo registran capacidad y dispositivo).

<a id="f12"></a>
## 12. Plugins y ABI C23

### 12.1. Anatomía de un plugin

`plugins/example/`:

| Archivo | Función |
|---|---|
| `plugin.toml` | Manifiesto: `name=example-accelerator`, `abi_version=1`, `kind=accelerator`, `backend=opencl`, `wcet_ns=50000` |
| `targets.mojo` | Constantes: `TARGET_NAME`, `TARGET_TRIPLE`, `TARGET_KIND`, `TARGET_BACKEND`, `SHARED_MEMORY_BYTES=65536` |
| `hooks.mojo` | `HOOKS_VERSION=1`, `ExampleHooks(PluginHooks, Copyable, Movable)`, `make_hooks()` |
| `csrc/driver_shim.c` | Implementación C23 funcional de `tux-frameworkDriverVTable` (arena estática 64 KiB, sin malloc) y getter `tux_framework_example_vtable()` |
| `CMakeLists.txt` | C23 obligatorio, `-Wall -Wextra -Werror -Wpedantic`, include a `sdk/include` |

### 12.2. Carga y validación

`src/tux_framework/plugin/loader.mojo`: `load_manifest(path: String) raises HalError -> PluginManifest`.

- Campos de `PluginManifest`: `name: String`, `abi_version: Int`, `kind: DeviceKind`,
  `backend: BackendId`, `wcet_ns: UInt32`, `library: String`, `entry_symbol: String`.
- Parsea líneas `name=`, `abi_version=`, `kind=`, `backend=`, `wcet_ns=`,
  `library=`, `entry_symbol=`.
- `kind`: `gpu`, `fpga`, `dsp`, `accelerator`; cualquier otro valor → `cpu`.
- `backend` reconocidos: `cuda`, `rocm`, `level_zero`, `metal`, `vaapi`, `rkmpp`,
  `v4l2_stateless`, `cedrus`, `nvdec`, `cann`, `sophon`, `opencl`, `xrt`,
  `cpu_simd`; el resto → `unknown`.
- Si `abi_version != tux_framework_ABI_VERSION` (1), lanza `HalErrorKind.plugin_load_failed`.
- Cualquier error de E/S o de parseo (`Path.read_text`, `Int(String)`) se
  convierte en `HalErrorKind.plugin_load_failed`.

`resolve_library_path(library)` resuelve el nombre a `lib<name>.so` (Linux) o
`lib<name>.dylib` (macOS) mediante `CompilationTarget`, buscando en
`build/lib/` y `sdk/lib/`; una ruta con `/` se usa explícitamente completando
la extensión. Un `library` vacío lanza `plugin_load_failed`.

`src/tux_framework/backend/plugin_bridge.mojo`:

```mojo
@fieldwise_init
struct PluginBridge(Copyable, Movable):
    var manifest: PluginManifest
    var validated: Bool

    @staticmethod
    def open(manifest_path: String) raises HalError -> PluginBridge: ...
    @inline(.always)
    def is_ready(self) -> Bool: ...

struct PluginBackend(Movable):
    var manifest: PluginManifest
    var healthy: Bool
    var device_count: UInt32
    # _handle: OwnedDLHandle (RAII), _vtable_addr, _driver_addr

    @staticmethod
    def load(manifest_path: String) raises HalError -> PluginBackend: ...
    def is_healthy(self) -> Bool: ...
    def is_loaded(self) -> Bool: ...
    def self_test(self) -> Bool: ...
```

`PluginBackend.load` abre la biblioteca con `OwnedDLHandle`, resuelve
`entry_symbol`, valida la vtable (entradas nulas → no saludable), invoca
`probe()` y ejecuta un KAT inicial de contexto/cola/memoria/copia/eventos. Los
fallos estructurales lanzan `plugin_load_failed`; sin dispositivo o con KAT
fallido queda `healthy=False` (fallback a CPU). `__deinit__` invoca `destroy()`
y libera el handle.

`PluginInfo` (`manifest`, `loaded`, `healthy`) existe en `plugin/driver_abi.mojo`
como contrato de resumen.

### 12.3. Hooks

`src/tux_framework/plugin/hooks.mojo`:

```mojo
trait PluginHooks:
    def device_kind(self) -> DeviceKind: ...
    def backend(self) -> BackendId: ...
    def hooks_version(self) -> Int: ...
```

Implementaciones: `GenericHooks` + `default_generic_hooks()` en el núcleo y
`ExampleHooks` + `make_hooks()` en `plugins/example/hooks.mojo`.

### 12.4. ABI C23

Cabecera canónica: `sdk/include/tux_framework/tux_framework_abi.h`.

- `#define tux_framework_ABI_VERSION 1u`
- Tipos: `tux-frameworkDriver` (opaco), `tux-frameworkDriverVTable`, `tux-frameworkVTableGetter`.

| Entrada de `tux-frameworkDriverVTable` | Firma |
|---|---|
| `name`, `device_count` | `const char *`, `uint32_t` |
| `probe` | `int (*)(tux-frameworkDriver **out)` |
| `context_create` | `int (*)(tux-frameworkDriver *d, uint32_t dev, void **ctx)` |
| `queue_create` | `int (*)(void *ctx, bool async, void **q)` |
| `mem_alloc` | `int (*)(void *ctx, size_t bytes, void **ptr)` |
| `mem_free` | `int (*)(void *ctx, void *ptr)` |
| `mem_copy` | `int (*)(void *q, void *dst, const void *src, size_t bytes)` |
| `kernel_launch` | `int (*)(void *q, const void *func, void **args, uint32_t nargs)` |
| `event_create` | `int (*)(void *q, void **ev)` |
| `event_sync` | `int (*)(void *ev)` |
| `event_query` | `int (*)(void *ev, bool *ready)` |
| `destroy` | `void (*)(tux-frameworkDriver *d)` |

Reglas C23:

- Prohibido `malloc`, `calloc`, `realloc`, `free`, `aligned_alloc`, `posix_memalign`.
- Compilar con `-std=c23 -Wall -Wextra -Werror -Wpedantic`.
- Devolver códigos `int` (0 éxito, negativo error); sin abortar ni bloqueos.
- Función interna `static`, getter exportado; parámetros no usados con `(void)param;`.
- Include relative `#include "tux_framework/tux_framework_abi.h"` con `-I sdk/include`.

Comprobación:

```bash
cc -std=c23 -Wall -Wextra -Werror -Wpedantic \
   -I sdk/include -fsyntax-only plugins/example/csrc/driver_shim.c
```

### 12.5. Conformidad y versión ABI

`tests/conformance/test_plugin_conformance.mojo` valida:

- Manifiesto del ejemplo contra `TARGET_*`, `tux_framework_ABI_VERSION`, `library` y
  `entry_symbol`.
- `PluginBridge.open(...).is_ready()` y `resolve_library_path` por SO.
- Rechazo de `tests/fixtures/plugin_bad_abi.toml` (`abi_version=999`) y de
  archivo inexistente → `plugin_load_failed`.
- Carga dinámica real del driver de ejemplo: `healthy=True`, `device_count=1`,
  `self_test()==True`.
- Rechazo de `plugin_missing_lib.toml`, `plugin_bad_symbol.toml` y
  `plugin_no_entry.toml` → `plugin_load_failed`.
- Contrato de `PluginHooks`: `default_generic_hooks()` y `make_hooks()`.

Sincronización de versión ABI (verificada por `tools/ci/check_abi_versions.py`):

1. `src/tux_framework/plugin/driver_abi.mojo` (`tux_framework_ABI_VERSION`)
2. `sdk/include/tux_framework/tux_framework_abi.h` (`#define tux_framework_ABI_VERSION 1u`)
3. `plugins/*/plugin.toml` (`abi_version=1`)

### 12.6. Límites actuales de plugins

- `PluginBackend` carga la biblioteca real (`OwnedDLHandle`), invoca `probe()` y
  ejecuta el KAT inicial; `PluginBridge` sigue validando solo el manifiesto.
- El driver de ejemplo es funcional (dispositivo lógico, arena estática de
  64 KiB alineada a 64 B, copia y eventos síncronos) pero no añade slots al
  `DispatchTable` del `Runtime` por sí solo.
- El registro automático de descriptores de plugin en `DeviceGraph`/dispatch se
  aborda en fases posteriores.

---

<a id="f13"></a>
## 13. Errores y degradación segura

### 13.1. `HalErrorKind` y `HalError`

Archivo: `src/tux_framework_common/contracts/errors.mojo`.

| `HalErrorKind` | Significado | Emitido actualmente en |
|---|---|---|
| `invalid_argument` | Argumento inválido (p. ej. `n < 0`) | `api/hal.mojo` (`scale_f32`, `reduce_f32`, `crc32c`) |
| `out_of_memory` | Arena agotada | `tux_framework_common/memory/arena.mojo` (`allocate`) |
| `timeout` | Tarea no completada | `exec/task.mojo` (`wait`) |
| `plugin_load_failed` | Manifiesto inválido, ilegible o ABI incompatible | `plugin/loader.mojo` |
| `not_found` | Variante/recurso no localizado | `crc/catalog.mojo` (`crc_find`) |
| `not_supported`, `device_fault`, `kat_failed`, `wcet_exceeded` | Reservados para backend, KAT y presupuestos | Definidos en el enum; sin emisión actual |

`HalError`:

```mojo
@fieldwise_init
struct HalError(Copyable, Writable):
    var kind: HalErrorKind
    var detail: String
    var device: Int32
```

`write_to` produce el texto `HalError(<kind>: <detail>)` mediante `Writable`;
el campo `device` está disponible para el consumidor pero no se incluye en ese
texto. `HalError` no es `ImplicitlyCopyable`: al re-lanzar usa `raise error^`
o `.copy()`.

### 13.2. Escalera de degradación

```text
acelerador (GPU MAX)
   | fallo (False / excepción capturada en adaptador)
   v
cpu_simd (KSC vectorizado, siempre disponible)
   | operación sin slot
   v
software universal (DispatchSlot software)
   | entrada inválida
   v
HalError tipado (invalid_argument, timeout, out_of_memory, ...)
```

- Los adaptadores de backend no lanzan hacia el usuario: `scale_f32`
  devuelve `False`; `api/hal.mojo` ejecuta `cpu_simd.scale_f32`.
- La tabla de dispatch nunca lanza por operación ausente: devuelve fallback
  software universal.
- `abort` solo se reserva a invariante rota (`resolve` sin `freeze()`).

### 13.3. Patrones de uso de errores

- Validar en la frontera pública y lanzar `HalError` con `kind` correcto.
- Capturar errores de utilidades (`Path.read_text`, `Int(String)`) y convertirlos
  en `HalError` antes de salir (modelo en `plugin/loader.mojo`).
- No usar `abort` para errores recuperables.
- En tests, comprobar `error.kind` con `try/except HalError as error`.

---

<a id="f14"></a>
## 14. Programación multi-arquitectura y multi-SO

### 14.1. Garantía de portabilidad

El usuario escribe una vez:

```mojo
hal.scale_f32(rt, src.unsafe_ptr(), dst.unsafe_ptr(), n, 2.0)
```

La variabilidad se concentra en puntos únicos:

| Variabilidad | Único punto |
|---|---|
| Detección de ISA y capacidades | `sys/cpuid.mojo`, `sys/devicetree.mojo` |
| Selección de sonda por objetivo | `core/runtime.mojo` (`comptime if CompilationTarget.is_*`) |
| Ancho SIMD | `dispatch/specialization.mojo` (`comptime match`) |
| Backend CPU | `backend/cpu_simd.mojo` |
| Backend GPU | `tux_framework_gpu/operators/general.mojo` |
| Zero-copy / UMA | `memory/zerocopy.mojo` |
| SO | `OS` (`linux`, `macos`, `other`) y rama macOS en `_discover_cpu` |

### 14.2. Matriz de detección por arquitectura

| Arquitectura | Sonda | Capacidades detectadas en implementación actual | `simd_bytes` |
|---|---|---|---|
| x86_64 | `/proc/cpuinfo` | AVX, AVX2, AVX512, AVX10, AMX, CRC32_HW (`sse4_2`) (según flags); vendor y uarch | 16 / 32 / 64 |
| ARM64 | DT + `/proc/cpuinfo` | NEON, SVE/SVE2, CRC32_HW (`crc32`), + reglas SoC (NPU, DMA_BUF, HYBRID_CORES...) | 16 / 32 |
| RISC-V 64 | `/proc/cpuinfo` | RVV + reglas SoC (NPU, DMA_BUF) | 16 |
| LoongArch64 | `/proc/cpuinfo` | LSX, LASX | 16 / 32 |
| Apple Silicon | regla `apple,` + macOS | NEON, UNIFIED_MEM, GPU_COMPUTE, NPU, HYBRID_CORES, CRC32_HW | 16 (caché 128 B) |

### 14.3. Linux frente a macOS

| Aspecto | Linux | macOS |
|---|---|---|
| `OS` | `OS.linux` | `OS.macos` |
| CPU | `/proc/cpuinfo` + Device Tree | rama `is_macos()` con Apple M series |
| GPU | nodos `/dev/nvidia*`, `/dev/kfd`, `/dev/dri/*` | `has_accelerator()` → `metal` |
| Zero-copy | `DMA_BUF` si `/dev/dma_heap` o `/sys/kernel/dmabuf` | `UNIFIED_MEM` siempre; `unified_available = True` |
| Línea de caché | 64 B | 128 B |

### 14.4. Añadir una arquitectura o SoC

1. Amplía enums en `contracts/domain.mojo` si falta `Arch`, `Vendor`, `MicroArch` o `BackendId`.
2. Añade sonda en `sys/` (lee fuente real: `/proc/cpuinfo`, sysfs, DT...).
3. Engancha en `_discover_cpu()` con `comptime if`.
4. Añade fixture en `tests/fixtures/` y suite en `tests/arch/`.
5. Si afecta al ancho SIMD, añade caso en `scale_f32_dispatch()`.
6. Actualiza `docs/guides/multiarch.md` y el manual de desarrollo (§16).

Sondas actuales con fixtures: `probe_arm` (`test_arm.mojo`), `probe_riscv` y
`probe_loongarch` (`test_riscv.mojo`), regla Apple (`test_apple.mojo`), y
`probe_x86` en host (`test_x86.mojo`).

---

<a id="f15"></a>
## 15. Herramientas, automatización y servidor MCP

### 15.1. Tareas Pixi y scripts

| Tarea | Script / comando | Efecto |
|---|---|---|
| `test` | `scripts/run-tests.sh` | Ejecuta las 54 suites `tests/{unit,kat,integration,constant_time,conformance,arch,performance}/test_*.mojo` con `-I src/tux_framework_common -I src/tux_framework_gpu -I src -I .` |
| `test-modes` | `scripts/run-modes.sh` | Valida aislamiento de dependencias y los 3 modos (`mojo_only`, `max_only`, `combined`) |
| `check` | `python3 tools/ci/check_no_malloc.py && check_abi_versions.py && check_traceability.py && check_selective_compile.py` | Compuertas de calidad |
| `build` | `scripts/build-release.sh` | `mojo build` de los 5 ejemplos en `build/bin/` y compila `build/lib/libtux_framework_example_driver.so` con C23 estricto |
| `sdk` | `scripts/package-sdk.sh` | Copia `build/lib/*.so` a `sdk/lib/`, genera `package.json`, `tux-frameworkConfig.cmake`, `README.md`; rechaza fuentes en `sdk/` |
| `bench` | `tools/bench/run_matrix.py` | Ejecuta la matriz de benchmarks (`bench_dispatch`, `bench_simd`, `bench_offload`, `bench_crc`) |
| `format` | `mojo format` | Formatea `src/tux_framework`, `src/tux_framework_common`, `src/tux_framework_gpu`, `examples`, `tests`, `plugins/example` |

### 15.2. Compuertas CI

| Script | Verifica |
|---|---|
| `tools/ci/check_no_malloc.py` | Ausencia de `malloc/calloc/realloc/free/aligned_alloc/posix_memalign` en `src/`, `plugins/`, `sdk/include/` (fuera de comentarios y cadenas) |
| `tools/ci/check_abi_versions.py` | Coherencia de `tux_framework_ABI_VERSION` entre `driver_abi.mojo`, `tux_framework_abi.h` y cada `plugins/*/plugin.toml`; existencia de `plugin.toml`, `targets.mojo`, `hooks.mojo` |
| `tools/ci/check_traceability.py` | 160 rutas requeridas, imports `tux-framework.*`/`plugins.*` resueltos y ausencia de sintaxis obsoleta Mojo (`fn`, `UnsafePointer`, `@always_inline`, `@noinline`, `@parameter`, `__del__`, `InlineArray`) |
| `tools/ci/check_selective_compile.py` | Compila `examples/map_cpu.mojo` con `--emit llvm -O3` y verifica que el IR solo contiene los subsistemas usados (sin cripto, CRC, IPC, wire, planificador asíncrono, GPU nativa, política RT, FEC, plugins ni UDS) |

### 15.3. Servidor MCP local

Archivo: `.trae/mcp/mojo_server.py` (perfil tux-framework autodetectado; se degrada a
genérico sin `src/tux_framework/__init__.mojo`). Inyecta `MODULAR_HOME` y `PATH` del
entorno Pixi para invocar Mojo directamente.

| Herramienta | Uso |
|---|---|
| `workspace_info` | Raíz, manifiestos, tareas, git, toolchain y perfil tux-framework (versión, ABI, nº tests, docs) |
| `env_check` | SO/CPU/memoria, herramientas y versiones (Mojo, MAX, Pixi, Python) |
| `mojo_version` | Versión de Mojo |
| `pixi_tasks`, `run_task` | Listar y ejecutar tareas Pixi |
| `run_command` | Comando shell dentro del workspace |
| `mojo_run` | Ejecuta `.mojo` con los cuatro include paths del perfil (`src/tux_framework_common`, `src/tux_framework_gpu`, `src`, `.`) por defecto |
| `mojo_build` | Compila `.mojo` (`--Werror`, `-I`, `-o`) con los cuatro include paths por defecto |
| `mojo_fmt` | Formatea rutas tux-framework por defecto |
| `run_tests` | Suites por categoría (incl. `performance`) o `file`; `-O3`, cuatro include paths por defecto, `includes` opcional, AOT para `test_phase3_engine` y telemetría para `test_telemetry` |
| `run_checks` | Ejecuta las 3 compuertas CI y la verificación C23 del driver |
| `read_file`, `write_file`, `list_dir`, `search_text` | Utilidades de archivos |

### 15.4. SDK distribuible

Tras `pixi run build`, `pixi run sdk` genera/actualiza:

```text
sdk/
├── include/tux_framework/tux_framework_abi.h   # cabecera ABI canónica (versionada)
├── lib/libtux_framework_example_driver.so
├── share/cmake/tux-frameworkConfig.cmake
├── package.json                  # name tux-framework, version 0.1.0, abi.tux_framework_abi=1
└── README.md
```

### 15.5. Documentación, diagramas y skills

- `docs/ESPECIFICACION-FRAMEWORK-TUX-HETEROGENEO.md`: requisitos (secciones 1–20, Anexos A–D).
- `docs/MANUAL-DESARROLLO-tux-framework.md`: manual de programación/contribución (22 capítulos).
- `docs/MANUAL-FUNCIONALIDADES-tux-framework.md`: este manual funcional.
- `docs/guides/{multiarch,accelerators,plugins,crypto}.md`: guías operativas.
- `docs/diagrams/{layers,components,dispatch,lifecycle,e2e,crypto}.mmd`: fuentes Mermaid.
- `docs/skills.md`: resumen de las skills del proyecto.
- `skills/mojo-tux-framework-*/SKILL.md`: 14 skills (`overview`, `api`,
  `capabilities`, `multiarch`, `dispatch`, `memory`, `async`, `gpu-max`,
  `plugins`, `c23-abi`, `testing`, `performance`, `tooling`, `debugging`).

---

<a id="f16"></a>
## 16. Pruebas, KAT, validación continua y ejemplos

### 16.1. Catálogo de suites (52)

| Categoría | Suite | Qué verifica |
|---|---|---|
| `unit` | `test_tux-framework.mojo` | CRC-32C KAT, tabla congelada, discover, `scale_f32`, `reduce_f32` |
| `unit` | `test_domain.mojo` | Enums `Equatable`/`Writable`, `MemorySpaceMask` |
| `unit` | `test_capabilities.mojo` | `CapabilitySet`, `optimal_width`, `DeviceGraph` y saturación en 8 |
| `unit` | `test_memory.mojo` | Arena (alineación base 64 B, mínimo 64 B, agotamiento, `bytes<0`), `Buffer` (copia/relleno SIMD con cola y versión), colocación, zero-copy |
| `unit` | `test_dispatch_table.mojo` | Resolución por umbral, fallback, slots deshabilitados, capacidad 16, KSC vs escalar, `CostModel` y `KernelRegistry` |
| `unit` | `test_async.mojo` | `Event`, `Task` (completed/pending/cancel/timeout), `Stream`, `CommandGraph` |
| `unit` | `test_crc_engine.mojo` | Validación de parámetros, slicing-by-16 vs bitwise (longitudes y offsets), planes, init personalizado, ruta hardware/dual/multistream condicional, CLMUL en 112 variantes y determinismo repetido |
| `kat` | `test_crc_kat.mojo` | 5 vectores CRC-32C (check, vacío, fox, tux-framework, init/xorout) |
| `kat` | `test_crc_catalog_kat.mojo` | 117 pruebas: KAT "123456789" de las 112 variantes + metadatos, tabla vs bitwise, alias, entrada vacía y cruce CRC-32C |
| `kat` | `test_dispatch_kat.mojo` | KSC longitudes 0–39 y 4096, prioridad de tiers, coste, máscara de capacidades |
| `integration` | `test_fallback.mojo` | Descubrimiento, diagnóstico, `scale_f32` noop/negativo/umbral, errores de reduce/crc, builders de `Config` |
| `integration` | `test_cache_and_infer.mojo` | Monotonía del coste, resolución de tabla, wiring de inferencia, registro de kernels |
| `integration` | `test_cross_backend.mojo` | Contrato GPU, equivalencia GPU/CPU condicional, Tier 0 vs referencia CPU |
| `integration` | `test_phase3_gpu.mojo` | `Runtime.gpu`, paridad de mapa persistente, reducción determinista y fallback CPU bit-idéntico, cadena en `Buffer[dtype, device]`, validaciones (realtime/longitud/negativo), cuarentena limpia estado GPU |
| `integration` | `test_phase3_engine.mojo` | Suite AOT (`mojo build`): estado y disponibilidad del motor MAX, cuantización, carga/inferencia CPU con repetición y arena, nombres por defecto, errores tipados, artefacto FP8 y ejecución/degradación GPU según `has_accelerator()` |
| `integration` | `test_zerocopy.mojo` | `DmaBufAllocator` (fd/mmap/RAII/fallback/sync), vistas `Buffer` compartidas, `UnifiedAppleAllocator` (16 KiB), validación de tamaños, `ZeroCopyInfo.kind()` y `scale_f32_zero_copy` |
| `integration` | `test_command_graph.mojo` | `CommandGraph`: FIFO con mapa+reducción, `prepare`/replay ≥5×, capacidad 32 y `out_of_memory`, cancelación y reutilización, errores de validación, CRC-32C y `Stream`/`Event`/`Task` |
| `integration` | `test_fusion_pool.mojo` | `fuse_map2`/`fuse_scale_bias` con cola y paridad, ruta GPU fusionada condicional, `BufferPool` (alineación, agotamiento, LIFO, punteros ajenos, vistas `Buffer`, `reset`, RAII y argumentos inválidos) |
| `integration` | `test_telemetry.mojo` | Ejecutada con `-Dtux_framework_TELEMETRY=true`: contadores por `(OpId, Tier, BackendId)`, bytes, ciclos, fallback manual, `hal.stats`/`reset`, `measure_empirical` y `hal.calibrate`, y `hal.discover(calibrate=True)` con umbral calibrado |
| `arch` | `test_topology.mojo` | `CPUID` nativo vs texto en host, decodificación `AT_HWCAP/2`, `riscv_hwprobe`, HWCAP LoongArch, parsers de caché/NUMA/meminfo y campos de topología en `Runtime.discover()` |
| `constant_time` | `test_constant_time.mojo` | Independencia de contenido de CRC-32C (mínimo/mediana < 1 %), reporte de p99 |
| `constant_time` | `test_crc_engine_ct.mojo` | Determinismo temporal de bitwise, slicing-by-16, hardware (multistream con tablas 2-bit) y CLMUL (mínimo/mediana), con `keep()` y reporte de p99 |
| `conformance` | `test_plugin_conformance.mojo` | Manifiesto ampliado, `PluginBridge`, `resolve_library_path`, carga real con `PluginBackend` (KAT), rechazo ABI/biblioteca/símbolo/manifiesto ausente, hooks |
| `arch` | `test_x86.mojo` | Sonda x86 en host x86 y detección `CRC32_HW`+`PCLMUL` con fixture `sse4_2`/`pclmulqdq` (guardada por `comptime if`) |
| `arch` | `test_arm.mojo` | Fixtures Device Tree RK3588 (SVE2 + `CRC32_HW` + `PMULL`) y fallback genérico sin CRC32/PMULL |
| `arch` | `test_riscv.mojo` | Fixtures SpacemiT X100, RISC-V sin RVV, LoongArch LSX/LASX |
| `arch` | `test_apple.mojo` | Regla Apple Silicon (incluye `CRC32_HW` y `PMULL`), `ZeroCopyInfo`, contrato `OS` |
| `unit` | `test_common.mojo` | `contracts`, `memory`, GF(2⁸) (leyes de campo, `gf8_muladd_vec` vs escalar) y RS (Cauchy, roundtrip con borrados, tablas `.rodata`) |
| `unit` | `test_ipc_shm.mojo` | Tamaños y offsets ABI SHM `0x000230`, validación de versión, anillo SPSC con wraparound, heartbeats y copia de payload, `sockaddr_un` Linux/macOS |
| `unit` | `test_wire_codec.mojo` | Helpers LE `u16/u32/u64` y `crc32_ieee_two_segments` frente al cálculo contiguo |
| `unit` | `test_rt_clock.mojo` | `TscClock` Q32.32/calibración, `LatencyHistogram` (min/media/desviación/picos), `Watchdog` y `heartbeat_expired` |
| `unit` | `test_concurrency.mojo` | `MpmcQueue` (orden y lleno/vacío), `SeqLock` (reintentos), `SnapshotAB` (escritura/lectura consistente) y `simd_hash` |
| `unit` | `test_power_probe.mojo` | Parser de versión de kernel, governor, turbo, `sched_rt_runtime_us`, IRQ, CPUs online/aisladas y `SCHED_FIFO` |
| `unit` | `test_executor.mojo` | Reactor Linux/macOS, intrínsecos ISA, huella de ranura/anillo (64/4096 y 128/8192), `first_set_bit`/`popcount64`, ciclo de vida, watchdog `timeout`/`wcet_exceeded`, cancelación/`shutdown`, modo `constant_time` FIFO, `replay_graph_exec` y `coro_ops` (fachadas y runners) |
| `unit` | `test_rt_policy.mojo` | `parse_cpu_list`, niveles RT Linux (`PREEMPT_RT`/7.x) y macOS, `plan_cores` (N=2/3/5 y aislados), prioridades `RtClass`, `effective_mode`, degradación hard→soft y sonda real sin efectos |
| `unit` | `test_crypto_engine.mojo` | AES ECB/CTR/CBC/GCM soft vs hw, fronteras, manipulación de tag/ct/AAD y AES-192/256 |
| `unit` | `test_hwcaps.mojo` | Parsers x86/ARM/RISC-V/macOS y coherencia de compuertas `-Dvaes`/`-Dsha_ni` |
| `unit` | `test_csprng_stats.mojo` | Pruebas estadísticas del CSPRNG (monobit, runs, bloque, chi-cuadrado) y determinismo soft/hw |
| `unit` | `test_gpu_native.mojo` | Detección GPU nativa, perfil y kernels SIMD nativos sin MAX |
| `unit` | `test_phase1_control.mojo` | Cableado de `Config`, `KernelRegistry`, WCET y cuarentena de dispositivos |
| `kat` | `test_aes_kat.mojo` | S-box, FIPS-197 AES-128/192/256, SP 800-38A/38D y GHASH |
| `kat` | `test_sha_kat.mojo` | SHA-256/384/512 FIPS 180-4 y HMAC RFC 4231 (planes software y SHA-NI) |
| `kat` | `test_drbg_kat.mojo` | CTR_DRBG AES-256 SP 800-90A (vectores CAVP, semilla, troceado y zeroize) |
| `integration` | `test_crypto_api.mojo` | Fachada Tier 0 AES, plan congelado, self-test y diagnóstico |
| `integration` | `test_crypto_ext_api.mojo` | Fachada SHA/HMAC/CSPRNG, `Csprng`, errores y `has_vaes`/`has_sha_hw` |
| `integration` | `test_tux_framework_gpu_standalone.mojo` | Componente `tux_framework_gpu` autónomo desde `facade` sin importar `tux-framework` |
| `constant_time` | `test_executor_jitter.mojo` | Modo `constant_time` del planificador: latencia estable (`p50`/`p99`/`wcet` con `LatencyHistogram`) y cota de jitter |
| `constant_time` | `test_crypto_ct.mojo` | Independencia de contenido de AES/SHA software y comparación de etiquetas GCM |
| `performance` | `test_modular_overhead.mojo` | `resolve` bajo presupuesto, throughput CPU SIMD, GF/CRC compartidos y telemetría de coste cero |
| `unit` | `test_tdma.mojo` | `TokenBucket` (recarga `UInt128`, consumo, ocupación, reinicio) y `TdmaCycle` (fase por ventana, restos, ventanas totales) |
| `unit` | `test_storage_resilience.mojo` | `record_crc` (CRC-32C de `seq_le8 ‖ payload`), WAL (escritura, `fsync` por lotes, replay tras truncado) y golden image (`tmp`+`fsync`+`rename`, trailer `[len][crc]`, corrupción detectada) |
| `unit` | `test_raw_l2.mojo` | `RawL2Backend` (códigos), fallos de `open` (interfaz vacía o inexistente) lanzando `HalError`, layout de registro BPF (`bpf_next_record`) y `interface_mac`/`link_bps` en host |

### 16.2. Fixtures

`tests/fixtures/`: `compatible_rk3588.txt`, `cpuinfo_arm_rk3588.txt`,
`compatible_apple.txt`, `cpuinfo_riscv_spacemit.txt`, `cpuinfo_loongarch.txt`,
`cpuinfo_x86_sse42.txt`, `cpuinfo_x86_aes.txt`, `cpuinfo_riscv_zkne.txt`,
`plugin_bad_abi.toml`, `plugin_missing_lib.toml`, `plugin_bad_symbol.toml`,
`plugin_no_entry.toml`, `model_add_cpu.mef`, `model_add_gpu.mef` y
`model_fp8_ident.mef` (15 fixtures).

### 16.3. Tiempo constante

- Objetivo de especificación: `p99 - p50 < 1 %` en entorno aislado.
- Implementación de la prueba: lotes de 100 ejecuciones sobre 512 bytes con dos
  contenidos (ceros y pseudoaleatorio); se ordenan 80 muestras por contenido y
  se exige que mínimo y mediana coincidan dentro del 1 %; se imprime p99.
- Para el gate estricto:
  `taskset -c 0 pixi run mojo run -I src tests/constant_time/test_constant_time.mojo`
  (con prioridad en tiempo real si está disponible).
- `test_crc_engine_ct.mojo` repite la medición sobre el mismo búfer rellenado
  alternativamente con ceros y patrón pseudoaleatorio, alterna el orden de las
  rondas y compara mínimo (≤ 1–2 %) y mediana (≤ 5 % en host compartido) usando
  `keep()` para impedir DCE; imprime p99. En entorno aislado aplicar el gate
  estricto `p99 - p50 < 1 %`.

### 16.4. Benchmarks

| Benchmark | Mide | Referencia de desarrollo |
|---|---|---|
| `bench_dispatch.mojo` | `DispatchTable.resolve` (1M iteraciones con entrada runtime) | ~8 ns/op, presupuesto ≤ 5 µs |
| `bench_simd.mojo` | KSC vs escalar en 2^18 Float32 | ~63 GB/s vs 16–22 GB/s |
| `bench_offload.mojo` | GPU MAX vs CPU vs `hal.scale_f32` en 2^20 Float32 | GPU staging ~5,4 ms vs CPU ~0,6 ms |
| `bench_gpu_persistent.mojo` | Mapa/reduce persistentes y cadena de 8 mapas en buffers device (2^20 Float32) | mapa host ~3,3 ms (legacy ~3,6 ms); cadena device ~0,77 ms/op vs staging ~3,3 ms/op (~4,4×); reduce GPU ~1,6 ms vs CPU ~1,1 ms |
| `bench_crc.mojo` | CRC-32C hardware vs slicing-by-16 vs tabla vs bitwise en 64 B–1 MiB y familias de protocolo CLMUL vs software; mediana/p99 de ns/op y ciclos TSC/op, GB/s y B/ciclo | hardware ~7–23 GB/s, slicing-by-16 ~2,05–2,09 GB/s, tabla ~0,10–0,28 GB/s, bitwise ~0,059 GB/s; CLMUL hasta 7,4 GB/s y 127× software; ver §22.62 y §22.64 |

### 16.5. Pruebas C heredadas

Existen archivos C previos (`tests/arch_detection_test.c`, `tests/kat/test_crc_kat.c`,
`tests/kat/test_crypto_kat.c`, `tests/integration/test_dispatch.c`,
`tests/constant_time/test_constant_time.c`, `tests/benchmark/test_crc_benchmark.c`,
`tests/benchmarks/bench_crc.c`) y herramientas en `tools/crcgen/` y `tools/wcet/`.
No son ejecutados por `scripts/run-tests.sh` ni forman parte del paquete Mojo;
se conservan como legado del subsistema.

---

<a id="f17"></a>
## 17. Catálogo de ejemplos ejecutables

| Ejemplo | Funcionalidad demostrada | Salida esperada |
|---|---|---|
| `examples/map_cpu.mojo` | `discover`, `diagnose`, `scale_f32` (CPU) y `reduce_f32` | Diagnóstico, `dst[0] = 2.0`, `dst[7] = 16.0`, `suma = 36.0` |
| `examples/map_gpu_max.mojo` | `has_gpu`, workload de 65536 Float32 que cruza el umbral de 16384 y puede ir a GPU | `gpu disponible: <Bool>`, `dst[0] = 4.5`, `dst[n-1] = 4.5` |
| `examples/crc_pipeline.mojo` | `crc32c` por la fachada | `CRC-32C("123456789") = 3808858755` |
| `examples/infer_model.mojo` | `facade.engine_status()`, `load_model` y `infer` sobre `tests/fixtures/model_add_cpu.mef` | Estado MAX, `inferencia disponible: <Bool>`, cuantización, `salida: 9.0 ...` y modelo activo |
| `examples/plugin_custom.mojo` | `load_manifest` y `PluginBackend.load` con `plugins/example/plugin.toml` | `plugin: example-accelerator`, `abi_version: 1`, `kind: DeviceKind.accelerator`, `backend: BackendId.opencl`, `loaded: True`, `healthy: True`, `devices: 1`, `self_test: True` |

Todos se ejecutan con `pixi run mojo run -I src examples/<archivo>.mojo`, salvo
`infer_model.mojo`, que para ejecutar el motor MAX requiere binario AOT
(`pixi run mojo build -I src -o build/bin/infer_model examples/infer_model.mojo`
y después `pixi run ./build/bin/infer_model`); bajo `mojo run` muestra el aviso
de compilar en AOT y termina sin error.

---

<a id="f18"></a>
## 18. Matriz de estado de funcionalidades

| Funcionalidad | Estado | Detalle |
|---|---|---|
| Modelo de dominio y capacidades | Completo | Enums cerrados, máscaras, `CapabilitySet`, descriptores y grafo fijo |
| Sondas x86/ARM/RISC-V/LoongArch/Apple | Completo | `CPUID` nativo x86, `getauxval` ARM/LoongArch, `riscv_hwprobe`, `sysctl` macOS; respaldo textual y fixtures |
| Topología real (cachés, P/E, VRAM, NUMA) | Completo | `sys/topology.mojo` + campos de `DeviceDescriptor` rellenados en `discover()` |
| Descubrimiento de aceleradores | Completo (detección) | GPU/NPU/FPGA/DSP por nodos de dispositivo; sin arranque de drivers nativos |
| `Runtime.discover/refresh/diagnose` | Completo | Grafo y tabla congelada; `diagnose` determinista |
| Dispatch congelado y fallback | Completo | Tiers, umbrales, fallback universal, capacidad 16 |
| `CostModel` | Completo | Fórmula analítica, default 16384, estimaciones CPU/GPU y `measure_empirical` |
| Telemetría de coste cero (F2) | Completo | `core/telemetry.mojo` con `-Dtux_framework_TELEMETRY=true`; sin flag 0 bytes/0 ns; `hal.stats`/`telemetry_enabled` |
| Calibración empírica (F5) | Completo | `CostModel.measure_empirical(rt)`, `hal.calibrate(rt)` y `discover(calibrate=True)` con micro-benchmark < 2 ms |
| KSC y kernels CPU | Completo | `scale_f32_dispatch` con anchos 16/8/4/1; `sum_f32` secuencial determinista; `crc32c` de referencia |
| Fusión de kernels (F1) | Completo | `fuse_map2`, `fuse_scale_bias`, `fuse_scale_bias_gpu` y kernel GPU `fused_linear` precompilado en `GpuState` |
| BufferPool intrusivo (F4) | Completo | Slots fijos alineados 64/128 B, pila `Array[Int16, 64]`, `acquire`/`release` O(1) sin malloc |
| Catálogo CRC paramétrico (Mojo) | Completo | 112 variantes CRC-3..CRC-64, motor bitwise sin ramas + tabla 256 por duplicación (~255 pasos) + slicing-by-16, generador CSV y 117 pruebas KAT |
| Aceleración hardware CRC-32C | Completo | Detección `CRC32_HW` (SSE4.2/ARM CRC32), `CrcPlan`, intrinsics LLVM, 2 flujos (≥512 B) y 4 flujos (≥1024 B) con matriz GF(2) en chunks de 2 bits; fallback software automático |
| Aceleración SIMD CRC genérica | Completo | Folding CLMUL (`PCLMULQDQ`/`PMULL`, 4 cadenas independientes de 16 B) para las 112 variantes con polinomio impar; detección `PCLMUL`/`PMULL`, `CrcPath.clmul`, constantes precomputadas por variante (`crc_clmul_constants`, `crc_k64`, `crc_winit`), reducción con `K64` y umbrales deterministas |
| Software CRC optimizado | Completo | Tablas slicing-by-16 en rodata (`global_constant`, 16 KiB por polinomio) para CRC-32C/IEEE; bitwise branchless como ruta de tiempo constante |
| Resiliencia CRC | Completo | `crc_validate_params`, variantes `*_checked`, `n<0`, anchos inválidos sin acceso a memoria y fallback sin hardware |
| Alias y búsqueda CRC | Completo | `crc_find` con nombres canónicos y alias (`CRC-32C`, `CRC-16/CCITT-FALSE`, ...) |
| Memoria (`Buffer`, arena, colocación, zero-copy, pool) | Completo | `Buffer` no propietario con copia/relleno SIMD, arena a 64 B, `DmaBufAllocator` real con ioctl/mmap/sync y fallback, `UnifiedAppleAllocator` 16 KiB, `wrap_host_memory` GPU sin copia y `BufferPool` intrusivo |
| Asincronía determinista | Completo | `Event`, `Task`, `Stream`, `CommandGraph` ejecutable (32 nodos, `record`/`prepare`/`replay(rt)`/`cancel`, FIFO, integración Stream/Event/Task); sin hilos ni colas GPU reales |
| Motor asíncrono determinista | Completo | `Reactor` (`io_uring` SQPOLL→`epoll`→`busy` en Linux, `kqueue`→`busy` en macOS), `HalExecutor` (anillo de 64 slots `@align(64/128)`, máscaras `cttz`/`ctpop`, watchdog WCET, cuarentena, `constant_time`, afinidad P-Core/NUMA), `coro_ops` (corrutinas escalares confinadas + fachadas `Event`/`Array[Event,N]` que lanzan `HalError`); 0 malloc y submit ~13 ns/op |
| GPU MAX persistente (`tux_framework_gpu`, `GpuSession`/`GpuState`) | Completo | Contexto único por sesión (`GpuProvider`), kernels precompilados (mapa genérico y reducción determinista con warp+shared), `DeviceTensor[dtype]` RAII, API de cadena y degradación |
| Inferencia `inference.engine` | Completo | `MaxModel` RAII sobre la API C de MAX 26.8, carga AOT MEF/`.m`, cuantización NVFP4/MXFP4/MXFP8, `facade.load_model`/`infer`, degradación GPU→CPU y errores tipados; requiere binario AOT |
| Plugins: manifiesto, hooks, bridge | Completo | `load_manifest` con `library`/`entry_symbol`, `resolve_library_path` por SO y `PluginBackend` RAII con `OwnedDLHandle`, `probe` y KAT |
| ABI C23 y driver de ejemplo | Completo (ejemplo funcional) | Cabecera canónica, vtable, CMake, driver con arena estática 64 KiB y conformidad; sin hardware físico |
| Criptografía AES/VAES/GHASH/SHA/HMAC/DRBG | Completo | AES-128/192/256 soft + AES-NI/VAES (compuerta) + ARM/RISC-V, modos ECB/CTR/CBC/GCM, GHASH CLMUL/PMULL, SHA-256/384/512 + HMAC (SHA-NI), `CtrDrbg` SP 800-90A con `zeroize` |
| IPC SHM/UDS | Completo | ABI `0x000230` (header 64 B, ring 128 B, slot 1600 B), anillo SPSC lock-free, heartbeats, copia de payload por bloques de 8 B, cliente UDS con `SCM_RIGHTS` Linux/macOS |
| Codec wire genérico | Completo | Helpers LE sin copias y `crc32_ieee_two_segments` con `crc32_combine` nativo |
| Tiempo real duro/blando | Completo | Política `tux_framework.rt.policy` (detección de kernel RT, `CorePlan`, `RtClass` 1..99, `RtMode`, `bind_current`/`bind_rt`) + mecanismo `fastclock`/`sched`; hard (Linux `PREEMPT_RT`, FIFO+afinidad+mlock) con degradación a soft; soft Linux/macOS (QoS) y monitorizado `TscClock`/`LatencyHistogram`/`Watchdog` |
| Concurrencia sin bloqueo | Completo | `MpmcQueue` Vyukov, `SeqLock`, `SnapshotAB`; sin asignación dinámica |
| Sondas de plataforma | Completo | `kernel_probe`, governor, turbo, `sched_rt_runtime_us`, IRQ y `simd_hash` |
| FEC compartida (GF/RS) | Completo | GF(2⁸) 0x11D con tablas `.rodata` y kernel AVX2 `pshufb`; RS Cauchy RS(10,8)/RS(16,8) en tiles de 256 B y verificación de paridad |
| Errores y degradación | Completo en frontera | `HalError` tipado; 5 kinds emitidos (`invalid_argument`, `out_of_memory`, `timeout`, `plugin_load_failed`, `not_found`), 4 reservados |
| Multi-arquitectura y multi-SO | Completo (detección) | Puntos únicos y fixtures; GPU Metal en macOS y reglas SoC en detección |
| Pruebas, KAT, tiempo constante, benchmark | Completo | 54 suites, 15 fixtures, KAT 112 variantes CRC, 7 benchmarks, 3 compuertas CI |
| Scripts, SDK, MCP y documentación | Completo | `pixi` tasks, 3 scripts, MCP con 15 herramientas, SDK empaquetable |
| `Config` en ejecución | Completo | Propagado en la fachada (`resolve_with_config`: prefer, realtime, budget); `wcet_exceeded` aplicado en `scale_f32`, `map_f32`, `reduce_f32`, `crc`, `crc32c` |
| `KernelRegistry` en dispatch | Completo | `_build_table()` registra `KernelSpec` y consulta `supports(spec, caps)`; slots con `wcet_ns` |
| Backends NPU/FPGA/DSP | Pendiente | Detección y capacidades; sin ejecución |
| PGO/BOLT/Propeller | Pendiente | Documentado en reglas; sin pipeline en scripts |
| WCET en runtime | Parcial | Cota por construcción y enforcement en frontera; calibración empírica de ancho de banda y latencias GPU (`measure_empirical`), sin medición por operación de WCET |

---

<a id="f19"></a>
## 19. Referencia rápida de API y comandos

### 19.1. Constantes y límites

| Constante | Valor | Ubicación |
|---|---|---|
| `VERSION` | `0.1.0` | `src/tux_framework/__init__.mojo` |
| `tux_framework_ABI_VERSION` | `1` | `plugin/driver_abi.mojo`, `sdk/include/tux_framework/tux_framework_abi.h` |
| `MAX_DEVICES` | `8` | `contracts/capabilities.mojo` |
| `MAX_SLOTS` | `16` | `dispatch/table.mojo` |
| `MAX_KERNELS` | `8` | `dispatch/registry.mojo` |
| Umbral conservador | `16384` | `dispatch/cost.mojo` |
| Rango de umbral calibrado | `1024 .. 1048576` | `dispatch/cost.mojo` |
| `MAX_TELEMETRY_BUCKETS` | `306` (`6 × 3 × 17`) | `core/telemetry.mojo` |
| Polinomio CRC-32C | `0x82F63B78` (reflejado) | `backend/cpu_simd.mojo`, `crc/software.mojo` |
| `CRC_COUNT` | `112` variantes (anchos 3..64) | `crc/catalog.mojo` |
| Fuente catálogo CRC | `tools/crcgen/crc_catalog.csv` (RevEng 2024-12-11) | `tools/crcgen/` |
| `CRC32_HW` | bit `13` de `CapabilitySet` | `contracts/capabilities.mojo` |
| `PCLMUL` / `PMULL` | bits `14` / `15` de `CapabilitySet` | `contracts/capabilities.mojo` |
| `CRC32C_MULTISTREAM_MIN` / `CRC32C_DUALSTREAM_MIN` | `1024` / `512` bytes | `crc/hw.mojo` |
| `CLMUL_MIN_BYTES` | `16` (32 si `width > 32`; 1024 para CRC-32/32C con slicing-by-16) | `crc/clmul.mojo` |
| Tablas slicing-by-16 | `16 × 256` `UInt32` por polinomio (`16 KiB`) | `crc/software.mojo` |
| Matriz GF(2) CRC-32C | `64` potencias × `16` chunks × `4` valores (`16 KiB`) | `crc/hw.mojo` |
| Constantes CLMUL por variante | `x^128..x^576 mod P`, `K64`, `W0` (112 casos, `comptime`) | `crc/catalog.mojo` |
| Alineación de arena | `64` B por defecto | `tux_framework_common/memory/arena.mojo` |
| `SHM_ABI_VERSION` / `SHM_MAGIC` | `0x000230` / `0x54555857` | `ipc/shm_channel.mojo` |
| Layout SHM | header `64` B + ring ctrl `128` B + slot `1600` B (payload `1536` B) | `ipc/shm_channel.mojo` |
| `DEFAULT_UDS_PATH` | `"/run/tux-framework-ipc.sock"` | `ipc/uds_client.mojo` |
| `DEFAULT_LISTEN_BACKLOG` / `DEFAULT_SOCKET_MODE` / `SHM_DEFAULT_MODE` | `64` / `0660` (`432`) / `0666` (`438`) | `ipc/uds_server.mojo`, `ipc/shm_page.mojo` |
| `BUCKET_NS` / `HIST_BUCKETS` / `SPIKE_THRESHOLD_NS` | `25` / `4096` / `10000` | `rt/fastclock.mojo` |
| `HEARTBEAT_TIMEOUT_NS` | `2000000` (2 ms) | `rt/fastclock.mojo` |
| `GF_POLY` / `GF_ORDER` | `0x11D` / `255` | `tux_framework_common/integrity/fec/gf256.mojo` |
| `RS_MAX_N` / `RS_TILE` | `64` / `256` | `tux_framework_common/integrity/fec/reed_solomon.mojo` |
| `FEC_MODE_OFF/LIGHT/ROBUST` | `0` / `1` (RS 10,8) / `2` (RS 16,8) | `tux_framework_common/integrity/fec/reed_solomon.mojo` |
| `SNAPSHOT_HDR_BYTES` | `16` | `exec/queue.mojo` |
| `MAX_INFLIGHT_TASKS` | `64` | `exec/executor.mojo` |
| `SLOT_ALIGN` | `64` Linux/ARM/RISC-V/LoongArch · `128` macOS | `exec/executor.mojo` |
| `TASK_RING_BYTES` | `4096` Linux · `8192` macOS | `exec/executor.mojo` |
| `SPIN_BUDGET_CYCLES` | `4000` | `exec/reactor.mojo` |
| `PARK_SLICE_NS` | `50_000` | `exec/reactor.mojo` |
| `MAX_CPU_IDS` | `256` | `rt/sched.mojo` |
| `RtSupport` | `none`(0)/`basic`(1)/`realtime`(2)/`full`(3); `code()` estable | `rt/policy.mojo` |
| `MIN_CORES_FOR_RT` / `MIN_CORES_FOR_CONTROL` | `3` / `5` | `rt/policy.mojo` |
| `rt_priority(RtClass)` | `safety=90`, `control_cycle=85`, `clock_sync=70`, `profile_gen=60`, `motion=55`, `io=50`, `sensor=45`, `thermal=20` | `rt/policy.mojo` |
| `NO_CPU` | `-1` | `rt/policy.mojo` |

### 19.2. Importaciones más usadas

```mojo
from tux_framework.api.hal import Config, crc, crc32c, crc_backend, device_count, diagnose, discover
from tux_framework.api.hal import discover_with_gpu, has_crc_hw, has_gpu, reduce_f32, scale_f32, map_f32
from tux_framework.api.hal import scale_f32_gpu, reduce_f32_gpu
from tux_framework.api.hal import stats, telemetry_enabled, calibrate

from facade import (   # modo MAX / combinado (-I src/tux_framework_gpu)
    GpuSession, create_session, alloc_device_tensor, copy_to_device, copy_from_device,
    map_f32_device, reduce_f32_device, synchronize_device, load_model, infer,
    inference_available, engine_status,
)
from tux_framework.crc.hw import CrcPath, CrcPlan, crc_compute_plan, crc32c_hardware
from tux_framework.crc.clmul import crc_compute_clmul, crc_compute_clmul_alg
from tux_framework.crc.software import crc32c_slicing8, crc32_ieee_slicing8

from contracts.domain import Arch, BackendId, DeviceKind, MemorySpace
from contracts.domain import MemorySpaceMask, MicroArch, OS, Vendor
from contracts.capabilities import CapabilitySet, DeviceDescriptor, DeviceGraph, empty_device
from contracts.errors import HalError, HalErrorKind
from tux_framework.core.runtime import Runtime

from memory.arena import Allocator, ArenaAllocator
from memory.buffer import Buffer
from contracts.placement import PlacementPolicy, choose_policy
from tux_framework.memory.zerocopy import ZeroCopyInfo

from tux_framework.exec.event import Event
from tux_framework.exec.graph import CommandGraph
from tux_framework.exec.stream import Stream
from tux_framework.exec.task import Task

from tux_framework.dispatch.table import DispatchSlot, DispatchTable, OpId, Tier
from tux_framework.dispatch.cost import CostModel
from tux_framework.dispatch.registry import KernelRegistry, KernelSpec
from tux_framework.dispatch.specialization import scale_f32_dispatch

from tux_framework.backend import cpu_simd
from tux_framework.crc.params import CrcParams, width_mask
from tux_framework.crc.engine import crc_compute, crc_compute_table, crc_compute_auto
from tux_framework.crc.catalog import CrcAlgorithm, CRC_COUNT, all_crc_algorithms
from tux_framework.crc.catalog import crc_name, crc_params, crc_find
from tux_framework.crc.catalog import crc_compute_alg, crc_compute_alg_table, crc_compute_named
from tux_framework.plugin.driver_abi import PluginInfo, PluginManifest, tux_framework_ABI_VERSION
from tux_framework.plugin.hooks import GenericHooks, PluginHooks, default_generic_hooks
from tux_framework.plugin.loader import load_manifest, resolve_library_path
from tux_framework.backend.plugin_bridge import PluginBackend, PluginBridge

from tux_framework.sys.cpuid import probe_x86
from tux_framework.sys.devicetree import probe_arm, probe_loongarch, probe_riscv

# Servicios de plataforma: IPC, wire, RT, concurrencia y sondas
from tux_framework.ipc.shm_channel import (
    SHM_ABI_VERSION, SHM_MAGIC, ShmChannel, ShmHeader, ShmRingCtrl,
    ShmSlot, ShmSlotMeta, ShmTicket, shm_header_new,
)
from tux_framework.ipc.uds_client import (
    DEFAULT_UDS_PATH, UdsClient, build_sockaddr_un, connect_unix,
    map_shm_fd, recv_fd, sol_socket,
)
from tux_framework.wire.pdu_codec import (
    crc32_ieee_two_segments, read_u16_le, read_u32_le, read_u64_le,
    write_u16_le, write_u32_le, write_u64_le,
)
from tux_framework.rt.fastclock import (
    BUCKET_NS, HEARTBEAT_TIMEOUT_NS, HIST_BUCKETS, LatencyHistogram,
    TscClock, Watchdog, affinity_cpu_mask, affinity_mask_for_cpus,
    heartbeat_expired, mlock_all, pin_to_cpu, pin_to_cpus, read_tsc,
)
from tux_framework.rt.sched import (
    MAX_CPU_IDS, CpuList, online_cpus, isolated_cpus, cpu_is_isolated,
    parse_cpu_list, set_fifo_current,
)
from tux_framework.rt.policy import (
    CorePlan, KernelRtInfo, RtBinding, RtClass, RtMode, RtSupport,
    MIN_CORES_FOR_RT, MIN_CORES_FOR_CONTROL, NO_CPU,
    detect_kernel_rt, parse_kernel_rt, plan_cores, rt_priority,
    requires_dedicated_core, select_cpu, effective_mode,
    bind_current, bind_rt,
)
from tux_framework.exec.queue import MpmcQueue, SeqLock, SnapshotAB, SNAPSHOT_HDR_BYTES
from tux_framework.sys.power import (
    KernelInfo, kernel_probe, kernel_supported, cpu_governor,
    set_cpu_governor, turbo_disabled, rt_runtime_us, irq_lines,
)
from tux_framework.sys.datapath import simd_hash

# Integridad compartida (tux_framework_common)
from integrity.fec.gf256 import GF_POLY, gf8_exp, gf8_inv, gf8_log, gf8_mul, gf8_muladd_vec
from integrity.fec.reed_solomon import (
    FEC_MODE_OFF, FEC_MODE_LIGHT, FEC_MODE_ROBUST, RS_TILE,
    cauchy_coeff, cauchy_table_get, fec_overhead_percent,
    rs_decode, rs_encode, rs_mode_dims, rs_valid, rs_verify,
)
from tux_framework.crc.engine import crc32_combine
```

### 19.3. Firma comprimida de la fachada

```text
discover() -> Runtime
discover_with_gpu[G: GpuProvider](gpu, calibrate=False) -> Runtime
diagnose(rt: Runtime) -> String
device_count(rt: Runtime) -> Int
has_gpu(rt: Runtime) -> Bool
scale_f32(rt, src, dst, n, factor=2.0) raises HalError
scale_f32_gpu(rt, gpu, src, dst, n, factor=2.0) raises HalError
reduce_f32(rt, src, n) raises HalError -> Float32
reduce_f32_gpu(rt, gpu, src, n) raises HalError -> Float32
crc32c(rt, src, n) raises HalError -> UInt32

# tux_framework_gpu (from facade import ...)
create_session() -> GpuSession
alloc_device_tensor[dtype](session, n) raises HalError -> DeviceTensor[dtype]
map_f32_device(session, src, dst, factor=2.0)
reduce_f32_device(session, src) raises HalError -> Float32
load_model(path, allow_accelerator=True) raises HalError -> MaxModel
infer(model, inputs) raises HalError -> List[Tensor]
inference_available() -> Bool
engine_status() -> String
```

### 19.4. Comandos esenciales

```bash
# Ejecutar un test o ejemplo
pixi run mojo run -I src -I . tests/unit/test_tux-framework.mojo
pixi run mojo run -I src examples/map_cpu.mojo

# Calidad y construcción
pixi run check
pixi run test
pixi run build
pixi run sdk
pixi run bench

# C23 del plugin
cc -std=c23 -Wall -Wextra -Werror -Wpedantic \
   -I sdk/include -fsyntax-only plugins/example/csrc/driver_shim.c
```

---

<a id="f20"></a>
## 20. Glosario y preguntas frecuentes

### 20.1. Glosario

- **Tier 0**: fachada transparente en `tux_framework.api.hal`.
- **Tier 1**: API explícita de tipos y plan (`DeviceGraph`, `DispatchTable`, `Buffer`...).
- **Tier 2**: contratos internos (`trait Allocator`, `PluginHooks`, ABI C).
- **Capacidad**: bit de `CapabilitySet` que describe soporte ISA, acelerador o sistema.
- **Descriptor**: `DeviceDescriptor` con identidad, backend, capacidades y memoria.
- **Dispatch congelado**: `DispatchTable` inmutable tras `freeze()`.
- **Tier**: nivel de ejecución (`software`, `cpu_simd`, `accelerator`).
- **Umbral**: número mínimo de elementos para preferir un tier superior.
- **KSC**: Kernel Specialization Cache por ancho SIMD en compilación.
- **Staging**: copia host↔device mediante buffers intermedios.
- **Zero-copy**: compartición sin copia (DMA-BUF o memoria unificada).
- **WCET**: tiempo de ejecución en el peor caso.
- **ABI de plugin**: contrato C (`tux-frameworkDriverVTable`) versionado por `tux_framework_ABI_VERSION`.
- **Fixture**: dato de prueba para sondas deterministas (cpuinfo, compatible, toml).
- **KAT**: Known Answer Test con vector conocido.

### 20.2. Preguntas frecuentes

**¿Por qué el umbral es 16384 y no un valor más pequeño?**
`CostModel` calcula la ventaja neta por byte; con el enlace de staging de
calibración no hay ganancia, por lo que devuelve el default conservador de
especificación. Si el staging mejora, calcula el cruce y lo acota.

**¿Por qué el offload GPU puede ser más lento que la CPU?**
El adaptador copia host→device y device→host en cada operación; para memorias
no compartidas el enlace domina. `bench_offload.mojo` lo mide; la tabla y la
degradación garantizan la corrección.

**¿Cómo añado una operación nueva?**
Añade `OpId`, implementa referencia y KSC/backend, registra slot en
`_build_table()`, expón en `api/hal.mojo`, añade KAT y pruebas de integración
(ver manual de desarrollo §21.1 y skill `mojo-tux-framework-dispatch`).

**¿Cómo añado un plugin?**
Copia `plugins/example/`, ajusta manifiesto/targets/hooks, implementa la vtable
C, actualiza detección/registro y ejecuta conformidad (skill `mojo-tux-framework-plugins`).

**¿Por qué `scale_f32` lanza `HalError` y no devuelve `False`?**
La fachada usa errores tipados para entradas inválidas; la degradación GPU→CPU
es interna y no visible al usuario. `scale_f32` sí devuelve `Bool`.

**¿Cómo pruebo la portabilidad sin hardware ARM/RISC-V?**
Usa los fixtures de `tests/fixtures/` y las suites `tests/arch/test_arm.mojo`,
`test_riscv.mojo`, `test_apple.mojo`.

**¿Por qué no se puede llamar a `resolve()` antes de `discover()`/`freeze()`?**
`resolve()` exige la tabla congelada; si no, `abort` con mensaje para detectar
errores de ciclo de vida. Usa `Runtime` devuelto por `discover()`.

**¿Cómo ejecuto el servidor MCP en este proyecto?**
El workspace ya lo configura en `.trae/mcp.json`; expone `run_tests` y
`run_checks` además de las herramientas de ejecución y archivos.

**¿Cómo calculo una variante CRC concreta (por ejemplo Modbus o OpenPGP)?**
Importa `CrcAlgorithm` y usa `crc_compute_alg(...)`, o resuelve por nombre con
`crc_compute_named("CRC-16/MODBUS", src, n)`. El catálogo completo, con sus
parámetros oficiales y valores KAT, está en [§22.42](#f22-42) y en
`src/tux_framework/crc/catalog.mojo`.

---

<a id="f21"></a>
## 21. Apéndice: mapa de archivos y documentación

### 21.1. Árbol funcional

```text
src/tux_framework_common/                # Núcleo compartido sin runtime (-I src/tux_framework_common)
  contracts/
    errors.mojo                   # HalErrorKind, HalError (Writable)
    domain.mojo                   # Arch, OS, DeviceKind, Vendor, MicroArch, BackendId, MemorySpace, MemorySpaceMask
    capabilities.mojo             # MAX_DEVICES, CapabilitySet, DeviceDescriptor, DeviceGraph, empty_device
    tensor.mojo                   # Tensor, TensorDType, QuantFormat, MAX_TENSOR_RANK, MAX_MODEL_OUTPUTS
    config.mojo                   # Config (auto/realtime/prefer/budget/policy)
    placement.mojo                # PlacementPolicy, choose_policy
    logging.mojo                  # LogLevel, LogSink, format_log
    gpu_iface.mojo                # GpuMeasure, GpuCalibrator, GpuBackend, GpuProvider
  memory/
    buffer.mojo                   # Buffer[dtype, space]
    arena.mojo                    # Allocator, ArenaAllocator
  integrity/
    fec/gf256.mojo                # GF(2⁸) 0x11D, tablas .rodata, gf8_muladd_vec (AVX2 pshufb)
    fec/reed_solomon.mojo         # RS Cauchy RS(10,8)/RS(16,8), FEC_MODE_*, encode/decode/verify
src/tux_framework_gpu/                   # Componente MAX (-I src/tux_framework_gpu)
  runtime/
    state.mojo                    # GpuState, kernels precompilados, BLOCK_SIZE, gpu_profile_name
    session.mojo                  # GpuSession (implementa GpuProvider)
    calibrate.mojo                # measure_gpu_empirical
  kernels/
    generic.mojo                  # generic_map_kernel, fused_linear_kernel, reduce partial/final
    arch/nvidia|amd|apple.mojo    # BLOCK_SIZE y perfil por vendor
  operators/
    general.mojo                  # scale_f32, scale_on_state, reduce_f32, reduce_on_state, fuse_linear_f32, scale_f32_zero_copy
    plan.mojo                     # LaunchPlan, plan_map, plan_reduce
    buffer.mojo                   # DeviceTensor[dtype] (RAII)
  inference/
    engine.mojo                   # MaxModel, load_model, inference_available, engine_status, detect_quantization
  facade/
    api.mojo, __init__.mojo       # API pública: create_session, alloc_device_tensor, copy_*, map_f32_device, reduce_f32_device, infer…
src/tux_framework/                       # HAL Mojo nativo (-I src)
  __init__.mojo                   # VERSION y re-exports
  core/
    runtime.mojo                  # Runtime, discover(calibrate)/discover_with_gpu/refresh/diagnose, _build_table
    telemetry.mojo                # ENABLE_TELEMETRY, Telemetry, TelemetrySnapshot, begin/elapsed_cycles
  sys/
    cpuid.mojo                    # probe_x86_native (CPUID), probe_x86_text
    topology.mojo                 # Topology.probe (cachés, NUMA, P/E, VRAM)
    hwcaps.mojo                   # getauxval/riscv_hwprobe/sysctl y parsers
    devicetree.mojo               # DT_RULES, probe_arm/probe_riscv/probe_loongarch
    fs.mojo                       # path_exists, read_text_or_empty, read_proc_or_sys
    power.mojo                    # kernel_probe, cpu_governor, turbo_disabled, rt_runtime_us, irq_lines
    tuning.mojo                   # TuningState (cpuset/IRQ/governor/C-states/THP/RT/workqueue) y sondas cgroup/SMT/IRQ/isolcpus/housekeeping
    signals.mojo                  # StopWatcher (self-pipe), install_sigpipe_ignore
    log.mojo                      # Logger(module_name, min_level), would_emit
    datapath.mojo                 # simd_hash (hash no criptográfico determinista)
  memory/
    zerocopy.mojo                 # ZeroCopyInfo, DmaBufAllocator, UnifiedAppleAllocator
    pool.mojo                     # BufferPool (prefault), MAX_POOL_SLOTS, POOL_ALIGN
  exec/
    event.mojo, task.mojo, stream.mojo, graph.mojo
    queue.mojo                    # MpmcQueue, SeqLock, SnapshotAB
    reactor.mojo                  # read_hw_cycles, cpu_relax, Reactor (io_uring/epoll/kqueue/busy)
    executor.mojo                 # Executor, HalExecutor, TaskRingBuffer, watchdog, cuarentena, constant_time
    coro_ops.mojo                 # __async/__await confinados, await_* y runners
  dispatch/
    table.mojo, cost.mojo, specialization.mojo, fusion.mojo, registry.mojo
  plugin/
    driver_abi.mojo, hooks.mojo, loader.mojo
  backend/
    cpu_simd.mojo                 # scale_f32, scale_f32_scalar, sum_f32, crc32c
    plugin_bridge.mojo            # PluginBridge, PluginBackend
  gpu/                            # Ruta nativa Mojo: hw, init, kernels, driver
  crc/, crypto/                   # Catálogo CRC (112 variantes + crc32_combine) y AES/VAES/GHASH/SHA/DRBG
  ipc/                            # shm_channel (ABI 0x000230), uds_client/uds_server (SCM_RIGHTS), shm_page, corert
  net/raw_l2.mojo                 # Sockets L2 crudos AF_PACKET (Linux) / BPF (macOS)
  storage/resilience.mojo         # WAL con CRC-32C y golden image atómica
  wire/pdu_codec.mojo             # Helpers LE y crc32_ieee_two_segments
  rt/                             # fastclock (TSC/histograma/watchdog), sched (FIFO/CPUs/CpuList), policy (RT duro/blando), tdma (TokenBucket/TdmaCycle)
  api/hal.mojo                    # Config, discover(calibrate), discover_with_gpu, diagnose,
                                  # scale_f32_gpu, reduce_f32_gpu, crc, crc32c, stats, calibrate…
plugins/example/                  # plugin.toml, targets.mojo, hooks.mojo, csrc/driver_shim.c, CMakeLists.txt
sdk/include/tux_framework/tux_framework_abi.h   # ABI C canónica
tests/                            # 54 suites Mojo (unit, kat, integration, constant_time,
                                  # conformance, arch, performance), 3 modos, 15 fixtures, benchmarks
examples/                         # 5 ejemplos ejecutables
scripts/                          # run-tests.sh, run-modes.sh, build-release.sh, package-sdk.sh
tools/                            # ci/, bench/, wcet/, crcgen/
docs/                             # especificación, manuales, modularización, guías, diagramas
```

### 21.2. Documentación e índices

- Especificación: [ESPECIFICACION-FRAMEWORK-TUX-HETEROGENEO.md](ESPECIFICACION-FRAMEWORK-TUX-HETEROGENEO.md)
- Manual de desarrollo: [MANUAL-DESARROLLO-tux-framework.md](MANUAL-DESARROLLO-tux-framework.md)
- Modularización: [MODULARIZACION-tux-framework.md](MODULARIZACION-tux-framework.md)
- Criptografía: [CRYPTO-PERFORMANCE-REPORT.md](CRYPTO-PERFORMANCE-REPORT.md) y [guides/crypto.md](guides/crypto.md)
- Guías: [multiarch.md](guides/multiarch.md), [accelerators.md](guides/accelerators.md), [plugins.md](guides/plugins.md), [crypto.md](guides/crypto.md)
- Diagramas fuente: `docs/diagrams/layers.mmd`, `components.mmd`, `dispatch.mmd`, `lifecycle.mmd`, `e2e.mmd`, `crypto.mmd`
- Skills: resumen en [skills.md](skills.md); fuentes en `skills/mojo-tux-framework-*/SKILL.md`
- Reglas del repositorio: `.trae/rules/arquitectura-tux-framework.md` (mapa rápido de arquitectura), `.trae/rules/project.md`, `.trae/rules/karpathy-guidelines.md` y `.trae/rules/reestructuracion-segura.md`

### 21.3. Criterios de aceptación de una funcionalidad

Una funcionalidad se considera terminada en tux-framework cuando:

1. Está implementada sin asignación dinámica en runtime y sin advertencias C23.
2. Respeta determinismo, alineación y presupuesto WCET, declarando su impacto.
3. Tiene pruebas (unit/KAT/integration/conformance/arch según corresponda).
4. Pasa `pixi run check && pixi run test`; si toca C/ABI, también `pixi run build && pixi run sdk`.
5. Está documentada en la especificación, este manual, el manual de desarrollo, la guía/skill afectada y el mapa rápido `.trae/rules/arquitectura-tux-framework.md`.

---

<a id="f22"></a>
## 22. Fichas detalladas de funcionalidades

Cada ficha documenta una funcionalidad implementada con el mismo esquema:
**propósito general**, **casos de uso**, **funcionamiento interno paso a paso**,
**parámetros/entradas**, **valores devueltos**, **dependencias** y
**consideraciones técnicas**. Las fichas son autocontenidas y complementan las
vistas de conjunto de las secciones anteriores.

### <a id="f22-1"></a>22.1. `discover()` / `Runtime.discover()`

- **Propósito general:** detectar la CPU y los aceleradores del host y construir
  un `Runtime` inmutable con el grafo de dispositivos, el modelo de coste y la
  tabla de dispatch congelada.
- **Casos de uso:** inicialización de una sesión tux-framework, diagnóstico de hardware,
  tests de detección y pruebas de integración de la fachada.
- **Funcionamiento interno (paso a paso):**
  1. `_discover_cpu()` crea un descriptor neutro con `empty_device()`.
  2. Según `CompilationTarget`, aplica la sonda: `probe_x86` (x86), rama macOS,
     `probe_arm` (ARM), `probe_riscv` (RISC-V) o `probe_loongarch`.
  3. `ZeroCopyInfo.probe()` añade `DMA_BUF` y/o `UNIFIED_MEM` y amplía
     `mem_spaces`.
  4. Lee `/proc/sys/kernel/io_uring_disabled`; si existe y empieza por `"0"`,
     añade `IO_URING`.
  5. Crea `DeviceGraph`, añade la CPU y llama a `_probe_accelerators(graph, cpu)`.
  6. `_build_table(graph)` añade los slots CPU, los slots GPU/inferencia y
     ejecuta `freeze()`.
  7. Fija `OS.linux` o `OS.macos` según compilación, `ready=True` y devuelve el
     `Runtime`.
- **Entradas:** ninguna (consulta el entorno del sistema y el objetivo de
  compilación).
- **Valores devueltos:** `Runtime` con `graph`, `table`, `cost`, `os` y `ready`.
- **Dependencias:** `contracts/capabilities.mojo`, `contracts/domain.mojo`,
  `dispatch/cost.mojo`, `dispatch/table.mojo`, `memory/zerocopy.mojo`,
  `sys/cpuid.mojo`, `sys/devicetree.mojo`, `sys/fs.mojo`,
  `std.sys.info.CompilationTarget`.
- **Consideraciones técnicas:** invocar una sola vez al inicio; no consulta el
  sistema en rutas calientes. No crea contexto GPU real (solo comprueba nodos y
  capacidades); no asigna memoria dinámica. El presupuesto de especificación es
  ≤ 50 ms. Si cambia el hardware o se necesita reevaluar, usar `refresh()` fuera
  de rutas críticas.

### <a id="f22-2"></a>22.2. `diagnose(rt)` / `Runtime.diagnose()`

- **Propósito general:** producir un informe textual determinista del estado
  detectado (SO, número de dispositivos y capacidades por dispositivo).
- **Casos de uso:** registro de arranque, soporte al usuario, validación de
  entorno en CI y depuración de detección de aceleradores.
- **Funcionamiento interno (paso a paso):**
  1. Escribe la cabecera `tux-framework 0.1`.
  2. Añade la línea `os=<OS>` y `devices=<len(graph)>`.
  3. Recorre `0..len(graph)-1`, obtiene `DeviceDescriptor` con `graph.get(i)` y
     formatea `kind`, `backend`, `simd_bytes` y la máscara numérica `caps.bits`.
- **Entradas:** `rt: Runtime` (en `Runtime.diagnose()` no hay parámetros).
- **Valores devueltos:** `String` con el informe; no lanza y no modifica `rt`.
- **Dependencias:** `core/runtime.mojo`, `contracts/capabilities.mojo`,
  `contracts/domain.mojo` (enums `Writable`).
- **Consideraciones técnicas:** el formato de texto es informativo, no un ABI
  estable; `caps` es la máscara numérica, no un contador de capacidades. Coste
  acotado a `MAX_DEVICES = 8` entradas.

### <a id="f22-3"></a>22.3. `Runtime.refresh()`

- **Propósito general:** reconstruir el grafo, la tabla congelada, el modelo de
  coste, el SO y el estado `ready` a partir de un nuevo descubrimiento.
- **Casos de uso:** recarga explícita tras un cambio de hardware, drivers o
  política de entorno; tests de invalidez de planes.
- **Funcionamiento interno (paso a paso):**
  1. Llama a `Runtime.discover()` para obtener un `Runtime` fresco.
  2. Copia `graph`, `table`, `cost`, `os`, `crypto`, `sha`, `registry`,
     `telemetry`, `gpu_backend` y `ready` al `self` mutable.
- **Entradas:** `mut self: Runtime` (debe ser una variable mutable).
- **Valores devueltos:** `None`.
- **Dependencias:** `core/runtime.mojo` (`Runtime.discover`).
- **Consideraciones técnicas:** debe ejecutarse fuera de rutas calientes; las
  referencias a la tabla anterior dejan de ser válidas conceptualmente y la
  tabla nueva nace congelada. No hay asignación dinámica adicional salvo la
  inherente a `discover()`.

### <a id="f22-4"></a>22.4. `device_count(rt)`, `has_gpu(rt)` e `inference_available()`

- **Propósito general:** consultas rápidas de estado de la sesión sin volver a
  sondear hardware.
- **Casos de uso:** condicionar bucles de pruebas, mostrar información en
  ejemplos, elegir si merece la pena invocar operaciones GPU/inferencia.
- **Funcionamiento interno (paso a paso):**
  - `device_count`: devuelve `rt.graph.len()`.
  - `has_gpu`: delega en `rt.graph.has_kind(DeviceKind.gpu)`, que recorre los
    descriptores y exige `healthy=True`.
  - `inference_available()` (en `tux_framework_gpu`, re-exportado por `facade`) es una
    comprobación del motor MAX; la capa HAL no la expone para no depender de
    MAX. En modo combinado, el slot `OpId.infer` de `rt.table` queda habilitado
    en `Tier.accelerator` tras `discover_with_gpu(gpu)`.
- **Entradas:** `rt: Runtime`; `inference_available` sin parámetros.
- **Valores devueltos:** `Int` (`device_count`) o `Bool` (`has_gpu`,
  `inference_available`). No lanzan.
- **Dependencias:** `api/hal.mojo`, `contracts.capabilities`, `dispatch/table.mojo`,
  `tux_framework_gpu/inference/engine.mojo` (vía `facade`).
- **Consideraciones técnicas:** `inference_available` es una comprobación de
  plan y compilación; no carga ningún modelo. `has_gpu` puede ser `True` aunque
  el contexto GPU falle al crear buffers: la degradación ocurre en ejecución.

### <a id="f22-5"></a>22.5. `scale_f32(rt, src, dst, n, factor=2.0)`

- **Propósito general:** aplicar de forma transparente `dst[i] = src[i] * factor`
  sobre `n` elementos `Float32`, eligiendo CPU SIMD o GPU según el plan.
- **Casos de uso:** procesado de señales por lotes, normalización, escalado de
  tensores, pruebas de offload y benchmarks.
- **Funcionamiento interno (paso a paso):**
  1. Si `n < 0`, lanza `HalError(kind=invalid_argument)`.
  2. Si `n == 0`, retorna sin escribir.
  3. Resuelve `rt.table.resolve_with_config(OpId.map_f32, n, cfg)` y valida
     `wcet_ns <= cfg.budget_ns` (`HalErrorKind.wcet_exceeded`).
  4. Ejecuta `cpu_simd.scale_f32` (KSC vectorizado). `hal.map_f32` es un alias de
     `scale_f32` con la misma firma. La ruta Tier 0 es siempre CPU: el
     componente Mojo no depende de MAX.
- **Entradas:** `rt: Runtime`; `src: ImmPointer[Float32, _]`; `dst:
  MutPointer[Float32, _]`; `n: Int` (número de elementos); `factor: Float32`
  (por defecto `2.0`); `cfg: Config = Config.auto()`.
- **Valores devueltos:** `None`; lanza `HalError` (`invalid_argument`,
  `wcet_exceeded`).
- **Dependencias:** `dispatch/table.mojo`, `backend/cpu_simd.mojo`,
  `dispatch/specialization.mojo`, `contracts.errors`.
- **Consideraciones técnicas:** `src` y `dst` deben ser válidos para al menos
  `n` elementos y no solaparse. La ruta CPU es constante y determinista. Para
  offload GPU en modo combinado existe `hal.scale_f32_gpu(rt, gpu, src, dst, n,
  factor, cfg)`: si el slot resuelto es `Tier.accelerator` y no hay
  `cfg.realtime`, delegación en `gpu.offload_scale_f32`; si devuelve `False`
  degrada a CPU. El umbral de offload viene del `CostModel` (default `16384`).
  Para cadenas sin staging usar `DeviceTensor[dtype]` y `facade.map_f32_device`.

### <a id="f22-6"></a>22.6. `reduce_f32(rt, src, n)`

- **Propósito general:** calcular la suma secuencial determinista de `n`
  elementos `Float32`.
- **Casos de uso:** estadísticas de señales, checksums numéricos, validación de
  resultados de transformaciones y tests de integración.
- **Funcionamiento interno (paso a paso):**
  1. Si `n < 0`, lanza `HalError(invalid_argument)`.
  2. Si `n == 0`, devuelve `Float32(0)`.
  3. Resuelve `rt.table.resolve_with_config(OpId.reduce_f32, n, cfg)` y valida
     WCET.
  4. En la ruta Tier 0 llama a `cpu_simd.sum_f32(src, n)`, acumulando en
     orden `i = 0..n-1` (bit-idéntico a la referencia).
- **Entradas:** `rt: Runtime`; `src: ImmPointer[Float32, _]`; `n: Int`;
  `cfg: Config = Config.auto()`.
- **Valores devueltos:** `Float32` con la suma; lanza `HalError` si `n<0` o
  `wcet_exceeded`.
- **Dependencias:** `api/hal.mojo`, `backend/cpu_simd.mojo`, `contracts.errors`,
  `dispatch/table.mojo`.
- **Consideraciones técnicas:** `hal.reduce_f32` es siempre CPU SIMD. En modo
  combinado, `hal.reduce_f32_gpu(rt, gpu, src, n, cfg)` delega en
  `gpu.offload_reduce_f32` si el slot es `Tier.accelerator` y no hay
  `cfg.realtime`; el proveedor GPU ejecuta `reduce_on_state` (suma por bloque
  con warp shuffles + shared + fase fija de parciales, determinista). La GPU es
  determinista entre ejecuciones; el fallback CPU es bit-idéntico a
  `cpu_simd.sum_f32`. A n grande la asociatividad Float32 hace que la suma GPU
  difiera del acumulador secuencial (~0,7 % a 1M en el host de desarrollo) pero
  se aproxima más al valor exacto; los tests usan tolerancia. Hay slot GPU de
  `OpId.reduce_f32` con umbral `CostModel.break_even_elements(4)`; las
  operaciones sobre tensores de dispositivo no aplican umbral.

### <a id="f22-7"></a>22.7. `crc32c(rt, src, n)`

- **Propósito general:** calcular CRC-32C (Castagnoli, polinomio reflejado
  `0x82F63B78`, `init=0xFFFFFFFF`, `xorout=0xFFFFFFFF`) a través de la fachada
  Tier 0 y del plan congelado.
- **Casos de uso:** integridad de tramas, verificación de buffers, comparativas
  con el catálogo CRC y ejemplos de la fachada.
- **Funcionamiento interno (paso a paso):**
  1. Si `n < 0`, lanza `HalError(invalid_argument)`.
  2. Resuelve `rt.table.resolve(OpId.crc32c, n)`.
  3. Ejecuta `cpu_simd.crc32c(src, n)` (ruta bitwise reflejada en el backend).
- **Entradas:** `rt: Runtime`; `src: ImmPointer[UInt8, _]`; `n: Int` (bytes).
- **Valores devueltos:** `UInt32` con el CRC; lanza `HalError` si `n<0`.
- **Dependencias:** `api/hal.mojo`, `backend/cpu_simd.mojo`, `dispatch/table.mojo`,
  `contracts/errors.mojo`.
- **Consideraciones técnicas:** es la variante especializada y de bajo nivel de
  CRC-32C; para cualquier otra variante o para parámetros `init/xorout`
  arbitrarios en la fachada nueva usar `tux_framework.crc` ([§22.34](#f22-34)–[§22.42](#f22-42)).
  Hoy el plan solo registra el slot CPU para `OpId.crc32c`; no hay aceleración
  GPU de CRC. El resultado de `"123456789"` es `0xE3069283`.

### <a id="f22-8"></a>22.8. `Config` (`auto`, `with_policy`, `with_budget_ns`, `as_realtime`)

- **Propósito general:** representar de forma inmutable por valor las
  preferencias de planificación: política de memoria, backend preferente,
  presupuesto WCET y modo tiempo real.
- **Casos de uso:** construir configuraciones para el planificador futuro,
  pruebas de combinadores, documentación de políticas.
- **Funcionamiento interno (paso a paso):**
  1. `Config()` inicializa `policy=auto`, `prefer=unknown`, `budget_ns=0`,
     `realtime=False`.
  2. `Config.auto()` devuelve `Config()`.
  3. Cada `with_*`/`as_*` hace `self.copy()`, modifica el campo correspondiente
     y devuelve la nueva copia; `as_realtime()` fija `realtime=True` y
     `policy=staging`.
- **Entradas:** `policy: PlacementPolicy`; `budget_ns: UInt32`; sin parámetros
  en `auto()`/`as_realtime()`.
- **Valores devueltos:** `Config` (nuevo valor); los métodos no lanzan.
- **Dependencias:** `std.memory.placement.PlacementPolicy`, `core/domain.BackendId`.
- **Consideraciones técnicas:** los combinadores no mutan el original. Las
  operaciones Tier 0 actuales no reciben `Config`; los valores están disponibles
  para consumidores y tests, y su cableado en `discover()`/`scale_f32` es una
  ampliación futura documentada en [§18](#f18).

### <a id="f22-9"></a>22.9. `HalError` y `HalErrorKind`

- **Propósito general:** modelar errores recuperables con tipo cerrado y
  mensaje legible, base de la degradación segura de tux-framework.
- **Casos de uso:** validación de argumentos en la fachada, agotamiento de
  arena, timeout de tareas, manifiestos de plugin inválidos y búsqueda fallida
  de variantes CRC.
- **Funcionamiento interno (paso a paso):**
  1. `HalErrorKind` declara las categorías (`invalid_argument`,
     `out_of_memory`, `timeout`, `plugin_load_failed`, `not_found` emitidas;
     `not_supported`, `device_fault`, `kat_failed`, `wcet_exceeded` reservadas).
  2. `HalError` agrupa `kind`, `detail: String` y `device: Int32`.
  3. `write_to` escribe `HalError(<kind>: <detail>)` en un `Writer`.
- **Entradas:** no aplica; se construye con `@fieldwise_init`.
- **Valores devueltos:** no aplica; se lanza con `raise` y se captura con
  `except HalError as error` / `except HalErrorKind...`.
- **Dependencias:** `std.format.Writer` (`Writable`); sin imports de runtime.
- **Consideraciones técnicas:** `HalError` no es `ImplicitlyCopyable`; al
  relanzar se usa `raise error^` o `.copy()`. El campo `device` no aparece en el
  texto de `write_to`. No usar `abort` para errores recuperables.

### <a id="f22-10"></a>22.10. Enums de dominio y `MemorySpaceMask`

- **Propósito general:** definir un vocabulario cerrado y comparable para
  arquitectura, SO, tipo de dispositivo, fabricante, microarquitectura, backend,
  espacio de memoria y máscara de espacios.
- **Casos de uso:** rellenar descriptores en sondas, seleccionar backends,
  codificar espacios de `Buffer` y filtrar dispositivos.
- **Funcionamiento interno (paso a paso):**
  1. Cada enum declara casos finitos con `Equatable, ImplicitlyCopyable, Writable`.
  2. `MemorySpaceMask` empaqueta un `UInt32` con bits `HOST`..`SHARED_VIRTUAL`.
  3. `has(mask)` comprueba intersección no nula; `join` hace OR; `without` hace
     AND con complemento.
- **Entradas:** valores de enum; en `MemorySpaceMask`, `mask: UInt32` y `other: UInt32`.
- **Valores devueltos:** enums por valor; `Bool` en `has`; nueva
  `MemorySpaceMask` en `join`/`without`.
- **Dependencias:** ninguna externa.
- **Consideraciones técnicas:** los conjuntos de casos son parte del contrato;
  añadir un caso exige revisar `match` exhaustivos y probes. No uses centinelas
  enteros: usa `Arch.unknown`, `BackendId.unknown`, etc. `MemorySpaceMask` es
  máscara de bits, no colección dinámica.

### <a id="f22-11"></a>22.11. `CapabilitySet`

- **Propósito general:** representar en 64 bits las capacidades ISA, de
  acelerador y de sistema detectadas o requeridas.
- **Casos de uso:** describir CPU/SoC en `DeviceDescriptor`, consultar soporte
  vectorial, filtrar kernels por capacidades y registrar requisitos en
  `KernelSpec`.
- **Funcionamiento interno (paso a paso):**
  1. Almacena `bits: UInt64` en un struct `@fieldwise_init`.
  2. `has(cap)` comprueba `(bits & cap) != 0`.
  3. `add(cap)` devuelve copia con OR; `join(other)` hace OR de máscaras;
     `without(cap)` limpia bits.
  4. Las constantes están asignadas por grupos (ISA 0–12, aceleradores 16–19,
     sistema 24–27).
- **Entradas:** `cap: UInt64`; `other: CapabilitySet`; constructor con `bits`.
- **Valores devueltos:** `Bool` en `has`; nueva `CapabilitySet` en las demás
  operaciones.
- **Dependencias:** ninguna externa.
- **Consideraciones técnicas:** los números de bit forman parte del contrato de
  detección; no se reutilizan para capacidades distintas. Los métodos son
  `@inline(.always)` y sin asignación. Para combinar capacidades de una regla
  SoC se usa `CapabilitySet(rule.caps)` y `join`.

### <a id="f22-12"></a>22.12. `DeviceDescriptor`, `empty_device()` y `optimal_width`

- **Propósito general:** describir de forma alineada e inmutable un dispositivo
  descubierto (identidad, arquitectura, backend, capacidades y memoria).
- **Casos de uso:** resultados de sondas, entradas de `DeviceGraph`, selección de
  backend y cálculo del ancho SIMD óptimo para un tipo de dato.
- **Funcionamiento interno (paso a paso):**
  1. `empty_device()` construye un descriptor neutro con `healthy=False`,
     `Arch.unknown`, `BackendId.software` y `simd_bytes=16`.
  2. Las sondas rellenan sus campos (`arch`, `vendor`, `uarch`, `backend`,
     `caps`, `simd_bytes`, `cache_line`, ...).
  3. `optimal_width[dtype]()` calcula
     `max(self.simd_bytes // size_of[dtype](), 1)`.
- **Entradas:** ninguna en `empty_device()`; en `optimal_width`, el parámetro
  de compilación `dtype: DType`.
- **Valores devueltos:** `DeviceDescriptor` (descriptor) o `Int` (ancho de
  elementos SIMD).
- **Dependencias:** `contracts/domain.mojo`, `contracts/capabilities.mojo`, `std.math.max`,
  `std.sys.info.size_of`.
- **Consideraciones técnicas:** el struct está `@align(64)`; el orden de campos
  no debe cambiarse a la ligera por implicaciones de layout. `healthy=False`
  por defecto evita que un dispositivo no inicializado sea elegido. Los campos
  de memoria/rendimiento quedan en 0 si la sonda no los mide.

### <a id="f22-13"></a>22.13. `DeviceGraph`

- **Propósito general:** almacenar de forma fija y determinista hasta 8
  dispositivos descubiertos y seleccionar el preferente por tipo.
- **Casos de uso:** construir el grafo en `discover()`, consultar presencia de
  GPU/acelerador y resolver el dispositivo preferente para un backend.
- **Funcionamiento interno (paso a paso):**
  1. `__init__` crea `Array[DeviceDescriptor, MAX_DEVICES]` con `empty_device()`
     y `_count=0`.
  2. `add` escribe en `_count` y lo incrementa si hay hueco; si está lleno, no
     hace nada.
  3. `get(i)` devuelve el descriptor o `empty_device()` fuera de rango.
  4. `preferred(kind)` busca un dispositivo sano del tipo, luego una CPU, luego
     devuelve vacío.
- **Entradas:** `dev: DeviceDescriptor`; `kind: DeviceKind`; `i: Int`.
- **Valores devueltos:** `DeviceDescriptor`, `Bool` (`has_kind`), `Int` (`len`).
- **Dependencias:** `contracts/capabilities.mojo`, `contracts/domain.mojo`,
  `std.collections.Array`.
- **Consideraciones técnicas:** `MAX_DEVICES=8` es un límite fijo sin
  asignación dinámica; `add` satura silenciosamente (no lanza error). El orden
  de inserción determina el resultado de `preferred`, por lo que las sondas
  deben ser deterministas.

### <a id="f22-14"></a>22.14. `probe_x86(mut desc)` y `probe_x86_text(desc, cpuinfo)`

- **Propósito general:** detectar vendor, microarquitectura, backend,
  capacidades SIMD, criptográficas y CRC-32C en x86_64 mediante `CPUID` nativo
  (`inlined_assembly`) con `/proc/cpuinfo` como respaldo.
- **Casos de uso:** rama `CompilationTarget.is_x86()` de `Runtime.discover()`,
  diagnóstico de CPU y pruebas de detección con fixtures (sin depender del host).
- **Funcionamiento interno (paso a paso):**
  1. Inicializa `arch=x86_64`, `simd_bytes=16`, `cache_line=64`,
     `backend=software`.
  2. `probe_x86` intenta `probe_x86_native` (CPUID leaf 0/1/7/7.1/0x24) y
     complementa con `/proc/cpuinfo`; si CPUID no está disponible delega en
     `probe_x86_text`.
  3. Decodifica vendor por `AuthenticAMD`, `GenuineIntel`, `HygonGenuine`,
     `Zhaoxin`/`Shanghai`.
  4. Extrae `cpu family` y `model` con `_field` (clave `model\t` para no
     confundir con `model name`).
  5. Marca capacidades por tokens: `avx2` (añade AVX y AVX2), ` avx `, `avx512f`,
     `avx10`, `amx_tile`/`amx_bf16`; añade `CRC32_HW` si aparece `sse4_2` y
     `PCLMUL` si aparece `pclmulqdq`; ajusta `simd_bytes` a 32 o 64 y backend a
     `cpu_simd`.
  6. Clasifica `MicroArch` por familia/modelo (heurística Intel/AMD).
- **Entradas:** `mut desc: DeviceDescriptor` (se modifica in-place);
  `probe_x86_text` recibe además `cpuinfo: String` (texto real o fixture).
- **Valores devueltos:** `None`; el resultado queda en `desc`.
- **Dependencias:** `sys/fs.mojo` (`read_text_or_empty`),
  `contracts/capabilities.mojo`, `contracts/domain.mojo`.
- **Consideraciones técnicas:** `probe_x86_native` usa `std.sys.inlined_assembly`
  con `cpuid` y clobbers `eax/ebx/ecx/edx`; `probe_x86_text` valida flags con
  `tests/fixtures/cpuinfo_x86_sse42.txt` y texto sin `sse4_2`. Topología
  (cachés, VRAM, NUMA, `HYBRID_CORES`) se completa en `Runtime.discover()` vía
  `Topology.probe()`. Solo se invoca en descubrimiento, nunca en rutas calientes.

### <a id="f22-15"></a>22.15. `probe_arm(mut desc, compat, cpuinfo)` y `DT_RULES`

- **Propósito general:** detectar SoC ARM64, vendor, backend, capacidades SVE y
  reglas de plataforma combinando Device Tree (`compatible`) y `/proc/cpuinfo`.
- **Casos de uso:** host ARM64 Linux, host Apple Silicon (regla `apple,`),
  pruebas con fixtures sintéticos.
- **Funcionamiento interno (paso a paso):**
  1. Fija `arch=arm64`, `simd_bytes=16`, `cache_line=64`,
     `backend=cpu_simd` y añade `NEON`.
  2. Busca `sve2` o `sve` en `cpuinfo`; añade `SVE`/`SVE2` y `simd_bytes=32`;
     si aparecen `crc32`/`pmull` añade `CRC32_HW`/`PMULL`.
  3. Recorre `comptime for rule in DT_RULES` filtrando `rule.arch == Arch.arm64`.
  4. Si `rule.pat` aparece en `compat` o `cpuinfo`, asigna `vendor`, `uarch`,
     `backend`, une capacidades con `rule.caps` y retorna.
- **Entradas:** `mut desc: DeviceDescriptor`; `compat: String` (contenido de
  `/proc/device-tree/compatible` o equivalente); `cpuinfo: String`.
- **Valores devueltos:** `None`; modifica `desc`.
- **Dependencias:** `contracts/capabilities.mojo`, `contracts/domain.mojo`,
  `sys/devicetree.mojo` (`DT_RULES`, `DtRule`).
- **Consideraciones técnicas:** `DT_RULES` tiene 21 entradas y se recorre con
  `comptime for` (sin materializar `Array` en runtime); el orden de reglas
  decide coincidencias. `compat` puede estar vacío en sistemas sin DT; se pasa a
  fallback genérico con `NEON`. Los tokens `sve`/`sve2` dependen de la cadena de
  `Features`; pueden requerir validación en hardware real.

### <a id="f22-16"></a>22.16. `probe_riscv(mut desc, cpuinfo)`

- **Propósito general:** detectar vendor, microarquitectura y soporte RVV en
  RISC-V 64.
- **Casos de uso:** host RISC-V 64, fixtures SpacemiT X100, pruebas de detección.
- **Funcionamiento interno (paso a paso):**
  1. Fija `arch=riscv64`, `simd_bytes=16`, `cache_line=64`,
     `backend=cpu_simd`.
  2. Asigna vendor/uarch por tokens (`spacemit`/`x100`, `sophgo`/`sg2042`,
     `starfive`, `thead`).
  3. Si `cpuinfo` contiene `rv64gcv`, ` rvv` o `vector`, añade `RVV`.
  4. Recorre `DT_RULES` filtrando `riscv64` y, si coincide `rule.pat` en
     `cpuinfo`, aplica vendor/uarch/backend/caps y retorna.
- **Entradas:** `mut desc: DeviceDescriptor`; `cpuinfo: String`.
- **Valores devueltos:** `None`; modifica `desc`.
- **Dependencias:** `contracts/capabilities.mojo`, `contracts/domain.mojo`,
  `sys/devicetree.mojo`.
- **Consideraciones técnicas:** `probe_riscv` es textual (fixtures); en host
  Linux `detect_cpu_caps()` invoca `riscv_hwprobe` (syscall 258) como sonda
  primaria y llama a `parse_riscv_hwprobe_ima_ext_0`. El token `"v"` aislado no se usa (evita
  falsos positivos); se buscan cadenas más específicas. Solo se invoca en
  `discover()`.

### <a id="f22-17"></a>22.17. `probe_loongarch(mut desc, cpuinfo)`

- **Propósito general:** detectar la variante LoongArch64 y las extensiones
  vectoriales LSX/LASX.
- **Casos de uso:** host LoongArch64 y fixtures `cpuinfo_loongarch.txt`.
- **Funcionamiento interno (paso a paso):**
  1. Fija `arch=loongarch64`, `vendor=loongson`, `simd_bytes=16`,
     `cache_line=64`, `backend=cpu_simd`.
  2. Si `cpuinfo` contiene `lasx`, añade `LSX` y `LASX` con `simd_bytes=32`.
  3. Si contiene `lsx`, añade `LSX` con `simd_bytes=16`.
- **Entradas:** `mut desc: DeviceDescriptor`; `cpuinfo: String`.
- **Valores devolvidos:** `None`; modifica `desc`.
- **Dependencias:** `contracts/capabilities.mojo`, `contracts/domain.mojo`.
- **Consideraciones técnicas:** no aplica `DT_RULES`; la detección es directa por
  tokens de `Features`. En Linux real, `detect_loongarch_hwcaps_native()`
  consulta `getauxval(AT_HWCAP)` y se une a la sonda textual. El backend queda
  siempre `cpu_simd`.

### <a id="f22-18"></a>22.18. `ZeroCopyInfo.probe()`, `DmaBufAllocator` y `UnifiedAppleAllocator`

- **Propósito general:** detectar mecanismos zero-copy y asignar memoria
  compartida CPU/GPU sin copias (DMA-BUF en Linux, UMA en Apple Silicon).
- **Casos de uso:** decidir `DMA_BUF`/`UNIFIED_MEM` en `discover()`, crear
  buffers `dmabuf`/`managed` y ejecutar `scale_f32_zero_copy`.
- **Funcionamiento interno (paso a paso):**
  1. `_dma_heap_accessible()` intenta `open`/`close` de `/dev/dma_heap/system`.
  2. `ZeroCopyInfo.probe()` devuelve `dma_buf_available` y `unified_available`
     (macOS); `kind()` elige `dmabuf`, `unified` o `none`.
  3. `DmaBufAllocator(bytes)` calcula capacidad alineada a 4096 B, intenta
     `ioctl(DMA_HEAP_IOCTL_ALLOC)` + `mmap(MAP_SHARED)` y, si falla, usa
     `mmap` anónimo (`is_dma_buf() == False`). `__deinit__` hace `munmap`+`close`.
  4. `UnifiedAppleAllocator(bytes)` mapea página y alinea a 16 KiB
     (`_PAGE_APPLE`); `__deinit__` libera el mapeo.
  5. `begin_cpu_access()`/`end_cpu_access()` emiten `DMA_BUF_IOCTL_SYNC` con
     `START`/`END|READ|WRITE` si hay fd (no-op en respaldo/unified).
  6. `to_buffer[dtype, space](len)` valida `len*sizeof <= bytes` y devuelve
     `Buffer` no propietario sobre la memoria; `is_shared_memory()` lo señala.
- **Entradas:** `bytes: Int` (>0) o `len` en `to_buffer`.
- **Valores devueltos:** `ZeroCopyInfo`/`ZeroCopyKind`; asignadores RAII;
  `Buffer`; `fd: Int32`.
- **Dependencias:** `std.ffi.external_call`, `std.memory`, `Buffer`,
  `sys/fs.mojo.path_exists`.
- **Consideraciones técnicas:** el respaldo garantiza funcionamiento cuando el
  dma-heap es inaccesible (p. ej. permisos `root`). Las vistas `Buffer` no
  mantienen vivo el asignador. `scale_f32_zero_copy` usa
  `DeviceContext.wrap_host_memory` (Metal exige base y longitud de página) y
  devuelve `False` para degradar al staging; en macOS `unified_available` es
  siempre `True` y en Linux `False`.

### <a id="f22-19"></a>22.19. Utilidades `sys/fs.mojo` (`path_exists`, `read_text_or_empty`, `read_proc_or_sys`)

- **Propósito general:** encapsular el acceso de solo lectura a sysfs/procfs y
  rutas del sistema sin propagar errores de E/S.
- **Casos de uso:** sondas `probe_x86`, `ZeroCopyInfo`, lectura de
  `io_uring_disabled` y detección de nodos de dispositivo.
- **Funcionamiento interno (paso a paso):**
  1. `path_exists` llama a `Path(path).exists()` y devuelve el `Bool`.
  2. `read_text_or_empty` ejecuta `Path(path).read_text()` dentro de
     `try/except`; ante cualquier fallo devuelve `String("")`.
  3. `read_proc_or_sys` es un alias semántico de `read_text_or_empty`.
- **Entradas:** `path: String`.
- **Valores devueltos:** `Bool` o `String` (vacío si falla).
- **Dependencias:** `std.pathlib.Path`.
- **Consideraciones técnicas:** no lanza errores; leer ficheros completos sin
  límite de tamaño es aceptable solo para `/proc`/`/sys` pequeños. Las rutas
  pasan por `Path`, que puede asignar memoria; estas funciones se usan en
  descubrimiento, no en rutas calientes.

### <a id="f22-20"></a>22.20. `PlacementPolicy` y `choose_policy(available, realtime)`

- **Propósito general:** clasificar cómo colocar datos entre host y dispositivo
  y seleccionar una política preferente según los espacios disponibles y el modo
  tiempo real.
- **Casos de uso:** planificación de memoria, tests de colocación, decisión
  staging vs zero-copy.
- **Funcionamiento interno (paso a paso):**
  1. `PlacementPolicy` enumera `auto`, `managed`, `zerocopy`, `staging`,
     `device_resident`.
  2. Si `realtime == True`, devuelve `staging`.
  3. Si no, comprueba `available & MemorySpaceMask.MANAGED` → `managed`.
  4. Si no, `available & MemorySpaceMask.DMABUF` → `zerocopy`.
  5. En otro caso, `staging`.
- **Entradas:** `available: UInt32` (máscara de espacios); `realtime: Bool`.
- **Valores devueltos:** `PlacementPolicy`.
- **Dependencias:** `contracts/domain.mojo` (`MemorySpaceMask`).
- **Consideraciones técnicas:** `choose_policy` nunca devuelve `auto` ni
  `device_resident`; esos son valores declarativos de `Config`. El orden de
  prioridad es determinista y no depende del sistema de archivos.

### <a id="f22-21"></a>22.21. `Buffer[dtype, space]`

- **Propósito general:** ofrecer una vista tipada, no propietaria y con versión
  lógica sobre memoria ya asignada, codificando el espacio de memoria en el
  tipo (`type-state`).
- **Casos de uso:** buffers de trabajo sobre arenas, paso de vistas a kernels
  CPU y marcado de versiones para dependencias asíncronas.
- **Funcionamiento interno (paso a paso):**
  1. `__init__(ptr, len, version=0)` guarda puntero mutable, longitud, versión y
     `_device = None` (buffer host/managed).
  2. `__init__(device_buf, len)` (device) obtiene `device_ptr().unsafe_ptr()`,
     fija longitud/versión y guarda `Optional[DeviceBuffer[Self.dtype]]` con RAII
     (el destructor del `DeviceBuffer` libera la memoria del dispositivo).
  3. `unsafe_ptr()` devuelve el puntero interno; `len`, `memory_space`, `version`
     e `is_device()` consultan el estado.
  4. `copy_from`/`fill` vectorizan con `vectorize[ancho, unroll_factor=4]` (y
     `comptime assert` impide usarlos en `MemorySpace.device`).
  5. Para device: `copy_host_to_device`, `copy_device_to_host`, `fill_device` y
     `synchronize` delegan en `DeviceBuffer` (`enqueue_copy_from/to`,
     `enqueue_fill`, `context().synchronize()`); `has_device_buffer()` expone la
     posesión y `_device_handle()` queda como acceso interno para los adaptadores
     (la API pública no filtra tipos de MAX: ADR-09).
  6. `bump_version` incrementa `UInt32`.
- **Entradas:** parámetros de compilación `dtype: DType`, `space: MemorySpace`;
  constructores `(ptr, len, version=0)` y `(device_buf, len) raises`;
  `copy_from` recibe `ImmPointer`; `fill` recibe `Scalar`; los métodos device
  reciben punteros host.
- **Valores devueltos:** `unsafe_ptr`, `len`, `memory_space`, `version`,
  `is_device`, `has_device_buffer`; los métodos de copia/relleno devuelven `None`.
- **Dependencias:** `std.algorithm.functional.vectorize`,
  `std.collections.optional.Optional`, `std.sys.info.simd_width_of`,
  `max.gpu.host.DeviceBuffer`, `std.memory` (`ImmPointer`, `MutPointer`),
  `core/domain.MemorySpace`.
- **Consideraciones técnicas:** para host/managed `Buffer` es `Movable` y no
  propietario (el dueño es la arena o el backend); para `MemorySpace.device`
  es propietario del `DeviceBuffer` vía RAII. No hay comprobación de límites ni
  de solape. La versión no la consume todavía el backend GPU. Medición en host
  Ryzen 7 4800H (`taskset -c 0`, 2^18 Float32): `copy_from` SIMD ≈ 10,9 B/ciclo
  TSC frente a 3,8 B/ciclo del bucle escalar (2,9×); `fill` SIMD ≈ 20,5 B/ciclo
  TSC.

### <a id="f22-22"></a>22.22. `ArenaAllocator` y `trait Allocator`

- **Propósito general:** proporcionar asignación determinista de tipo *bump*
  con alineación configurable (64 B por defecto) sin `malloc`/`free` en rutas
  de ejecución.
- **Casos de uso:** buffers temporales en rutas de control, buffers tipados con
  `allocate_buffer`, tests de agotamiento y alineación.
- **Funcionamiento interno (paso a paso):**
  1. El constructor reserva `alloc(Layout[UInt8, alignment=.of_bytes[64]()](length=capacity))`
     (base alineada a 64 B), obtiene el puntero base con
     `unsafe_origin_cast[MutUntrackedOrigin]()` y fija `offset=0`,
     `_align=max(alignment, 64)`.
  2. `allocate(bytes, align)` rechaza `bytes < 0` con
     `HalError(invalid_argument)`, calcula `a=max(align, self._align)` y
     `next=align_up(offset, a)`; si `next + bytes > capacity` lanza
     `HalError(out_of_memory)`; actualiza `offset` y devuelve
     `base.unsafe_offset(next)`.
  3. `deallocate(ptr)` es no-op (liberación colectiva).
  4. `allocate_buffer[dtype, space](len)` calcula `len * size_of[dtype]()`,
     llama a `allocate` y hace `unsafe_bitcast[Scalar[dtype]]()`.
  5. `__deinit__(deinit self)` libera con `dealloc(self._storage^)`.
- **Entradas:** `capacity: Int`, `alignment: Int = 64`; `bytes: Int`,
  `align: Int`; `len: Int` (y parámetros de compilación `dtype`, `space`).
- **Valores devueltos:** `allocate` → `MutPointer[UInt8, MutUntrackedOrigin]`;
  `allocate_buffer` → `Buffer[dtype, space]`; `used_bytes`/`capacity_bytes` →
  `Int`; `allocate` y `allocate_buffer` lanzan `HalError`.
- **Dependencias:** `std.memory` (`Allocation`, `Layout`, `alloc`, `dealloc`,
  `MutPointer`), `std.origin`, `std.math` (`align_up`, `max`),
  `std.sys.info.size_of`, `contracts/errors.mojo`, `tux_framework_common/memory/buffer.mojo`.
- **Consideraciones técnicas:** `ArenaAllocator` es `Movable` con destructor
  propio; el `Allocation` solo se libera al destruir la arena. `alloc` se usa
  únicamente en construcción y `dealloc` en destrucción; CI prohíbe
  `malloc`/`free` en `src/`. La base y cada asignación tienen alineación mínima
  de 64 B (`max(align, self._align)` con `_align >= 64`), evitando cache-line
  splits; `bytes < 0` lanza `invalid_argument` sin consultar capacidad.
  El trait `Allocator` declara `allocate(...) raises HalError` y
  `deallocate(...)` como métodos requeridos (`...`).

### <a id="f22-23"></a>22.23. `Event`

- **Propósito general:** representar un evento de sincronización lógico entre
  operaciones y streams con estado listo/no listo determinista.
- **Casos de uso:** `Stream.enqueue_event`, contadores de sincronización y
  tests de estado asíncrono.
- **Funcionamiento interno (paso a paso):**
  1. `Event.completed()` crea el evento con `_ready=True`; `Event.pending()` con
     `_ready=False`.
  2. `query()` devuelve `_ready`.
  3. `wait()` no bloquea en el backend síncrono (solo lee el estado).
  4. `record()` y `signal()` fijan `_ready=True`.
- **Entradas:** constructor posicional `Event(True/False)` (vía `@fieldwise_init`);
  métodos sin parámetros.
- **Valores devolvidos:** `query() -> Bool`; `wait`, `record`, `signal` → `None`;
  factorías → `Event`.
- **Dependencias:** ninguna externa.
- **Consideraciones técnicas:** es un evento lógico, no un objeto del runtime
  GPU; `wait()` no puede fallar ni bloquear. `Event` es `ImplicitlyCopyable` y
  ligero (un `Bool`).

### <a id="f22-24"></a>22.24. `Task[T]`

- **Propósito general:** modelar un resultado diferido tipado con estado de
  completado, cancelación y error de timeout.
- **Casos de uso:** abstracción de trabajo asíncrono, tests de contrato de
  resultados y ejemplos de manejo de errores.
- **Funcionamiento interno (paso a paso):**
  1. `Task.completed(value)` y `Task.pending(value)` construyen el struct con
     `_value` copiado y `_ready` correspondiente.
  2. `ready()` devuelve `_ready`.
  3. `wait(mut self)` comprueba `_ready`: si es falso lanza
     `HalError(timeout)`; si es verdadero devuelve `self._value.copy()`.
  4. `cancel(mut self)` si no está lista fija `_ready=True` y devuelve `True`;
     si ya estaba lista devuelve `False`.
- **Entradas:** parámetro genérico `T: Copyable & Defaultable & Deinitable`;
  `value: Self.T`.
- **Valores devueltos:** `ready/cancel -> Bool`; `wait -> Self.T` o lanza
  `HalError`; factorías → `Task[T]`.
- **Dependencias:** `contracts/errors.mojo` (`HalError`, `HalErrorKind.timeout`).
- **Consideraciones técnicas:** `Task` es `Copyable, Movable`; `wait` devuelve
  copia del valor. No hay hilos ni ejecución en segundo plano: el estado
  cambia solo por `completed`, `pending` o `cancel`. `cancel` no deshace un
  resultado ya listo.

### <a id="f22-25"></a>22.25. `Stream`

- **Propósito general:** agrupar lógicamente operaciones de un dispositivo,
  contar trabajo pendiente, emitir eventos y capturar un grafo de comandos.
- **Casos de uso:** agrupación lógica de operaciones, captura para replay y
  tests de sincronización determinista.
- **Funcionamiento interno (paso a paso):**
  1. `__init__(device_id=-1)` fija `device_id` y `pending=0`.
  2. `enqueue_event()` incrementa `pending` y devuelve `Event.completed()`.
  3. `wait(ev)` acepta el evento sin bloquear.
  4. `synchronize()` pone `pending=0`.
  5. `capture()` devuelve `CommandGraph(self.device_id)`.
  6. `enqueue_graph(graph, rt)` y `submit_graph(graph, rt)` incrementan `pending`,
     reproducen el grafo y devuelven `Event.completed()` / `Task[Int]`; `cancel()`
     reinicia `pending`.
- **Entradas:** `device_id: Int32`; `ev: Event` en `wait`; `graph`/`rt` en los
  métodos de grafo.
- **Valores devueltos:** `enqueue_event -> Event`; `capture -> CommandGraph`;
  `enqueue_graph -> Event`; `submit_graph -> Task[Int]`; `cancel -> Bool`;
  `wait`, `synchronize` → `None`.
- **Dependencias:** `exec/event.mojo`, `exec/graph.mojo`, `exec/task.mojo`,
  `core/runtime.mojo`, `contracts/errors.mojo`.
- **Consideraciones técnicas:** `pending` es un contador lógico sin límite; no
  existe cola real ni ejecución concurrente. `Stream` es `ImplicitlyCopyable`
  por sus campos escalares; si se añaden campos con estado mutable, revisar la
  conformidad.

### <a id="f22-26"></a>22.26. `CommandNode` y `CommandGraph`

- **Propósito general:** grabar hasta 32 comandos en memoria fija y
  reproducirlos de forma determinista y sin asignaciones (Fase IV-B).
- **Casos de uso:** cadenas repetitivas `map`/`reduce`/`crc`, captura desde
  `Stream`, replay ≥5× y cancelación segura.
- **Funcionamiento interno (paso a paso):**
  1. `CommandNode` contiene `op: OpId`, `src_addr`, `dst_addr`, `count` y
     `scalar_arg: Float32`.
  2. `CommandGraph` guarda `Array[CommandNode, 32]`, `Array[DispatchSlot, 32]`,
     `_len` y `_prepared`; `record` valida `count>=0`, rechaza el nodo 33 con
     `out_of_memory` ("grafo lleno (32 nodos)") e invalida `_prepared`.
  3. `prepare(rt)` llama a `rt.table.resolve_with_config` una vez por nodo y
     almacena el `DispatchSlot`; `replay(rt)` no vuelve a resolver.
  4. `replay(rt)` ejecuta los nodos en orden FIFO: `map_f32`/`generic` usan
     `scale_on_state` si el slot es acelerador (fallback
     `cpu_simd.scale_f32`), `reduce_f32` usa `reduce_f32_persistent` o
     `cpu_simd.sum_f32` y escribe en `dst_addr`, `crc32c`/`crc` escriben el
     CRC-32C en `dst_addr`, `infer` lanza `not_supported`.
  5. `cancel()` descarta nodos pendientes (`True` si había) y deja el grafo
     reutilizable; `node(index)` accede con validación.
- **Entradas:** `CommandNode`; `rt: Runtime` en `prepare`/`replay`.
- **Valores devueltos:** `record/prepare/cancel` → `None`/`Bool`;
  `count/replay -> Int`; `node -> CommandNode`; `is_prepared -> Bool`.
- **Dependencias:** `dispatch/table.mojo`, `core/runtime.mojo`,
  `backend/cpu_simd.mojo`, `tux_framework_gpu/operators/general.mojo`, `contracts/config.mojo`.
- **Consideraciones técnicas:** el array fijo elimina `malloc` en grabación y
  replay; las direcciones son punteros sin propietario, el llamador mantiene
  viva la memoria. `replay` es síncrono y determinista; en GPU el mapa puede
  degradar a CPU si el staging falla. `OpId.infer` no se reproduce.

### <a id="f22-27"></a>22.27. `OpId`, `Tier`, `DispatchSlot` y `DispatchTable`

- **Propósito general:** definir el plan de ejecución congelado que asigna cada
  operación y tamaño a un tier/backend con umbral y WCET declarados.
- **Casos de uso:** resolver `map_f32`, `reduce_f32`, `crc32c`, `infer` y
  operaciones genéricas; decidir offload por umbral; tests de dispatch.
- **Funcionamiento interno (paso a paso):**
  1. `OpId` enumera operaciones; `Tier` ordena `software` (0), `cpu_simd` (1),
     `accelerator` (2).
  2. `DispatchSlot` agrupa `op`, `tier`, `backend`, `threshold`, `wcet_ns`,
     `enabled`.
  3. `DispatchTable.__init__` crea `Array[DispatchSlot, 16]` con slots vacíos y
     `_frozen=False`.
  4. `add` inserta si `_count < 16`; `freeze` marca `_frozen=True`.
  5. `resolve(op, elems)` aborta si no está congelada; busca el mayor tier
     habilitado con `op` y `elems >= threshold`; si no, elige el menor tier
     habilitado; si no hay slots de la op, devuelve un slot software universal
     (`threshold=0, enabled=True`).
- **Entradas:** `slot: DispatchSlot`; `op: OpId`; `elems: Int`.
- **Valores devueltos:** `add/freeze` → `None`; `is_frozen -> Bool`;
  `len -> Int`; `resolve -> DispatchSlot`.
- **Dependencias:** `std.collections.Array`, `std.os.abort`,
  `core/domain.BackendId`.
- **Consideraciones técnicas:** la tabla se usa solo tras `freeze()`; `resolve`
  está `@inline(.always)`, no asigna memoria y no consulta el sistema. `add` en
  tabla llena ignora el slot. El fallback universal no depende de capacidades.
  El orden de slots con mismo tier no altera la elección (se queda con el
  primero de mejor rank).

### <a id="f22-28"></a>22.28. `CostModel`

- **Propósito general:** estimar el umbral de elementos a partir del cual el
  offload a acelerador es rentable frente a ejecutar en CPU.
- **Casos de uso:** calcular `DispatchSlot.threshold` en `_build_table()`,
  estimar tiempos CPU/GPU, tests de umbral y validación de benchmarks.
- **Funcionamiento interno (paso a paso):**
  1. `CostModel.calibrated()` devuelve valores `cpu_bw_mb_s=20000`,
     `accel_bw_mb_s=300000`, `link_mb_s=12000`, `launch_us=10`, `sync_us=5`.
  2. `break_even_elements(bpe)` calcula
     `num = accel_b*link_b - cpu_b*link_b - 2*cpu_b*accel_b`.
  3. Si `num <= 0`, devuelve `16384` (default conservador).
  4. Si `num > 0`, calcula `(overhead*cpu_b*accel_b*link_b) // (bpe*num)` y lo
     acota a `[1024, 1048576]`.
  5. `estimated_cpu_us` y `estimated_accel_us` estiman tiempo por ancho de banda,
     enlace bidireccional y overhead.
  6. `measure_empirical[P: GpuProvider](mut provider)` mide en < 2 ms el ancho
     de banda CPU (`scale_f32_dispatch`, 2×128 KiB en arena), y con GPU el
     lanzamiento/sincronización, copia host↔device y device→device; la arena
     se mantiene viva hasta el retorno. `Runtime` implementa `GpuProvider`.
- **Entradas:** campos del struct (tasas y latencias); `bytes_per_elem: Int = 4`;
  `elems: Int` en las estimaciones; `provider` en la medición empírica.
- **Valores devueltos:** `Int` (umbral, microsegundos estimados); `CostModel`
  en `measure_empirical`.
- **Dependencias:** `std.math.max/min`, `std.time.perf_counter_ns`,
  `ArenaAllocator`, `GpuState`/`BLOCK_SIZE`, `scale_f32_dispatch`.
- **Consideraciones técnicas:** aritmética entera sin asignación en la fórmula;
  el modelo analítico es conservador y solo se sustituye por valores medidos
  cuando el llamador usa `hal.calibrate` o `discover(calibrate=True)`. Si se
  recalibran constantes, deben actualizarse tests (`test_cost_model_kat`) y
  justificarse con benchmarks. El micro-benchmark degrada a valores analíticos
  si no hay GPU o si falla la ruta MAX.

### <a id="f22-29"></a>22.29. KSC: `scale_impl` y `scale_f32_dispatch`

- **Propósito general:** especializar en compilación el kernel de escalado
  `dst[i] = src[i] * factor` para el ancho SIMD real del objetivo, con `vectorize`
  y política de inlining.
- **Casos de uso:** ruta CPU de `scale_f32`, benchmarks SIMD y baseline de
  comparación con el backend GPU.
- **Funcionamiento interno (paso a paso):**
  1. `scale_impl[policy, width, unroll]` guarda `n > 0`.
  2. Define el closure `_body[w](i)` con captura `{imm dst, imm src, factor}`,
     que crea `SIMD[DType.float32, w](factor)` y almacena
     `src.unsafe_load[width=w](i) * f` en `dst.unsafe_store[width=w](i, ...)`.
  3. Ejecuta `vectorize[width, unroll_factor=unroll](n, _body)`, que gestiona
     el resto con anchos decrecientes.
  4. `scale_f32_dispatch` obtiene `simd_width_of[DType.float32]()` en
     compilación y elige con `comptime match`: 16→(2), 8→(4), 4→(4), resto→(1,1).
- **Entradas:** parámetros de compilación `policy: InlineLevel`, `width: Int`,
  `unroll: Int`; punteros `src: ImmPointer[Float32, _]`,
  `dst: MutPointer[Float32, _]`; `n: Int`; `factor: Float32`.
- **Valores devueltos:** `None`.
- **Dependencias:** `std.algorithm.functional.vectorize`,
  `std.builtin.inline_level.InlineLevel`, `std.memory` (`ImmPointer`,
  `MutPointer`), `std.sys.info.simd_width_of`.
- **Consideraciones técnicas:** no hay ramas por ancho en runtime; Mojo
  elimina los brazos no seleccionados. Los punteros son register-passable y se
  capturan como `imm` (capturar por `mut` no compila); la mutabilidad la da
  `MutPointer`. No comprueba límites ni solape. Debe coincidir con
  `scale_f32_scalar` (pruebas KAT para `n=0..39` y `n=4096`).

### <a id="f22-30"></a>22.30. `KernelRegistry` y `KernelSpec`

- **Propósito general:** mantener metadatos acotados de kernels (operación,
  capacidades requeridas y WCET declarado).
- **Casos de uso:** registro de kernels por backend, consulta de requisitos y
  tests de metadatos; base para futuros planificadores que filtren por
  capacidades.
- **Funcionamiento interno (paso a paso):**
  1. `KernelSpec` agrupa `op: OpId`, `required_caps: CapabilitySet`,
     `wcet_ns: UInt32`.
  2. `KernelRegistry.__init__` crea `Array[KernelSpec, 8]` con spec vacía
     (`op=generic`, caps 0, wcet 0) y `_count=0`.
  3. `register` inserta hasta 8; si está lleno, ignora.
  4. `get(i)` devuelve spec vacía fuera de rango; `find(op)` recorre y devuelve
     la primera coincidencia o spec vacía.
- **Entradas:** `spec: KernelSpec`; `i: Int`; `op: OpId`.
- **Valores devueltos:** `len -> Int`; `get/find -> KernelSpec`; `register` →
  `None`.
- **Dependencias:** `std.collections.Array`, `core/capabilities.CapabilitySet`,
  `dispatch/table.OpId`.
- **Consideraciones técnicas:** `MAX_KERNELS = 8` fijo y sin asignación
  dinámica. El registro no se consulta todavía desde `_build_table()` (ver
  [§18](#f18)); es metadata y no ejecuta kernels.

### <a id="f22-31"></a>22.31. `cpu_simd.scale_f32` y `scale_f32_scalar`

- **Propósito general:** ofrecer la ruta CPU rápida (KSC) y la referencia
  escalar de escalado de `Float32`.
- **Casos de uso:** ejecución CPU/fallback de `scale_f32`, KAT de equivalencia
  y benchmark SIMD frente a escalar.
- **Funcionamiento interno (paso a paso):**
  1. `scale_f32` (`@inline(.always)`) delega en `scale_f32_dispatch` con los
     mismos argumentos.
  2. `scale_f32_scalar` recorre `i in range(n)` y hace
     `dst.unsafe_store(i, src.unsafe_load(i) * factor)`.
- **Entradas:** `src: ImmPointer[Float32, _]`; `dst: MutPointer[Float32, _]`;
  `n: Int`; `factor: Float32 = 2.0` (solo `scale_f32` tiene default).
- **Valores devueltos:** `None`.
- **Dependencias:** `dispatch/specialization.mojo`, `std.memory`.
- **Consideraciones técnicas:** sin comprobación de `n` ni solape; el llamado
  debe garantizar buffers válidos. `scale_f32_scalar` es la referencia exacta
  para los KAT de KSC. La ruta KSC puede modificar `dst` en anchos SIMD y resto.

### <a id="f22-32"></a>22.32. `cpu_simd.sum_f32`

- **Propósito general:** calcular una suma secuencial determinista de `n`
  elementos `Float32`.
- **Casos de uso:** soporte de `hal.reduce_f32`, validaciones numéricas y
  ejemplos.
- **Funcionamiento interno (paso a paso):**
  1. Inicializa `acc = Float32(0)`.
  2. Recorre `i in range(n)` y acumula `acc += src.unsafe_load(i)`.
  3. Devuelve el acumulador.
- **Entradas:** `src: ImmPointer[Float32, _]`; `n: Int`.
- **Valores devueltos:** `Float32`.
- **Dependencias:** `std.memory.ImmPointer`.
- **Consideraciones técnicas:** el orden secuencial es parte del contrato de
  determinismo; no se usa reducción vectorial ni paralela para evitar cambios de
  redondeo. Para `n <= 0` el bucle no itera y devuelve `0.0`; la fachada valida
  `n < 0`.

### <a id="f22-33"></a>22.33. `cpu_simd.crc32c` (backend especializado)

- **Propósito general:** implementar CRC-32C Castagnoli bitwise reflejado para
  la fachada Tier 0, con parámetros `init`/`xorout` configurables.
- **Casos de uso:** `hal.crc32c`, pruebas KAT de CRC-32C, prueba de tiempo
  constante y ejemplo `crc_pipeline`.
- **Funcionamiento interno (paso a paso):**
  1. Inicializa `crc = init` (por defecto `0xFFFFFFFF`).
  2. Por cada byte: `crc ^= UInt32(byte)` y repite 8 veces: si el bit 0 está a
     1, `crc = (crc >> 1) ^ 0x82F63B78`; si no, `crc >>= 1`.
  3. Devuelve `crc ^ xorout` (por defecto `0xFFFFFFFF`).
- **Entradas:** `src: ImmPointer[UInt8, _]`; `n: Int`; `init: UInt32 =
  0xFFFFFFFF`; `xorout: UInt32 = 0xFFFFFFFF`.
- **Valores devueltos:** `UInt32`.
- **Dependencias:** `std.memory.ImmPointer`.
- **Consideraciones técnicas:** ruta bitwise con coste independiente del
  contenido de datos (base de la prueba de tiempo constante). Parámetros por
  defecto coinciden con `CRC-32/ISCSI` del catálogo ([§22.42](#f22-42)); no usa
  tabla ni instrucciones CLMUL en Mojo. Con `n=0` devuelve `init ^ xorout`
  (`0` con los defaults).

### <a id="f22-34"></a>22.34. `CrcParams` y `width_mask`

- **Propósito general:** normalizar en un struct inmutable los parámetros
  oficiales de una variante CRC y ofrecer la máscara de ancho para literales
  `UInt64`.
- **Casos de uso:** alimentar el motor CRC genérico, inspeccionar parámetros de
  una variante (`crc_params`), construir kernels CRC personalizados y validar
  KAT.
- **Funcionamiento interno (paso a paso):**
  1. `CrcParams` almacena `width: Int`, `poly: UInt64`, `init: UInt64`,
     `refin: Bool`, `refout: Bool`, `xorout: UInt64`, `check: UInt64`.
  2. `mask()` delega en `width_mask(self.width)`.
  3. `width_mask(width)` devuelve `0` si `width <= 0`, todos unos si
     `width >= 64`, o `(UInt64(1) << UInt64(width)) - 1` en otro caso.
- **Entradas:** constructor posicional/por nombre con los siete campos;
  `width: Int` en `width_mask`.
- **Valores devueltos:** `CrcParams` (valor copiable); `mask()`/`width_mask()` →
  `UInt64`.
- **Dependencias:** ninguna externa.
- **Consideraciones técnicas:** `poly` está en representación normal y sin el
  bit implícito de grado `width`; `init` y `xorout` usan la orientación del
  catálogo; `check` es el valor esperado para `"123456789"` (no lo usa el motor
  en producción, solo verificación). El motor acepta anchos 1..64; el catálogo
  usa 3..64.

### <a id="f22-35"></a>22.35. `crc_compute(params, src, n)` — motor bitwise

- **Propósito general:** calcular el CRC de cualquier ancho 1..64 con el modelo
  canónico parametrizado, sin asignación dinámica y con coste independiente del
  contenido de los datos.
- **Casos de uso:** implementación de referencia de las 112 variantes, validación
  de la ruta de tabla y slicing-by-16, CRC de parámetros personalizados y
  contextos de tiempo constante estricto.
- **Funcionamiento interno (paso a paso):**
  1. Si `width` no está en 1..64 devuelve `0` sin leer memoria; calcula
     `mask = width_mask(width)`, `poly = params.poly & mask` y `reg = init & mask`.
  2. Por cada byte `i in range(n)` en la rama `refin` o no `refin` (hoisteada
     fuera del bucle): invierte el byte con `reflect_byte` si `refin`.
  3. Procesa 8 bits por byte con `_crc_update_byte`: obtiene `ibit` y
     `top_bit`; `r = (r << 1) & mask`; `apply = 0 - (top_bit ^ ibit)` (0 o
     `0xFFFF...`); `r ^= poly & apply`. No hay ramas dependientes de datos.
  4. Si `refout`, invierte los `width` bits con `reflect_bits` (SWAR de 64 bits
     con máscaras y desplazamientos constantes; `guard width > 0`).
  5. Devuelve `(reg ^ (xorout & mask)) & mask`.
- **Entradas:** `params: CrcParams`; `src: ImmPointer[UInt8, _]`; `n: Int`
  (bytes; si `n <= 0` no procesa bytes pero sí aplica `refout`/`xorout`).
- **Valores devueltos:** `UInt64` con el CRC (bits no usados a cero); `0` si el
  ancho es inválido.
- **Dependencias:** `crc/params.mojo` (`CrcParams`, `width_mask`),
  `reflect_byte`, `reflect_bits`, `std.memory.ImmPointer`.
- **Consideraciones técnicas:** la ruta es segura contra `width` inválido sin
  leer el puntero; la validación estricta de `poly/init/xorout` y `n >= 0` se
  hace en `crc_validate_params`/`crc_compute_checked` ([§22.60](#f22-60)). Es la
  ruta más lenta pero constante en número de operaciones y sin accesos indexados
  por datos, adecuada para tiempo constante. El plan `CrcPlan.constant_time()`
  la selecciona explícitamente.

### <a id="f22-36"></a>22.36. `crc_compute_table(params, src, n)` — motor con tabla 256

- **Propósito general:** acelerar el cálculo de CRC para anchos múltiplos de 8
  procesando un byte por iteración con una tabla de 256 entradas construida en
  pila.
- **Casos de uso:** buffers grandes con variantes byte-alineadas (CRC-8/16/24/32/40/64),
  comparativa bitwise vs tabla y validación de equivalencia.
- **Funcionamiento interno (paso a paso):**
  1. Si `width < 8` o `width % 8 != 0`, delega en `crc_compute`.
  2. Construye `table: Array[UInt64, 256]` (2 KiB en pila): para cada índice,
     inicializa `reg = idx << (width-8)` y aplica 8 pasos MSB con `poly`.
  3. Inicializa `reg = init & mask`; por cada byte (reflejado si `refin`):
     `idx = ((reg >> (width-8)) ^ byte) & 0xFF` y
     `reg = ((reg << 8) & mask) ^ table[idx]`.
  4. Aplica `refout` y `xorout`, enmascara y devuelve.
- **Entradas:** mismas que `crc_compute`.
- **Valores devueltos:** `UInt64`.
- **Dependencias:** `std.collections.Array`, `crc/params.mojo`,
  `reflect_byte`, `reflect_bits`, `crc_compute`.
- **Consideraciones técnicas:** sin asignación dinámica (tabla en pila); construye
  la tabla en cada llamada, con coste fijo `256 * 8` pasos, rentable a partir de
  cientos de bytes (ver `crc_compute_auto`). Los índices de tabla dependen de los
  datos (posible efecto de caché); para garantía de tiempo constante usar
  `crc_compute`. Debe producir el mismo resultado que bitwise (verificado por
  los tests para las 79 variantes byte-alineadas).

### <a id="f22-37"></a>22.37. `crc_compute_auto(params, src, n)`

- **Propósito general:** seleccionar de forma determinista la ruta software más
  rápida según parámetros, ancho y tamaño sin conocer el hardware.
- **Casos de uso:** punto de entrada por defecto para buffers de tamaño
  desconocido, `crc_compute_alg` del catálogo y utilidades que no disponen de
  `Runtime`/`CrcPlan`.
- **Funcionamiento interno (paso a paso):**
  1. Si `width` no está en 1..64 devuelve `0` sin leer memoria.
  2. Si `is_crc32c_reflected(params)` o `is_crc32_ieee_reflected(params)`:
     refleja `init` de 32 bits con `reflected_init32` (atajo para 0 y
     `0xFFFFFFFF`), aplica `xorout` y llama a `crc32c_slicing8` o
     `crc32_ieee_slicing8` (tablas en `.rodata`).
  3. Si `n >= 512`, `width >= 8` y `width % 8 == 0`, llama a
     `crc_compute_table`.
  4. En cualquier otro caso llama a `crc_compute`.
- **Entradas:** `params: CrcParams`; `src: ImmPointer[UInt8, _]`; `n: Int`.
- **Valores devueltos:** `UInt64`.
- **Dependencias:** `crc_compute`, `crc_compute_table`, `crc/software.mojo`,
  `reflected_init32`, `is_crc32c_reflected`, `is_crc32_ieee_reflected`.
- **Consideraciones técnicas:** no consulta capacidades de hardware; para
  selección hardware usar `CrcPlan.from_caps` y `crc_compute_plan`
  ([§22.58](#f22-58)). La reflexión de `init` es necesaria porque los núcleos
  reflejados trabajan con estado reflejado y el modelo canónico con `init` en
  orientación normal; para `0` y `0xFFFFFFFF` coincide y evita el SWAR. No hay
  caché de tablas entre llamadas ni asignación dinámica; la elección no altera
  el resultado ni el determinismo.

### <a id="f22-38"></a>22.38. `CrcAlgorithm`, `CRC_COUNT` y `all_crc_algorithms()`

- **Propósito general:** enumerar de forma cerrada las 112 variantes del
  catálogo CRC RevEng soportadas y recorrerlas en orden determinista.
- **Casos de uso:** seleccionar una variante en código (`CrcAlgorithm.crc_16_modbus`),
  recorrer el catálogo en tests, construir herramientas de consulta o
  documentación.
- **Funcionamiento interno (paso a paso):**
  1. `CrcAlgorithm` declara un caso por variante con nombre `crc_<slug>`
     (`crc_3_gsm`, `crc_8_sae_j1850`, `crc_16_ibm_3740`, ...).
  2. `CRC_COUNT = 112` es el número de entradas.
  3. `all_crc_algorithms()` devuelve un `Array[CrcAlgorithm, CRC_COUNT]` en el
     orden del CSV (ancho ascendente y orden del catálogo).
- **Entradas:** ninguna.
- **Valores devueltos:** `Array[CrcAlgorithm, 112]` (por valor; el enum es
  `ImplicitlyCopyable`).
- **Dependencias:** `std.collections.Array`, `src/tux_framework/crc/catalog.mojo`
  (archivo generado).
- **Consideraciones técnicas:** el archivo `catalog.mojo` es generado por
  `tools/crcgen/generate_mojo_crc.py`; no editar a mano. `CrcAlgorithm` conforma
  `Equatable, ImplicitlyCopyable` (no `Writable`; para texto usar `crc_name`). Se
  excluye CRC-82/DARC por superar `UInt64`.

### <a id="f22-39"></a>22.39. `crc_name(alg)` y `crc_params(alg)`

- **Propósito general:** obtener el nombre canónico y los parámetros oficiales
  de una variante del catálogo a partir de su caso de enum.
- **Casos de uso:** diagnóstico, generación de tablas/documentación, tests KAT,
  construcción de parámetros para el motor o comparación con backend propio.
- **Funcionamiento interno (paso a paso):**
  1. `crc_name` ejecuta un `match` exhaustivo sobre los 112 casos y devuelve el
     literal `StaticString` con el nombre exacto del catálogo (p. ej.
     `"CRC-16/MODBUS"`, `"CRC-24/OPENPGP"`).
  2. `crc_params` ejecuta un `match` exhaustivo y devuelve
     `CrcParams(width, UInt64(poly), UInt64(init), refin, refout, UInt64(xorout), UInt64(check))`.
- **Entradas:** `alg: CrcAlgorithm`.
- **Valores devueltos:** `StaticString` (nombre); `CrcParams` (parámetros).
- **Dependencias:** `CrcParams`, `CrcAlgorithm`.
- **Consideraciones técnicas:** ambos `match` son exhaustivos (no hay rama
  `_`); si se añade una variante sin regenerar, el compilador lo detectará.
  `crc_name` no asigna memoria; la conversión a `String` se hace en el
  consumidor (`crc_find`, tests, impresión).

### <a id="f22-40"></a>22.40. `crc_find(name)` y `crc_compute_named(name, src, n)`

- **Propósito general:** resolver una variante CRC por nombre canónico o alias y
  calcular su CRC desde una cadena de texto.
- **Casos de uso:** configuración de protocolos por nombre, CLI/herramientas,
  compatibilidad con nombres habituales (`CRC-32C`, `CRC-16/CCITT-FALSE`,
  `CRC-16/Modbus`).
- **Funcionamiento interno (paso a paso):**
  1. `crc_find` comprueba primero alias exactos: `CRC-32` → `CRC-32/ISO-HDLC`,
     `CRC-32C` y `CRC-32C/iSCSI` → `CRC-32/ISCSI`,
     `CRC-16/CCITT-FALSE` → `CRC-16/IBM-3740`, `CRC-16/Modbus` → `CRC-16/MODBUS`.
  2. Si no es alias, obtiene `all_crc_algorithms()` y compara
     `String(crc_name(alg)) == name` en orden; devuelve el primer caso.
  3. Si no lo encuentra, lanza `HalError(kind=not_found)` con detalle
     `"variante CRC no encontrada: " + name`.
  4. `crc_compute_named` resuelve con `crc_find` y delega en
     `crc_compute_alg`.
- **Entradas:** `name: String`; `src: ImmPointer[UInt8, _]`; `n: Int`.
- **Valores devueltos:** `CrcAlgorithm`; `UInt64`; ambos `raises HalError`.
- **Dependencias:** `all_crc_algorithms`, `crc_name`, `crc_compute_alg`,
  `contracts/errors.mojo`.
- **Consideraciones técnicas:** la búsqueda es sensible a mayúsculas y lineal
  (`O(112)`), con conversiones `StaticString`→`String`; no usar en rutas
  calientes. Para uso repetido pre-resolver a `CrcAlgorithm` o `CrcParams`.
  El error `not_found` está tipado y se puede capturar por kind.

### <a id="f22-41"></a>22.41. `crc_compute_alg(alg, src, n)` y `crc_compute_alg_table(alg, src, n)`

- **Propósito general:** calcular el CRC de una variante del catálogo sin
  construir manualmente `CrcParams`, con elección de motor bitwise o tabla.
- **Casos de uso:** llamadas directas con caso de enum, tests KAT generados,
  comparación de rutas y uso en aplicaciones.
- **Funcionamiento interno (paso a paso):**
  1. `crc_compute_alg` obtiene `crc_params(alg)` y llama a `crc_compute_auto`
     (slicing-by-16 para CRC-32C/IEEE, tabla para byte-alineado grande y bitwise
     en el resto).
  2. `crc_compute_alg_table` obtiene `crc_params(alg)` y llama a
     `crc_compute_table` (ruta explícita de tabla 256, usada en comparativas).
- **Entradas:** `alg: CrcAlgorithm`; `src: ImmPointer[UInt8, _]`; `n: Int`.
- **Valores devueltos:** `UInt64`.
- **Dependencias:** `crc_params`, `crc_compute_auto`, `crc_compute_table`.
- **Consideraciones técnicas:** no lanzan y no validan `n` negativo (el bucle no
  procesa bytes y aplica `refout`/`xorout` igual que el motor); los llamadores de
  interfaz deben validar `n >= 0` o usar `crc_compute_plan_checked`
  ([§22.58](#f22-58)). La variante `_table` delega en bitwise para anchos no
  múltiplos de 8. La ruta hardware automática del catálogo se obtiene con
  `crc_compute_alg_plan`.

### <a id="f22-42"></a>22.42. Variantes CRC implementadas (catálogo oficial completo)

- **Propósito general:** implementar y documentar todas las variantes estándar
  del catálogo CRC RevEng con anchos de 3 a 64 bits, con polinomio, init, xorout
  y reflexiones oficiales.
- **Casos de uso:** integridad en protocolos industriales y de telecomunicaciones
  (CAN/CAN-FD, FlexRay, Modbus, PROFIBUS, DNP, USB, BLE, LTE, OpenPGP, NVMe,
  ZIP/ISO-HDLC, iSCSI, AUTOSAR, etc.), verificación de tramas y selección de
  variante por nombre o enum.
- **Funcionamiento interno (paso a paso):**
  1. Cada variante es una instancia del mismo motor genérico con su fila de
     parámetros de `tools/crcgen/crc_catalog.csv`.
  2. Se selecciona por `CrcAlgorithm.case` o por nombre con `crc_find`.
  3. `crc_compute` (bitwise) o `crc_compute_table` (tabla, si el ancho es
     múltiplo de 8) ejecuta el modelo MSB-first con reflexión de entrada/salida y
     `xorout`.
  4. El valor `check` de la tabla es el resultado esperado para la entrada ASCII
     `"123456789"`; cada fila tiene una prueba unitaria KAT en
     `tests/kat/test_crc_catalog_kat.mojo`.
- **Entradas:** `CrcAlgorithm` o nombre (`String`); puntero `src`; `n` bytes;
  opcionalmente `CrcParams` personalizados en el motor.
- **Valores devueltos:** `UInt64` con el valor de registro del CRC (ancho ≤ 64).
- **Dependencias:** `crc/params.mojo`, `crc/engine.mojo`, `crc/catalog.mojo`,
  `tools/crcgen/crc_catalog.csv`, `tools/crcgen/generate_mojo_crc.py`.
- **Consideraciones técnicas:**
  - `poly` se lista en representación normal (sin bit implícito); `RefIn` y
    `RefOut` pueden diferir y se aplican en el orden del modelo.
  - El valor devuelto es el registro numérico; **no** se reordena para la
    transmisión en cable (p. ej. Modbus suele enviar el CRC en little-endian).
  - Los anchos no múltiplos de 8 (3, 4, 5, 6, 7, 10, 11, 12, 13, 14, 15, 17,
    21, 30, 31) solo usan la ruta bitwise.
  - CRC-82/DARC queda fuera por el registro `UInt64`; si se necesita, requiere
    un motor de 128 bits.
  - Los 112 vectores KAT y la equivalencia tabla/bitwise están verificados.

**Familias cubiertas y detalles de uso:**

| Familia | Variantes clave | Uso típico |
|---|---|---|
| CRC-3/4/5/6/7 | GSM, ROHC, G-704, INTERLAKEN, EPC-C1G2, USB, CDMA2000, DARC, MMC, UMTS | Protocolos de control/telecomunicaciones de trama corta; anchos no byte-aligned |
| CRC-8 | 20 variantes (AUTOSAR, BLUETOOTH, CDMA2000, DARC, DVB-S2, GSM-A/B, HITAG, I-432-1, I-CODE, LTE, MAXIM-DOW, MIFARE-MAD, NRSC-5, OPENSAFETY, ROHC, SAE-J1850, SMBUS, TECH-3250, WCDMA) | Comunicaciones embebidas y periféricos (I2C SMBus, NFC, radiodifusión) |
| CRC-10/11/12/13/14/15 | ATM, CDMA2000, GSM, FlexRay, DECT, UMTS, BBC, DARC, CAN, MPT1327 | Radio/telecom y automoción; CRC-15/CAN es no byte-aligned |
| CRC-16 | 31 variantes (ARC, CDMA2000, CMS, DDS-110, DECT-R/X, DNP, EN-13757, GENIBUS, GSM, IBM-3740, IBM-SDLC, ISO-IEC-14443-3-A, KERMIT, LJ1200, M17, MAXIM-DOW, MCRF4XX, MODBUS, NRSC-5, OPENSAFETY-A/B, PROFIBUS, RIELLO, SPI-FUJITSU, T10-DIF, TELEDISK, TMS37157, UMTS, USB, XMODEM) | Automoción, industrial, USB, almacenamiento, RFID |
| CRC-17/21 | CRC-17/CAN-FD, CRC-21/CAN-FD | Trama CAN FD; MSB-first sin reflexión |
| CRC-24 | BLE, FLEXRAY-A/B, INTERLAKEN, LTE-A/B, OPENPGP, OS-9 | Radio, automoción, enlaces ópticos y OpenPGP |
| CRC-30/31 | CRC-30/CDMA, CRC-31/PHILIPS | Telefonía/control |
| CRC-32 | AIXM, AUTOSAR, BASE91-D, BZIP2, CD-ROM-EDC, CKSUM, ISCSI (CRC-32C), ISO-HDLC (CRC-32), JAMCRC, MEF, MPEG-2, XFER | Ethernet, ZIP, almacenamiento, medios, automoción |
| CRC-40 | CRC-40/GSM | GSM |
| CRC-64 | ECMA-182, GO-ISO, MS, NVME, REDIS, WE, XZ | Almacenamiento y protocolos de 64 bits |

**Tabla completa de variantes, parámetros oficiales y vector KAT `"123456789"`:**

| Variante | Ancho | Poly | Init | RefIn | RefOut | XorOut | Check (`"123456789"`) |
|---|---:|---|---|:---:|:---:|---|---|
| `CRC-3/GSM` | 3 | `0x3` | `0x0` | false | false | `0x7` | `0x4` |
| `CRC-3/ROHC` | 3 | `0x3` | `0x7` | true | true | `0x0` | `0x6` |
| `CRC-4/G-704` | 4 | `0x3` | `0x0` | true | true | `0x0` | `0x7` |
| `CRC-4/INTERLAKEN` | 4 | `0x3` | `0xF` | false | false | `0xF` | `0xB` |
| `CRC-5/EPC-C1G2` | 5 | `0x09` | `0x09` | false | false | `0x00` | `0x00` |
| `CRC-5/G-704` | 5 | `0x15` | `0x00` | true | true | `0x00` | `0x07` |
| `CRC-5/USB` | 5 | `0x05` | `0x1F` | true | true | `0x1F` | `0x19` |
| `CRC-6/CDMA2000-A` | 6 | `0x27` | `0x3F` | false | false | `0x00` | `0x0D` |
| `CRC-6/CDMA2000-B` | 6 | `0x07` | `0x3F` | false | false | `0x00` | `0x3B` |
| `CRC-6/DARC` | 6 | `0x19` | `0x00` | true | true | `0x00` | `0x26` |
| `CRC-6/G-704` | 6 | `0x03` | `0x00` | true | true | `0x00` | `0x06` |
| `CRC-6/GSM` | 6 | `0x2F` | `0x00` | false | false | `0x3F` | `0x13` |
| `CRC-7/MMC` | 7 | `0x09` | `0x00` | false | false | `0x00` | `0x75` |
| `CRC-7/ROHC` | 7 | `0x4F` | `0x7F` | true | true | `0x00` | `0x53` |
| `CRC-7/UMTS` | 7 | `0x45` | `0x00` | false | false | `0x00` | `0x61` |
| `CRC-8/AUTOSAR` | 8 | `0x2F` | `0xFF` | false | false | `0xFF` | `0xDF` |
| `CRC-8/BLUETOOTH` | 8 | `0xA7` | `0x00` | true | true | `0x00` | `0x26` |
| `CRC-8/CDMA2000` | 8 | `0x9B` | `0xFF` | false | false | `0x00` | `0xDA` |
| `CRC-8/DARC` | 8 | `0x39` | `0x00` | true | true | `0x00` | `0x15` |
| `CRC-8/DVB-S2` | 8 | `0xD5` | `0x00` | false | false | `0x00` | `0xBC` |
| `CRC-8/GSM-A` | 8 | `0x1D` | `0x00` | false | false | `0x00` | `0x37` |
| `CRC-8/GSM-B` | 8 | `0x49` | `0x00` | false | false | `0xFF` | `0x94` |
| `CRC-8/HITAG` | 8 | `0x1D` | `0xFF` | false | false | `0x00` | `0xB4` |
| `CRC-8/I-432-1` | 8 | `0x07` | `0x00` | false | false | `0x55` | `0xA1` |
| `CRC-8/I-CODE` | 8 | `0x1D` | `0xFD` | false | false | `0x00` | `0x7E` |
| `CRC-8/LTE` | 8 | `0x9B` | `0x00` | false | false | `0x00` | `0xEA` |
| `CRC-8/MAXIM-DOW` | 8 | `0x31` | `0x00` | true | true | `0x00` | `0xA1` |
| `CRC-8/MIFARE-MAD` | 8 | `0x1D` | `0xC7` | false | false | `0x00` | `0x99` |
| `CRC-8/NRSC-5` | 8 | `0x31` | `0xFF` | false | false | `0x00` | `0xF7` |
| `CRC-8/OPENSAFETY` | 8 | `0x2F` | `0x00` | false | false | `0x00` | `0x3E` |
| `CRC-8/ROHC` | 8 | `0x07` | `0xFF` | true | true | `0x00` | `0xD0` |
| `CRC-8/SAE-J1850` | 8 | `0x1D` | `0xFF` | false | false | `0xFF` | `0x4B` |
| `CRC-8/SMBUS` | 8 | `0x07` | `0x00` | false | false | `0x00` | `0xF4` |
| `CRC-8/TECH-3250` | 8 | `0x1D` | `0xFF` | true | true | `0x00` | `0x97` |
| `CRC-8/WCDMA` | 8 | `0x9B` | `0x00` | true | true | `0x00` | `0x25` |
| `CRC-10/ATM` | 10 | `0x233` | `0x000` | false | false | `0x000` | `0x199` |
| `CRC-10/CDMA2000` | 10 | `0x3D9` | `0x3FF` | false | false | `0x000` | `0x233` |
| `CRC-10/GSM` | 10 | `0x175` | `0x000` | false | false | `0x3FF` | `0x12A` |
| `CRC-11/FLEXRAY` | 11 | `0x385` | `0x01A` | false | false | `0x000` | `0x5A3` |
| `CRC-11/UMTS` | 11 | `0x307` | `0x000` | false | false | `0x000` | `0x061` |
| `CRC-12/CDMA2000` | 12 | `0xF13` | `0xFFF` | false | false | `0x000` | `0xD4D` |
| `CRC-12/DECT` | 12 | `0x80F` | `0x000` | false | false | `0x000` | `0xF5B` |
| `CRC-12/GSM` | 12 | `0xD31` | `0x000` | false | false | `0xFFF` | `0xB34` |
| `CRC-12/UMTS` | 12 | `0x80F` | `0x000` | false | true | `0x000` | `0xDAF` |
| `CRC-13/BBC` | 13 | `0x1CF5` | `0x0000` | false | false | `0x0000` | `0x04FA` |
| `CRC-14/DARC` | 14 | `0x0805` | `0x0000` | true | true | `0x0000` | `0x082D` |
| `CRC-14/GSM` | 14 | `0x202D` | `0x0000` | false | false | `0x3FFF` | `0x30AE` |
| `CRC-15/CAN` | 15 | `0x4599` | `0x0000` | false | false | `0x0000` | `0x059E` |
| `CRC-15/MPT1327` | 15 | `0x6815` | `0x0000` | false | false | `0x0001` | `0x2566` |
| `CRC-16/ARC` | 16 | `0x8005` | `0x0000` | true | true | `0x0000` | `0xBB3D` |
| `CRC-16/CDMA2000` | 16 | `0xC867` | `0xFFFF` | false | false | `0x0000` | `0x4C06` |
| `CRC-16/CMS` | 16 | `0x8005` | `0xFFFF` | false | false | `0x0000` | `0xAEE7` |
| `CRC-16/DDS-110` | 16 | `0x8005` | `0x800D` | false | false | `0x0000` | `0x9ECF` |
| `CRC-16/DECT-R` | 16 | `0x0589` | `0x0000` | false | false | `0x0001` | `0x007E` |
| `CRC-16/DECT-X` | 16 | `0x0589` | `0x0000` | false | false | `0x0000` | `0x007F` |
| `CRC-16/DNP` | 16 | `0x3D65` | `0x0000` | true | true | `0xFFFF` | `0xEA82` |
| `CRC-16/EN-13757` | 16 | `0x3D65` | `0x0000` | false | false | `0xFFFF` | `0xC2B7` |
| `CRC-16/GENIBUS` | 16 | `0x1021` | `0xFFFF` | false | false | `0xFFFF` | `0xD64E` |
| `CRC-16/GSM` | 16 | `0x1021` | `0x0000` | false | false | `0xFFFF` | `0xCE3C` |
| `CRC-16/IBM-3740` | 16 | `0x1021` | `0xFFFF` | false | false | `0x0000` | `0x29B1` |
| `CRC-16/IBM-SDLC` | 16 | `0x1021` | `0xFFFF` | true | true | `0xFFFF` | `0x906E` |
| `CRC-16/ISO-IEC-14443-3-A` | 16 | `0x1021` | `0xC6C6` | true | true | `0x0000` | `0xBF05` |
| `CRC-16/KERMIT` | 16 | `0x1021` | `0x0000` | true | true | `0x0000` | `0x2189` |
| `CRC-16/LJ1200` | 16 | `0x6F63` | `0x0000` | false | false | `0x0000` | `0xBDF4` |
| `CRC-16/M17` | 16 | `0x5935` | `0xFFFF` | false | false | `0x0000` | `0x772B` |
| `CRC-16/MAXIM-DOW` | 16 | `0x8005` | `0x0000` | true | true | `0xFFFF` | `0x44C2` |
| `CRC-16/MCRF4XX` | 16 | `0x1021` | `0xFFFF` | true | true | `0x0000` | `0x6F91` |
| `CRC-16/MODBUS` | 16 | `0x8005` | `0xFFFF` | true | true | `0x0000` | `0x4B37` |
| `CRC-16/NRSC-5` | 16 | `0x080B` | `0xFFFF` | true | true | `0x0000` | `0xA066` |
| `CRC-16/OPENSAFETY-A` | 16 | `0x5935` | `0x0000` | false | false | `0x0000` | `0x5D38` |
| `CRC-16/OPENSAFETY-B` | 16 | `0x755B` | `0x0000` | false | false | `0x0000` | `0x20FE` |
| `CRC-16/PROFIBUS` | 16 | `0x1DCF` | `0xFFFF` | false | false | `0xFFFF` | `0xA819` |
| `CRC-16/RIELLO` | 16 | `0x1021` | `0xB2AA` | true | true | `0x0000` | `0x63D0` |
| `CRC-16/SPI-FUJITSU` | 16 | `0x1021` | `0x1D0F` | false | false | `0x0000` | `0xE5CC` |
| `CRC-16/T10-DIF` | 16 | `0x8BB7` | `0x0000` | false | false | `0x0000` | `0xD0DB` |
| `CRC-16/TELEDISK` | 16 | `0xA097` | `0x0000` | false | false | `0x0000` | `0x0FB3` |
| `CRC-16/TMS37157` | 16 | `0x1021` | `0x89EC` | true | true | `0x0000` | `0x26B1` |
| `CRC-16/UMTS` | 16 | `0x8005` | `0x0000` | false | false | `0x0000` | `0xFEE8` |
| `CRC-16/USB` | 16 | `0x8005` | `0xFFFF` | true | true | `0xFFFF` | `0xB4C8` |
| `CRC-16/XMODEM` | 16 | `0x1021` | `0x0000` | false | false | `0x0000` | `0x31C3` |
| `CRC-17/CAN-FD` | 17 | `0x1685B` | `0x00000` | false | false | `0x00000` | `0x04F03` |
| `CRC-21/CAN-FD` | 21 | `0x102899` | `0x000000` | false | false | `0x000000` | `0x0ED841` |
| `CRC-24/BLE` | 24 | `0x00065B` | `0x555555` | true | true | `0x000000` | `0xC25A56` |
| `CRC-24/FLEXRAY-A` | 24 | `0x5D6DCB` | `0xFEDCBA` | false | false | `0x000000` | `0x7979BD` |
| `CRC-24/FLEXRAY-B` | 24 | `0x5D6DCB` | `0xABCDEF` | false | false | `0x000000` | `0x1F23B8` |
| `CRC-24/INTERLAKEN` | 24 | `0x328B63` | `0xFFFFFF` | false | false | `0xFFFFFF` | `0xB4F3E6` |
| `CRC-24/LTE-A` | 24 | `0x864CFB` | `0x000000` | false | false | `0x000000` | `0xCDE703` |
| `CRC-24/LTE-B` | 24 | `0x800063` | `0x000000` | false | false | `0x000000` | `0x23EF52` |
| `CRC-24/OPENPGP` | 24 | `0x864CFB` | `0xB704CE` | false | false | `0x000000` | `0x21CF02` |
| `CRC-24/OS-9` | 24 | `0x800063` | `0xFFFFFF` | false | false | `0xFFFFFF` | `0x200FA5` |
| `CRC-30/CDMA` | 30 | `0x2030B9C7` | `0x3FFFFFFF` | false | false | `0x3FFFFFFF` | `0x04C34ABF` |
| `CRC-31/PHILIPS` | 31 | `0x04C11DB7` | `0x7FFFFFFF` | false | false | `0x7FFFFFFF` | `0x0CE9E46C` |
| `CRC-32/AIXM` | 32 | `0x814141AB` | `0x00000000` | false | false | `0x00000000` | `0x3010BF7F` |
| `CRC-32/AUTOSAR` | 32 | `0xF4ACFB13` | `0xFFFFFFFF` | true | true | `0xFFFFFFFF` | `0x1697D06A` |
| `CRC-32/BASE91-D` | 32 | `0xA833982B` | `0xFFFFFFFF` | true | true | `0xFFFFFFFF` | `0x87315576` |
| `CRC-32/BZIP2` | 32 | `0x04C11DB7` | `0xFFFFFFFF` | false | false | `0xFFFFFFFF` | `0xFC891918` |
| `CRC-32/CD-ROM-EDC` | 32 | `0x8001801B` | `0x00000000` | true | true | `0x00000000` | `0x6EC2EDC4` |
| `CRC-32/CKSUM` | 32 | `0x04C11DB7` | `0x00000000` | false | false | `0xFFFFFFFF` | `0x765E7680` |
| `CRC-32/ISCSI` | 32 | `0x1EDC6F41` | `0xFFFFFFFF` | true | true | `0xFFFFFFFF` | `0xE3069283` |
| `CRC-32/ISO-HDLC` | 32 | `0x04C11DB7` | `0xFFFFFFFF` | true | true | `0xFFFFFFFF` | `0xCBF43926` |
| `CRC-32/JAMCRC` | 32 | `0x04C11DB7` | `0xFFFFFFFF` | true | true | `0x00000000` | `0x340BC6D9` |
| `CRC-32/MEF` | 32 | `0x741B8CD7` | `0xFFFFFFFF` | true | true | `0x00000000` | `0xD2C22F51` |
| `CRC-32/MPEG-2` | 32 | `0x04C11DB7` | `0xFFFFFFFF` | false | false | `0x00000000` | `0x0376E6E7` |
| `CRC-32/XFER` | 32 | `0x000000AF` | `0x00000000` | false | false | `0x00000000` | `0xBD0BE338` |
| `CRC-40/GSM` | 40 | `0x0004820009` | `0x0000000000` | false | false | `0xFFFFFFFFFF` | `0xD4164FC646` |
| `CRC-64/ECMA-182` | 64 | `0x42F0E1EBA9EA3693` | `0x0000000000000000` | false | false | `0x0000000000000000` | `0x6C40DF5F0B497347` |
| `CRC-64/GO-ISO` | 64 | `0x000000000000001B` | `0xFFFFFFFFFFFFFFFF` | true | true | `0xFFFFFFFFFFFFFFFF` | `0xB90956C775A41001` |
| `CRC-64/MS` | 64 | `0x259C84CBA6426349` | `0xFFFFFFFFFFFFFFFF` | true | true | `0x0000000000000000` | `0x75D4B74F024ECEEA` |
| `CRC-64/NVME` | 64 | `0xAD93D23594C93659` | `0xFFFFFFFFFFFFFFFF` | true | true | `0xFFFFFFFFFFFFFFFF` | `0xAE8B14860A799888` |
| `CRC-64/REDIS` | 64 | `0xAD93D23594C935A9` | `0x0000000000000000` | true | true | `0x0000000000000000` | `0xE9C6D914C4B8D9CA` |
| `CRC-64/WE` | 64 | `0x42F0E1EBA9EA3693` | `0xFFFFFFFFFFFFFFFF` | false | false | `0xFFFFFFFFFFFFFFFF` | `0x62EC59E3F1A4F00A` |
| `CRC-64/XZ` | 64 | `0x42F0E1EBA9EA3693` | `0xFFFFFFFFFFFFFFFF` | true | true | `0xFFFFFFFFFFFFFFFF` | `0x995DC9BBDF1939FA` |

### <a id="f22-43"></a>22.43. `GpuSession`/`GpuState` y operadores MAX (`tux_framework_gpu`)

- **Propósito general:** mantener un único `DeviceContext` y kernels
  precompilados por sesión, ejecutar mapa/reducción deterministas y ofrecer
  tensores residentes con RAII para evitar staging entre operaciones.
- **Casos de uso:** modo MAX autónomo (`from facade import create_session`,
  `scale_on_state`, `reduce_on_state`, `map_buffer`, `reduce_buffer`);
  offload en modo combinado vía `hal.scale_f32_gpu`/`hal.reduce_f32_gpu`;
  cadenas sobre `DeviceTensor[dtype]`; `bench_gpu_persistent` y `bench_offload`.
- **Funcionamiento interno (paso a paso):**
  1. `GpuSession.create()` construye `GpuState` (bajo `comptime if
     has_accelerator()`), crea `DeviceContext`, sincroniza y precompila
     `generic_map_kernel[.float32, _op_mul]`, `reduce_partial_kernel` y
     `reduce_final_kernel` con `compile_function`.
  2. `GpuSession` implementa `GpuProvider` (`offload_scale_f32`,
     `offload_reduce_f32`, `offload_fuse_linear_f32`, `measure_gpu`); la capa
     HAL la consume en `Runtime.discover_with_gpu(gpu)` habilitando slots
     `Tier.accelerator`; `diagnose()` imprime `gpu_backend=`.
  3. `scale_on_state(state, src, dst, n, factor)`: asigna `d_src`/`d_dst`, copia
     host→device con `enqueue_copy(d_buf, src_ptr)`, lanza el kernel
     precompilado con `enqueue_function(st.map_mul, d_src, d_dst, Int32(n),
     factor, grid_dim=ceildiv(n,256), block_dim=BLOCK_SIZE)`, copia device→host y
     sincroniza; devuelve `False` si falla.
  4. `reduce_on_state(state, src, n)`: sube `d_src`, ejecuta
     `reduce_partial_kernel` (chunk de `BLOCK_SIZE` por bloque con `warp.sum` y
     shared) y `reduce_final_kernel` (un bloque reduce `chunks`), copia el
     escalar y sincroniza; devuelve `Optional[Float32]`.
  5. `alloc_device_tensor[dtype](session, n)` crea un `DeviceBuffer` mediante el
     contexto persistente y devuelve `DeviceTensor[dtype]`; `map_buffer` encola
     el mapa sin sincronizar y `reduce_buffer` devuelve la suma.
  6. `scale_f32(src, dst, n, factor)` mantiene la ruta autocontenida.
  7. Kernels: el mapa usa `i = block_idx.x * block_dim.x + thread_idx.x`, `guard
     i < n` y `dst[i] = op(src[i], arg)`; la reducción usa una fase por bloque y
     una fase fija de parciales sin atomics. El perfil activo
     (`kernels/arch`: NVIDIA/AMD `BLOCK_SIZE=256`, Apple `128`) define el tamaño.
- **Entradas:** `gpu_available` sin parámetros; operadores sobre `GpuState`;
  `alloc_device_tensor` recibe `dtype: DType` y `n: Int`; `factor: Float32`.
- **Valores devueltos:** `Bool` o `Optional[Float32]`; `alloc_device_tensor`
  lanza `HalError` tipado (`invalid_argument`, `device_fault`, `out_of_memory`,
  `not_supported`).
- **Dependencias:** `std.math.ceildiv`, `std.collections.optional.Optional`,
  `std.memory` (`ImmPointer`, `MutPointer`, `unsafe_stack_allocation`),
  `max.gpu` (`WARP_SIZE`, `warp_id`, `lane_id`, `block_idx`, `block_dim`,
  `thread_idx`), `max.gpu.host` (`DeviceContext`, `DeviceBuffer`,
  `default_accelerator`), `max.gpu.primitives.warp`, `max.gpu.sync.barrier`,
  `contracts.gpu_iface` (`GpuProvider`), `runtime.state`/`runtime.session`.
- **Consideraciones técnicas:** `has_accelerator()` puede ser `True` sin GPU
  ejecutable; todo fallo se captura y se traduce en `False`/`None`/`HalError`
  para degradar a CPU. En el host de desarrollo, `bench_gpu_persistent` mide
  cadena de 8 mapas en 1M Float32: ~0,77 ms/op en dispositivo frente a ~3,3
  ms/op con staging host (~4,4×); reduce GPU ~1,6 ms, CPU secuencial ~1,1 ms.
  La reducción GPU es determinista pero difiere del acumulador secuencial por
  asociatividad Float32 (~0,7 % a 1M); el fallback CPU es bit-idéntico a
  `cpu_simd.sum_f32`. El `enqueue_function` de kernels precompilados elimina la
  recompilación por llamada; el contexto inicializado una vez ahorra ~300 ms
  de arranque del driver en la primera sesión.

### <a id="f22-44"></a>22.44. Motor de inferencia: `MaxModel`, `load_model` e `infer`

- **Propósito general:** cargar artefactos AOT de MAX (MEF/`.m`) y ejecutarlos
  con degradación GPU/NPU→CPU, envolviendo la API C de `libmax`.
- **Casos de uso:** `facade.load_model(path)` / `facade.infer(model, inputs)`,
  ejemplo `infer_model` y suite AOT `test_phase3_engine`.
- **Funcionamiento interno (paso a paso):**
  1. `MaxApi.open()` resuelve con `OwnedDLHandle` los 35 símbolos `M_*` usados;
     en JIT (`/proc/self/exe` termina en `/mojo`) lanza `not_supported`.
  2. `_compile_init` crea `M_RuntimeConfig`, dispositivos host/acelerador,
     contexto, `M_CompileConfig` y ejecuta `M_compileModelSync` + `M_initModel`;
     `_compile_with_fallback` reintenta solo host si el acelerador falla.
  3. `MaxModel.infer` construye el `M_AsyncTensorMap` con `M_newTensorSpec` +
     `M_borrowTensorInto`, llama a `M_executeModelSync`, sondea salidas
     `output0..output{7}`, copia las de dispositivo con `M_copyTensorToDevice`
     y las copia a una `ArenaAllocator` reutilizable de 64 B de alineación.
  4. `__deinit__` invoca `KGEN_CompilerRT_DestroyGlobals` antes de liberar
     modelo, compilado, contexto, dispositivos y configuración.
- **Entradas:** ruta del artefacto, `Span[Tensor, ...]` de entradas.
- **Valores devueltos:** `MaxModel`; `List[Tensor]` (vistas sobre la arena del
  modelo).
- **Dependencias:** `std.ffi`, `contracts.tensor`, `memory.arena`.
- **Consideraciones técnicas:** requiere binario AOT (`mojo build`) por
  incompatibilidad JIT↔libmax; las salidas dependen de la vida del `MaxModel`;
  los errores se mapean a `not_found`, `invalid_argument`, `device_fault` y
  `not_supported`. La cuantización se detecta por marcadores del artefacto.

### <a id="f22-45"></a>22.45. `PluginManifest`, `PluginInfo` y `tux_framework_ABI_VERSION`

- **Propósito general:** definir los contratos de datos de la ABI de plugins: la
  versión de ABI y la descripción declarativa de un plugin.
- **Casos de uso:** carga y validación de manifiestos, conformidad de plugins,
  resumen de disponibilidad y evolución versionada de la ABI.
- **Funcionamiento interno (paso a paso):**
  1. `tux_framework_ABI_VERSION = 1` es una constante de compilación.
  2. `PluginManifest` almacena `name: String`, `abi_version: Int`,
     `kind: DeviceKind`, `backend: BackendId`, `wcet_ns: UInt32`,
     `library: String`, `entry_symbol: String`.
  3. `PluginInfo` agrupa `manifest: PluginManifest`, `loaded: Bool`,
     `healthy: Bool`.
- **Entradas:** constructores `@fieldwise_init` con los campos indicados.
- **Valores devueltos:** structs por valor (`Copyable, Movable`).
- **Dependencias:** `contracts/domain.mojo` (`BackendId`, `DeviceKind`).
- **Consideraciones técnicas:** la versión debe coincidir con
  `sdk/include/tux_framework/tux_framework_abi.h` y todos los `plugins/*/plugin.toml`
  (`check_abi_versions.py`). `PluginInfo` es un contrato previsto para el futuro
  cargador dinámico; hoy no se instancia en el flujo de `loader`/`bridge`. Los
  structs contienen `String`, por lo que no son `ImplicitlyCopyable`; se
  transfieren con `^` o `.copy()`.

### <a id="f22-46"></a>22.46. `load_manifest(path)`

- **Propósito general:** leer y validar un archivo `plugin.toml` produciendo un
  `PluginManifest` con tipos de dominio cerrados y errores tipados.
- **Casos de uso:** registrar plugins externos, validar configuraciones en
  ejemplos, pruebas de conformidad y detección de ABI incompatible.
- **Funcionamiento interno (paso a paso):**
  1. Crea un manifiesto neutro (`name="unknown"`, `abi_version=0`,
     `kind=accelerator`, `backend=unknown`, `wcet_ns=0`, `library=""`,
     `entry_symbol=""`).
  2. Dentro de `try`, lee el archivo con `Path(path).read_text()` y lo divide
     por líneas `split("\n")`.
  3. Parsea prefijos `name=`, `abi_version=` (`Int`), `kind=` (`gpu`/`fpga`/
     `dsp`/`accelerator`, resto → `cpu`), `backend=` (`_parse_backend`:
     `cuda`, `rocm`, `level_zero`, `metal`, `vaapi`, `rkmpp`, `v4l2_stateless`,
     `cedrus`, `nvdec`, `cann`, `sophon`, `opencl`, `xrt`, `cpu_simd`; resto →
     `unknown`), `wcet_ns=` (`UInt32`), `library=` y `entry_symbol=`.
  4. Comprueba `manifest.abi_version == tux_framework_ABI_VERSION`; si no, lanza
     `HalError(plugin_load_failed, "versión ABI incompatible")`.
  5. Devuelve el manifiesto transfiriéndolo con `manifest^`.
  6. `except HalError as error` relanza con `error^`; un `except` genérico
     convierte fallos de E/S/parseo en `HalError(plugin_load_failed)`.
- **Entradas:** `path: String` (ruta al manifiesto, típicamente
  `plugins/example/plugin.toml`).
- **Valores devueltos:** `PluginManifest`; lanza `HalError` con
  `kind=plugin_load_failed`.
- **Dependencias:** `std.pathlib.Path`, `contracts/domain.mojo`,
  `contracts/errors.mojo`, `plugin/driver_abi.mojo`, `_parse_backend`.
- **Consideraciones técnicas:** parser lineal sin librería TOML; acepta las
  claves en cualquier orden y líneas desconocidas se ignoran. No usa asignación
  dinámica del framework aunque `Path`/`String` impliquen memoria del runtime
  Mojo; no es ruta caliente. `abi_version` o `wcet_ns` no numéricos lanzan
  `plugin_load_failed` (el error de `Int` se captura). La ruta es relativa al
  directorio de ejecución o absoluta; `PluginBridge`/tests usan rutas del repo.

### <a id="f22-47"></a>22.47. `PluginHooks`, `GenericHooks` y `default_generic_hooks()`

- **Propósito general:** definir el contrato de hooks que un plugin implementa
  para describir su clase de dispositivo, backend y versión de hooks.
- **Casos de uso:** autoría de plugins, conformance de hooks y provisión de una
  implementación neutra para plugins que no necesitan personalización.
- **Funcionamiento interno (paso a paso):**
  1. `trait PluginHooks` declara tres métodos requeridos con cuerpo `...`:
     `device_kind() -> DeviceKind`, `backend() -> BackendId`,
     `hooks_version() -> Int`.
  2. `GenericHooks` implementa el trait con campos `kind` y `backend_id` y
     devuelve `1` como `hooks_version`.
  3. `default_generic_hooks()` construye `GenericHooks(accelerator, unknown)`.
- **Entradas:** constructor de `GenericHooks(kind, backend_id)`; métodos sin
  parámetros.
- **Valores devueltos:** `DeviceKind`, `BackendId`, `Int`; factoría →
  `GenericHooks`.
- **Dependencias:** `contracts/domain.mojo` (`BackendId`, `DeviceKind`).
- **Consideraciones técnicas:** los métodos requeridos de un trait en Mojo 1.3
  usan `...` (no `pass` con tipo de retorno). Un struct que conforme el trait
  debe implementar los tres métodos. `ExampleHooks` en `plugins/example/hooks.mojo`
  replica este patrón con `HOOKS_VERSION`. Los hooks son estáticos; no ejecutan
  hardware.

### <a id="f22-48"></a>22.48. `PluginBridge` y `PluginBackend`

- **Propósito general:** actuar como puente validado entre un manifiesto de
  plugin y el modelo de tux-framework, y cargar dinámicamente el driver C con RAII.
- **Casos de uso:** inicialización de plugins, conformance, ejemplos y carga de
  drivers externos (`.so`/`.dylib`).
- **Funcionamiento interno (paso a paso):**
  1. `PluginBridge.open(manifest_path)` llama a `load_manifest(manifest_path)`.
  2. Calcula `ok = manifest.abi_version == tux_framework_ABI_VERSION`.
  3. Devuelve `PluginBridge(manifest^, ok)` (transfiere el manifiesto).
  4. `is_ready()` devuelve `self.validated`.
  5. `PluginBackend.load(manifest_path)` resuelve la biblioteca con
     `resolve_library_path`, la abre con `OwnedDLHandle`, obtiene la vtable vía
     `entry_symbol`, valida que las entradas requeridas no sean nulas, invoca
     `probe()` y ejecuta el KAT inicial (`_run_kat`).
  6. Si `probe()` falla o el KAT falla, `healthy=False` (y `destroy()` en el
     fallo de KAT); los fallos estructurales lanzan
     `HalError(plugin_load_failed)`. `__deinit__` invoca `destroy()` y libera el
     handle. `self_test()` repite el KAT.
- **Entradas:** `manifest_path: String`.
- **Valores devueltos:** `PluginBridge` / `PluginBackend` (o lanza `HalError`);
  `is_ready()`, `is_healthy()`, `is_loaded()`, `device_count`, `self_test()`.
- **Dependencias:** `std.ffi.OwnedDLHandle`, `plugin/loader.mojo`,
  `plugin/driver_abi.mojo`, `contracts/errors.mojo`.
- **Consideraciones técnicas:** `PluginBridge` solo valida el manifiesto;
  `PluginBackend` ejecuta la carga real y mantiene el handle vivo durante las
  llamadas a la vtable. Los punteros C se pasan como direcciones `Int` para
  evitar ambigüedades de ABI en Mojo 1.3 y el proxy de llamada mantiene prestado
  el `OwnedDLHandle` (evita `dlclose` temprano). El plugin de ejemplo se compila
  aparte (`plugins/example`) y `scripts/run-tests.sh` lo construye antes de las
  suites.

### <a id="f22-49"></a>22.49. ABI C23: `tux_framework_abi.h`, `tux-frameworkDriverVTable` y `driver_shim.c`

- **Propósito general:** ofrecer un contrato C23 estable, versionado y sin
  asignación dinámica para que plugins externos expongan dispositivos,
  contextos, colas, memoria, kernels y eventos.
- **Casos de uso:** implementar backends en C (OpenCL, CUDA, ROCm, Metal, CANN,
  XRT, drivers propietarios), compilar plantillas de plugin y validar la ABI en
  CI.
- **Funcionamiento interno (paso a paso):**
  1. La cabecera `sdk/include/tux_framework/tux_framework_abi.h` define
     `tux_framework_ABI_VERSION 1u`, el tipo opaco `tux-frameworkDriver`, la vtable
     `tux-frameworkDriverVTable` (13 miembros: `name`, `device_count`, `probe`,
     `context_create`, `queue_create`, `mem_alloc`, `mem_free`, `mem_copy`,
     `kernel_launch`, `event_create`, `event_sync`, `event_query`, `destroy`) y
     el tipo de getter `tux-frameworkVTableGetter`.
  2. `plugins/example/csrc/driver_shim.c` incluye `"tux_framework/tux_framework_abi.h"`, define
     funciones `static` de ejemplo (stubs que devuelven `-1`/`0` según
     corresponda), una vtable `static const EXAMPLE_VTABLE` y el getter
     exportado `const tux-frameworkDriverVTable *tux_framework_example_vtable(void)`.
  3. `plugins/example/CMakeLists.txt` fija C23 (`CMAKE_C_STANDARD 23`), incluye
     `sdk/include` y exige `-Wall -Wextra -Werror -Wpedantic`.
- **Entradas:** el consumo C se realiza mediante llamadas con punteros opacos y
  `size_t`/`uint32_t`/`bool`; la construcción del plugin usa el manifiesto y los
  fuentes C.
- **Valores devueltos:** cada función de la vtable devuelve `int`
  (0 éxito, negativo error), `bool*` por salida en `event_query`, o `void` en
  `destroy`; el getter devuelve puntero a vtable constante.
- **Dependencias:** `sdk/include/tux_framework/tux_framework_abi.h`, `plugins/example/csrc/driver_shim.c`,
  CMake ≥ 3.21, compilador con C23.
- **Consideraciones técnicas:** prohibido `malloc`/`calloc`/`realloc`/`free`/
  `aligned_alloc`/`posix_memalign` (verificado por `check_no_malloc.py`); sin
  bloqueos ni estado global mutable en la vtable; parámetros no usados con
  `(void)param;`; el driver de ejemplo no implementa hardware real (todos los
  stubs fallan). Compilación verificada:
  `cc -std=c23 -Wall -Wextra -Werror -Wpedantic -I sdk/include -fsyntax-only plugins/example/csrc/driver_shim.c`.
  Cualquier cambio de layout exige incrementar la versión ABI en los tres sitios
  y actualizar tests/conformidad.

### <a id="f22-50"></a>22.50. Scripts y tareas Pixi (`run-tests.sh`, `build-release.sh`, `package-sdk.sh`)

- **Propósito general:** automatizar la ejecución de pruebas, la compilación de
  ejemplos y driver C, y el empaquetado del SDK de forma reproducible.
- **Casos de uso:** desarrollo local, CI, generación de binarios de ejemplo y
  distribución `sdk/`.
- **Funcionamiento interno (paso a paso):**
  1. `scripts/run-tests.sh`: localiza `tests/{unit,kat,integration,constant_time,conformance,arch}/test_*.mojo`,
     invoca `mojo` directo o `pixi run mojo` con `run -I src -I . <suite>`, cuenta
     fallos y devuelve código 1 si hay alguno.
  2. `scripts/build-release.sh`: crea `build/bin` y `build/lib`, ejecuta
     `mojo build -I src -o build/bin/<nombre> examples/*.mojo` y compila
     `plugins/example/csrc/driver_shim.c` con `cc` C23 estricto generando
     `build/lib/libtux_framework_example_driver.so`.
  3. `scripts/package-sdk.sh`: exige `build/lib` no vacío, lee versión de
     `src/tux_framework/__init__.mojo` y ABI de `driver_abi.mojo`, copia `*.so` a
     `sdk/lib/`, escribe `sdk/package.json`, `sdk/share/cmake/tux-frameworkConfig.cmake`
     y `sdk/README.md`, y rechaza fuentes `.mojo`/`.c` en `sdk/`.
- **Entradas:** tareas `pixi run test|build|sdk|bench|check|format` o ejecución
  directa; no reciben argumentos de usuario.
- **Valores devueltos:** salida por stdout/stderr y código de salida (0 éxito,
  distinto de 0 error).
- **Dependencias:** bash, Pixi, Mojo 1.3, Python 3, compilador C, árbol del
  repositorio.
- **Consideraciones técnicas:** los scripts no contienen lógica del framework;
  usan `-I src -I .` para plugins/tests; los artefactos van a `build/` y `dist/`
  (no versionados). `sdk/` solo contiene artefactos; `package-sdk.sh` debe
  ejecutarse después de `build-release.sh`. Si `mojo` no está en `PATH`, los
  scripts caen a `pixi run mojo`.

### <a id="f22-51"></a>22.51. Compuertas CI (`check_no_malloc.py`, `check_abi_versions.py`, `check_traceability.py`, `check_selective_compile.py`)

- **Propósito general:** hacer cumplir por automatización las restricciones de
  runtime, la coherencia de versiones ABI y la trazabilidad de estructura/imports
  y sintaxis Mojo 1.3.
- **Casos de uso:** `pixi run check`, `run_checks` del MCP y validación previa a
  integrar cambios.
- **Funcionamiento interno (paso a paso):**
  1. `check_no_malloc.py` recorre `src/`, `plugins/` y `sdk/include/`, elimina
     comentarios y literales de cadena y busca llamadas a
     `malloc/calloc/realloc/free/aligned_alloc/posix_memalign(`.
  2. `check_abi_versions.py` extrae `tux_framework_ABI_VERSION` de
     `driver_abi.mojo` y `tux_framework_abi.h`, comprueba igualdad, exige
     `plugin.toml`/`targets.mojo`/`hooks.mojo` en cada plugin y compara
     `abi_version` de cada manifiesto.
  3. `check_traceability.py` comprueba 160 rutas requeridas (incluidas las de
     `crc/`, manuales y generador), resuelve imports `tux-framework.*`/`plugins.*` en
     `src/tux_framework`, `examples`, `tests`, `plugins` y detecta sintaxis obsoleta
     (`fn`, `UnsafePointer`, `@always_inline`, `@noinline`, `@parameter`,
     `__del__`, `InlineArray`).
  4. `check_selective_compile.py` compila `examples/map_cpu.mojo` con
     `mojo build --emit llvm -O3` y verifica que el IR contiene los símbolos
     usados (`discover`, `diagnose`, `scale_f32`, `reduce_f32`) y ninguno de
     los subsistemas no referenciados (cripto, CRC, IPC, wire, planificador
     asíncrono, GPU nativa, política RT, FEC, plugins, UDS).
- **Entradas:** ninguna; variables de entorno normales del sistema.
- **Valores devueltos:** código 0 y mensaje `OK:` o código 1 con lista de
  violaciones en `stderr`.
- **Dependencias:** Python 3 (biblioteca estándar), estructura del repositorio.
- **Consideraciones técnicas:** son compuertas complementarias a los tests; no
  sustituyen `pixi run test` (las tres primeras son estáticas y
  `check_selective_compile.py` compila una sonda con `-O3`). `check_no_malloc`
  no analiza binarios `.so` ni el runtime de MAX. Actualizar la lista de rutas
  al añadir módulos obligatorios.

### <a id="f22-52"></a>22.52. Servidor MCP local (`.trae/mcp/mojo_server.py`)

- **Propósito general:** exponer al asistente/IDE herramientas stdio JSON-RPC
  para inspeccionar el workspace, ejecutar Mojo/Pixi, lanzar suites y compuertas
  CI y operar archivos con confinamiento al workspace.
- **Casos de uso:** ejecución automatizada de tests (`run_tests`), compuertas
  (`run_checks`), ejecución de ejemplos (`mojo_run`), diagnóstico (`env_check`,
  `workspace_info`) y edición búsqueda de archivos.
- **Funcionamiento interno (paso a paso):**
  1. `Workspace` resuelve raíz, binarios (`pixi`, `mojo`, `max`, `python`),
     entorno Pixi e inyecta `MODULAR_HOME`/`PATH`.
  2. Detecta perfil tux-framework si existe `src/tux_framework/__init__.mojo`; expone versión,
     ABI, número de suites/docs y `default_includes` con los cuatro roots del perfil
     (`src/tux_framework_common`, `src/tux_framework_gpu`, `src`, `.`).
  3. Registra 15 herramientas (`workspace_info`, `env_check`, `mojo_version`,
     `pixi_tasks`, `run_task`, `run_command`, `mojo_run`, `mojo_build`,
     `mojo_fmt`, `run_tests`, `run_checks`, `read_file`, `write_file`,
     `list_dir`, `search_text`) con esquemas JSON validados.
  4. Atiende mensajes JSON-RPC (`initialize`, `tools/list`, `tools/call`, `ping`)
     sobre stdio y devuelve resultados JSON serializados.
- **Entradas:** mensajes JSON-RPC 2.0 por stdin; parámetros de cada herramienta
  (rutas relativas, timeout, categoría de tests, etc.).
- **Valores devueltos:** respuestas JSON-RPC con `result` (texto JSON o error
  `isError:true`); errores de protocolo `-32700/-32601/-32603`.
- **Dependencias:** Python 3.11+ (`tomllib`), `pixi`, `mojo`, `max`, `git`
  opcional, `.trae/mcp.json` y `start_mojo_mcp.sh`.
- **Consideraciones técnicas:** las rutas se resuelven dentro de la raíz y se
  rechazan escapes; los comandos tienen timeout configurable
  (`MOJO_MCP_TIMEOUT`, `MOJO_MCP_LONG_TIMEOUT`); `run_tests` replica `scripts/run-tests.sh`
  (`-O3`, cuatro include paths, AOT para `test_phase3_engine`, `-Dtux_framework_TELEMETRY=true`
  para `test_telemetry`, 54 suites) y `run_checks` ejecuta las mismas compuertas que `pixi run check`
  más la compilación C23. `run_command` ejecuta shell arbitrario
  dentro del workspace (usar con criterio). Los binarios Mojo/MAX solo son
  válidos si el servidor inyecta `MODULAR_HOME` (ya lo hace).

### <a id="f22-53"></a>22.53. SDK distribuible (`sdk/` y `package-sdk.sh`)

- **Propósito general:** distribuir a terceros los artefactos compilados, la
  cabecera ABI y la configuración CMake de tux-framework sin exponer fuentes ni tests.
- **Casos de uso:** integrar plugins/drivers desde otro proyecto, publicar una
  versión del runtime C ABI y construir contra `tux_framework_abi.h`.
- **Funcionamiento interno (paso a paso):**
  1. Verifica que `build/lib` exista y no esté vacío.
  2. Lee versión (`VERSION` en `src/tux_framework/__init__.mojo`) y ABI
     (`tux_framework_ABI_VERSION` en `driver_abi.mojo`).
  3. Copia `build/lib/*.so` a `sdk/lib/`.
  4. Escribe `sdk/package.json` (nombre, versión, licencia, `abi.tux_framework_abi`,
     entrypoints), `sdk/share/cmake/tux-frameworkConfig.cmake` (objetivo importado
     `tux-framework::plugins` con include y librerías) y `sdk/README.md`.
  5. Verifica que no haya `.mojo` ni `.c` en `sdk/`.
- **Entradas:** artefactos previos de `scripts/build-release.sh`; plantilla de
  cabecera versionada `sdk/include/tux_framework/tux_framework_abi.h`.
- **Valores devueltos:** árbol `sdk/` actualizado y código de salida 0/1.
- **Dependencias:** `scripts/package-sdk.sh`, Python 3, `build/lib`, `pixi`.
- **Consideraciones técnicas:** `sdk/` es una zona de solo artefactos; no
  commitear fuentes allí. `package.json` y `README.md` se regeneran en cada
  ejecución; la cabecera C es la única fuente versionada dentro de `sdk/`. El
  driver `.so` de ejemplo es un stub sin hardware real.

### <a id="f22-54"></a>22.54. Suites de pruebas, KAT y validación continua

- **Propósito general:** verificar cada funcionalidad mediante 54 suites
  `TestSuite`, KAT por variante CRC, pruebas de integración/conformidad/arquitectura,
  determinismo temporal y compuertas CI.
- **Casos de uso:** desarrollo local, CI, regresión y garantía de contratos
  (determinismo, KAT, tiempo constante, ABIs).
- **Funcionamiento interno (paso a paso):**
  1. `scripts/run-tests.sh` recorre todas las categorías y ejecuta cada suite con
     `mojo run -I src -I .`; `test_phase3_engine` se compila AOT con `mojo build`
     y `test_telemetry` se ejecuta con `-Dtux_framework_TELEMETRY=true`.
  2. Cada suite usa `TestSuite.discover_tests[__functions_in_module()]().run()`
     y funciones `test_*` `raises`.
  3. `tests/kat/test_crc_catalog_kat.mojo` contiene 112 tests KAT generados
     (uno por variante) + metadatos (112), equivalencia tabla/bitwise (79
     alineadas), búsqueda/alias, entrada vacía y cruce CRC-32C (total 117).
  4. `tests/unit/test_crc_engine.mojo` cubre validación, slicing-by-16, planes,
     init personalizado, hardware condicional y determinismo; `tests/arch/`
     valida `CRC32_HW` con fixtures.
  5. `tests/constant_time/test_constant_time.mojo` y
     `test_crc_engine_ct.mojo` miden independencia de contenido por mínimo y
     mediana, con `keep()`, y reportan p99.
  6. `pixi run check` ejecuta las compuertas estáticas.
- **Entradas:** suites, fixtures y datos de prueba; comandos `pixi run test`,
  `pixi run check`, `mojo run ...`.
- **Valores devueltos:** informe de `TestSuite` (pass/fail/skip) y códigos de
  salida; `run-tests.sh` devuelve 1 si alguna suite falla.
- **Dependencias:** Mojo 1.3, Pixi, módulos `tux-framework`, fixtures, `tools/ci`.
- **Consideraciones técnicas:** los KAT usan la entrada ASCII `"123456789"`;
  los tests de GPU se condicionan a disponibilidad y los de arquitectura usan
  fixtures o `comptime if`. No debilitar tests para pasar CI. Los tests C
  heredados (`tests/*.c`) no se ejecutan en `run-tests.sh`.

### <a id="f22-55"></a>22.55. Benchmarks (`bench_dispatch`, `bench_simd`, `bench_offload`, `run_matrix.py`)

- **Propósito general:** medir de forma reproducible el coste de dispatch,
  escalado CPU SIMD y offload GPU para detectar regresiones y validar umbrales.
- **Casos de uso:** optimización de kernels, calibración del `CostModel`,
  comparativas CPU/GPU y validación de presupuestos WCET.
- **Funcionamiento interno (paso a paso):**
  1. `tools/bench/run_matrix.py` invoca `mojo run -I src -I .` sobre los cuatro
     archivos de `tests/benchmark/`.
  2. `bench_dispatch` acumula 1M resoluciones con entrada dependiente del reloj
     para evitar plegado y calcula ns/op.
  3. `bench_simd` ejecuta KSC y escalar con calentamiento y `reps=20`, calcula
     GB/s y speedup con checksum final.
  4. `bench_offload` crea 1M Float32, ejecuta GPU MAX, CPU y `hal.scale_f32`, e
     informa ns/rentabilidad.
  5. `bench_crc` mide hardware, slicing-by-16, tabla y bitwise en 64 B–1 MiB con
     `trials=15`, `keep()`, KAT de corrección y métricas ns/op, ciclos TSC/op,
     GB/s y bytes/ciclo (ver [§22.62](#f22-62)).
- **Entradas:** tamaño de problema fijo en cada benchmark; comando `pixi run bench`
  o `mojo run`.
- **Valores devueltos:** líneas de resultado por stdout; código 0 o 1 si algún
  benchmark falla al compilar/ejecutar.
- **Dependencias:** Mojo, MAX (para offload), módulos tux-framework, `std.time.perf_counter_ns`,
  `tools/bench/run_matrix.py`.
- **Consideraciones técnicas:** los valores son orientativos y dependen del host;
  las cifras de referencia (dispatch ~8 ns/op, KSC ~63 GB/s, staging GPU ~5,4 ms
  vs CPU ~0,6 ms para 1M Float32) deben re-medirse tras cambios. Se usa semilla
  runtime y checksum para evitar DCE (eliminación de bucles puros). Para tiempo
  constante usar `taskset -c 0` y prioridad RT.

### <a id="f22-56"></a>22.56. Ejemplos ejecutables (`examples/*.mojo`)

- **Propósito general:** demostrar el uso de la API pública de tux-framework en
  programas ejecutables y servir de plantilla a usuarios.
- **Casos de uso:** onboarding, ejecución de pruebas manuales y generación de
  binarios de ejemplo con `build-release.sh`.
- **Funcionamiento interno (paso a paso):**
  1. `map_cpu.mojo`: `discover`, `diagnose`, `scale_f32` sobre 8 Float32 y
     `reduce_f32`; imprime diagnóstico, valores y suma.
  2. `map_gpu_max.mojo`: carga 65536 Float32 (supera umbral 16384), llama a
     `scale_f32` y comprueba `has_gpu`.
  3. `crc_pipeline.mojo`: calcula CRC-32C de `"123456789"` por la fachada.
  4. `infer_model.mojo`: imprime `facade.engine_status()`,
     `inference_available()` y ejecuta `load_model`/`infer` sobre el
     MEF CPU de fixtures (requiere binario AOT para el motor MAX).
  5. `plugin_custom.mojo`: carga `plugins/example/plugin.toml` y muestra nombre,
     ABI, kind y backend.
- **Entradas:** ejecución con `pixi run mojo run -I src examples/<archivo>.mojo`
  sin argumentos.
- **Valores devueltos:** salida por stdout y código 0; los ejemplos con
  operaciones que lanzan declaran `main() raises`.
- **Dependencias:** API pública `tux_framework.api.hal`, `tux_framework_gpu` (`inference.engine`),
  `tux_framework.plugin.loader`, `pixi`.
- **Consideraciones técnicas:** no son tests automáticos; la salida de
  `map_gpu_max` depende de si hay GPU y del tier resuelto. `map_gpu_max` usa
  `comptime n=65536` y `factor=3.0` implícito en el ejemplo (revisar archivo
  antes de modificar). Los binarios compilados se generan en `build/bin/`.
  `infer_model.mojo` usa la API C de MAX y por ello debe compilarse con
  `mojo build` y lanzarse bajo Pixi; crea el `MaxModel` con
  `load_model`, ejecuta `infer` y mantiene el modelo vivo hasta leer
  las salidas.

### <a id="f22-57"></a>22.57. Generador de catálogo CRC (`generate_mojo_crc.py` y `crc_catalog.csv`)

- **Propósito general:** mantener una única fuente autoritativa de parámetros
  CRC y generar de forma determinista el catálogo Mojo y los tests KAT.
- **Casos de uso:** añadir/actualizar variantes CRC, regenerar código y tests,
  auditar que cada `check` oficial es reproducible.
- **Funcionamiento interno (paso a paso):**
  1. Lee `tools/crcgen/crc_catalog.csv` con columnas `name,width,poly,init,refin,refout,xorout,check`.
  2. Valida que `width` esté en 1..64, que no haya nombres/identificadores
     duplicados y que cada fila reproduzca `check` calculando el CRC bitwise en
     Python del vector `"123456789"`; si no, aborta con error.
  3. Emite `src/tux_framework/crc/catalog.mojo` (enum `CrcAlgorithm`, `CRC_COUNT`,
     `all_crc_algorithms`, `crc_name`, `crc_params`, `crc_compute_alg` sobre
     `crc_compute_auto`, `crc_compute_alg_table`, `crc_find`, `crc_compute_named`).
  4. Emite `tests/kat/test_crc_catalog_kat.mojo` con un test por variante y
     pruebas de metadatos/tabla/alias/vacío/cruce.
- **Entradas:** `tools/crcgen/crc_catalog.csv`; sin argumentos de línea de
  comandos (rutas relativas a la raíz del repo).
- **Valores devueltos:** dos archivos generados; código 0 y mensajes `OK:` o
  código 1 con `ERROR:` si la validación falla.
- **Dependencias:** Python 3 estándar (`csv`, `re`, `pathlib`), `crc_catalog.csv`.
- **Consideraciones técnicas:** no editar manualmente `catalog.mojo` ni el test
  generado; cualquier cambio en el CSV debe regenerarse y ejecutar la suite KAT.
  El generador reutiliza el algoritmo canónico en Python para pre-validar
  parámetros. Si se añade un alias, actualizar la tabla `ALIASES` del script.

### <a id="f22-58"></a>22.58. Aceleración hardware CRC-32C y plan de ejecución (`crc/hw.mojo`)

- **Propósito general:** detectar la instrucción CRC32 disponible (SSE4.2 en
  x86_64 o CRC32 en ARM64) y ofrecer una ruta de cálculo CRC de alto rendimiento
  con selección determinista y fallback software automático. CRC-32C usa la
  instrucción dedicada; el resto de variantes usa folding CLMUL (`clmul.mojo`)
  en el mismo plan cuando está disponible.
- **Casos de uso:** integridad de tramas y streams de alta velocidad
  (Ethernet/iSCSI, almacenamiento, CAN/CAN-FD, telemetría), `hal.crc32c`,
  `hal.crc`, benchmarks `bench_crc`, y escenarios de tiempo real donde se exige
  coste fijo por longitud.
- **Funcionamiento interno (paso a paso):**
  1. Compilación: `X86_CRC_COMPILED` exige `CompilationTarget.is_x86()` +
     `has_sse4()` + `has_avx()` (garantía práctica de `+sse4.2`/`+crc32` y
     evitación del fallo de selección de LLVM en builds genéricos sin la
     extensión); `IS_ARM` habilita `llvm.aarch64.crc32*`. `HW_COMPILED` resume
     ambas. Si no se cumple, todo el código de intrínsecos se elimina en
     compilación.
  2. Descubrimiento: `Runtime.discover()` marca `CapabilitySet.CRC32_HW`
     leyendo `/proc/cpuinfo` (`sse4_2` en x86; `crc32` en ARM) o por la rama
     Apple Silicon; también marca `PCLMUL`/`PMULL`. `CrcPlan.from_caps(caps)`
     elige `CrcPath.hardware` si `CRC32_HW` está compilada y presente; si no,
     `CrcPath.clmul` si hay `PCLMUL`/`PMULL`; si no, `CrcPath.slicing8`.
  3. `crc_compute_plan(plan, params, src, n)` valida el ancho 1..64; si el plan
     es `bitwise` llama a `crc_compute`; si es `hardware` y
     `is_crc32c_reflected(params)` (ancho 32, `poly=0x1EDC6F41`, `refin` y
     `refout`), convierte `init` canónico a estado reflejado con
     `reflected_init32`, extrae `xorout` y llama a `crc32c_hardware`; si es
     `hardware` o `clmul` con otros parámetros delega en `crc_compute_clmul`;
     si el plan es `table` llama a `crc_compute_table`; en otro caso delega en
     `crc_compute_auto`. `crc_compute_alg_plan` usa `crc_compute_clmul_alg` con
     las constantes precomputadas de la variante salvo CRC-32C con hardware.
  4. `crc32c_hardware(src, n, init, xorout)`: con `n <= 0` devuelve
     `init ^ xorout` sin leer memoria. Si `n < 512` usa `_crc32c_hw_single`:
     bucle de 8 bytes con `_crc32c_hw_step8` (`crc32q` x86 o `crc32x` ARM,
     intrínsecos con `has_side_effect=False`) cargando con `load64_le` de
     alineación 1, y cola byte a byte con `_crc32c_hw_step1` (`crc32b` x86 o
     ARM, `crc32b`).
  5. Dual-stream (`512 <= n < 1024`): `_crc32c_hw_dual` divide en dos flujos
     con `chunk = (n // 16) * 8`; el primero parte de `init` y se combina con
     `_crc32c_shift(c0, n - chunk) ^ c1`.
  6. Multistream (`n >= 1024`): `chunk = (n // 32) * 8`; se procesan cuatro
     flujos independientes `c0..c3` (el primero parte de `init`, los demás de
     `0`, para que la linealidad GF(2) permita combinarlos sin corrección de
     `init`); el bucle principal intercala cuatro `step8` por iteración para
     cubrir la latencia de 3 ciclos de la instrucción; el flujo 3 absorbe el
     resto de la entrada.
  7. Combinación: cada flujo se reubica `len_sufijo` bytes mediante
     `_crc32c_shift`, que aplica matrices GF(2) `A^(2^p)` precomputadas en
     `global_constant` (64 potencias × 16 chunks de 2 bits × 4 valores = 16
     KiB). `_shift_apply` resuelve 32 bits con 16 accesos y sin ramas ni
     desplazamientos variables; el resultado es
     `shift(c0, n-chunk) ^ shift(c1, n-2*chunk) ^ shift(c2, n-3*chunk) ^ c3`.
  8. Se aplica `xorout` y se devuelve `UInt32`. Si no hay hardware compilado,
     `crc32c_hardware` delega en `crc32c_slicing8` (slicing-by-16).
- **Entradas:** `CrcPlan` (`path: CrcPath`), `params: CrcParams`,
  `src: ImmPointer[UInt8, _]`, `n: Int`; `crc32c_hardware` recibe además
  `init: UInt32 = 0xFFFFFFFF` y `xorout: UInt32 = 0xFFFFFFFF` (estado reflejado
  inicial y máscara final); `crc_compute_named_plan` recibe el nombre/alias.
- **Valores devueltos:** `crc_compute_plan`/`crc_compute_alg_plan`/`crc_compute_named_plan`
  → `UInt64`; `crc32c_hardware` → `UInt32`; `crc_hardware_available(caps)` →
  `Bool`; `hal.crc_backend(rt)` → `CrcPath`; `hal.has_crc_hw(rt)` → `Bool`;
  las variantes `*_checked` lanzan `HalError(kind=invalid_argument)`.
- **Dependencias:** `std.sys.intrinsics.llvm_intrinsic`,
  `std.sys.info.CompilationTarget`, `std.builtin.globals.global_constant`,
  `core/capabilities.CapabilitySet`, `crc/params`, `crc/engine`,
  `crc/software`, `crc/catalog`, `core/errors`.
- **Consideraciones técnicas:**
  - `crc32c_hardware` asume que la CPU soporta la extensión si se llama
    directamente; para selección automática usar `CrcPlan.from_caps` +
    `crc_compute_plan` (o `hal.crc32c`).
  - En x86, un build con `--target-cpu=x86-64` (sin `+sse4.2/+crc32`) elimina
    la ruta hardware y usará software aunque la CPU real la soporte; para
    obtener aceleración compile con la CPU nativa (por defecto en Pixi) o
    `--target-cpu`/`--target-features` adecuados.
  - La ruta es determinista: el número de instrucciones depende solo de `n`,
    no del contenido; las ramas de `_crc32c_shift` dependen de bits de longitud
    (no de datos) y `_shift_apply` es sin ramas por bit.
  - No hay asignación dinámica ni consultas al sistema en caliente; las tablas
    GF(2) residen en `.rodata`. La combinación dual/multistream tiene un coste
    fijo por llamada amortizado desde `512`/`1024` bytes (medido como ganancia
    neta en `bench_crc`).
  - `hal.crc32c(rt, ...)` resuelve el plan con las capacidades de
    `rt.graph.first_cpu()`, valida `n >= 0` con `HalErrorKind.invalid_argument`
    y devuelve `UInt32`.
  - Verificado en host x86_64 (SSE4.2) y por compilación cruzada para
    aarch64 (intrínsecos `llvm.aarch64.crc32x/b` en LLVM) y riscv64 (fallback
    software); no se ejecutó en hardware ARM/RISC-V en este entorno.

### <a id="f22-59"></a>22.59. Software slicing-by-16 (`crc/software.mojo`)

- **Propósito general:** ofrecer la ruta software de máxima eficiencia para
  CRC-32C y CRC-32/ISO-HDLC (polinomios reflejados) mediante slicing-by-16 con
  tablas precomputadas en tiempo de compilación y almacenadas en `.rodata`.
- **Casos de uso:** arquitecturas sin instrucción CRC dedicada (RISC-V,
  LoongArch, builds genéricos), fallback de `CrcPlan` cuando no hay
  `CRC32_HW`, cálculo de `crc_compute_alg` para CRC-32C/ISO-HDLC y comparativas
  frente a hardware en `bench_crc`.
- **Funcionamiento interno (paso a paso):**
  1. `_build_slicing_table(poly)` (evaluada en compilación) construye
     `tables[0]` de 256 `UInt32` con el polinomio reflejado (`0x82F63B78` para
     CRC-32C, `0xEDB88320` para IEEE) y las 15 tablas restantes con
     `tables[k][i] = (tables[k-1][i] >> 8) ^ tables[0][tables[k-1][i] & 0xFF]`.
  2. `CRC32C_SLICING16` y `CRC32_IEEE_SLICING16` son `Array[UInt32, 4096]` de
     `comptime` (16 KiB cada uno); cada kernel toma `global_constant[...]` para
     residir en `.rodata` y evitar copias por llamada.
  3. `crc32c_slicing8`/`crc32_ieee_slicing8` (nombres históricos de API): si
     `n <= 0` devuelve `init ^ xorout`. Por cada bloque de 16 bytes carga dos
     palabras con `load64_le`, separa cuatro palabras de 32 bits, `crc ^= lo0`
     y aplica 16 accesos `table.unsafe_get(...)` (tablas 15..0); después
     procesa bloques de 8 bytes con las tablas 7..0 y la cola byte a byte.
  4. Devuelve `crc ^ xorout`.
- **Entradas:** `src: ImmPointer[UInt8, _]`, `n: Int`, `init: UInt32 =
  0xFFFFFFFF`, `xorout: UInt32 = 0xFFFFFFFF`. `init` es el estado reflejado
  inicial (semántica igual a `cpu_simd.crc32c` y a la instrucción CRC32); el
  llamador que parta de `CrcParams` debe reflejar `init` con
  `reflected_init32`.
- **Valores devueltos:** `UInt32` con el CRC-32; `load64_le` → `UInt64`.
- **Dependencias:** `std.builtin.globals.global_constant`, `std.collections.Array`,
  `std.memory.ImmPointer`.
- **Consideraciones técnicas:** las tablas son inmutables y están en rodata;
  no hay asignación ni inicialización en runtime. Cada iteración hace 16
  accesos por 16 bytes (1 acceso/byte) con número fijo de operaciones por
  longitud, pero las direcciones de tabla dependen del contenido (efecto de
  caché L1): para tiempo constante estricto usar bitwise o hardware. Los
  accesos con `table.unsafe_get` eliminan comprobaciones de límites del bucle
  caliente (la validez de índices está acotada por máscaras `0xFF` y tablas de
  4096 entradas). Rendimiento medido ~2,05–2,09 GB/s en el host de referencia
  ([§22.62](#f22-62)).

### <a id="f22-60"></a>22.60. Validación, robustez y utilidades del motor CRC

- **Propósito general:** concentrar las comprobaciones de frontera, las
  utilidades de reflexión y los predicados de compatibilidad que garantizan
  resultados correctos en todos los escenarios de uso del motor CRC.
- **Casos de uso:** validar `CrcParams` construidos por usuarios, rechazar
  `n < 0` en APIs de frontera, detectar compatibilidad con núcleos
  CRC-32C/IEEE, calcular `init` reflejado y servir de base a la reflexión de
  salida sin bucles variables.
- **Funcionamiento interno (paso a paso):**
  1. `crc_validate_params(params)` comprueba `width` en 1..64 y que `poly`,
     `init` y `xorout` no tengan bits fuera de `width_mask(width)`; en caso
     contrario lanza `HalError(kind=invalid_argument, detail=..., device=-1)`.
  2. `crc_compute_checked(params, src, n)` valida parámetros y `n >= 0` y llama
     a `crc_compute`; `crc_compute_plan_checked(plan, params, src, n)` hace lo
     mismo antes de `crc_compute_plan`.
  3. `is_crc32c_reflected(params)` / `is_crc32_ieee_reflected(params)`
     comprueban `width == 32`, polinomio (`0x1EDC6F41` / `0x04C11DB7`) y
     `refin && refout`; son predicados `@inline(.always)` sin allocations.
  4. `reflect_bits(value, width)` invierte los `width` bits bajos con SWAR de
     64 bits (máscaras 0x5555..., 0x3333..., 0x0F0F..., 0x00FF..., 0xFFFF...,
     intercambio de mitades de 32 bits) y un desplazamiento final
     `64 - width`; `width <= 0` devuelve 0 y `width >= 64` devuelve la
     inversión completa. `reflected_init32(init)` ataja `0` y `0xFFFFFFFF`
     (invariantes) y si no aplica `reflect_bits(init & 0xFFFFFFFF, 32)`.
  5. `crc_compute`/`crc_compute_table`/`crc_compute_auto` con `width` inválido
     devuelven `0` sin leer `src`; `n <= 0` no procesa bytes pero sí aplica
     `refout`/`xorout` (resultado del mensaje vacío). Los bucles de bytes y
     colas no leen fuera de `[0, n)`: el hardware carga 8 bytes solo si
     `i + 8 <= n`; slicing-by-16 carga 16 bytes solo si `i + 16 <= n` (luego
     8 y byte a byte); CLMUL pliega 64/16 bytes solo si caben completos.
- **Entradas:** `params: CrcParams`, `src: ImmPointer[UInt8, _]`, `n: Int`,
  `plan: CrcPlan`, `value: UInt64`, `width: Int`, `init: UInt64`.
- **Valores devueltos:** `crc_validate_params`/`*_checked` lanzan o devuelven
  `UInt64`; predicados → `Bool`; `reflect_bits` → `UInt64`;
  `reflected_init32` → `UInt32`.
- **Dependencias:** `core/errors.HalError`, `HalErrorKind`, `crc/params`,
  `crc/engine`, `crc/hw`.
- **Consideraciones técnicas:** las funciones de cálculo de baja capa no
  lanzan (hot path sin manejo de excepciones) pero están acotadas contra
  parámetros inválidos; las fronteras de aplicación deben usar las variantes
  `*_checked`. Las comprobaciones y los SWAR dependen del ancho/parámetros
  (metadatos), nunca del contenido de los datos. Se probaron anchos inválidos,
  bits altos en `poly/init/xorout`, `n` negativo y buffers vacíos en
  `tests/unit/test_crc_engine.mojo`.

### <a id="f22-61"></a>22.61. Detección de capacidad CRC y sondas (`CapabilitySet.CRC32_HW`)

- **Propósito general:** exponer si la CPU dispone de una instrucción CRC
  dedicada, detectándolo una sola vez durante `Runtime.discover()` y sin
  consultas al sistema en rutas calientes.
- **Casos de uso:** decidir `CrcPath.hardware` frente a `slicing8` en
  `CrcPlan.from_caps`, informar `hal.has_crc_hw`/`hal.crc_backend`, validar la
  detección con fixtures y auditar capacidades en `diagnose()` (bits de
  `caps`).
- **Funcionamiento interno (paso a paso):**
  1. `CapabilitySet.CRC32_HW = 1 << 13` (bit 13, tras `FP64` bit 12) representa
     la instrucción CRC-32C por hardware; `PCLMUL = 1 << 14` y `PMULL = 1 << 15`
     representan la multiplicación carry-less SIMD para folding CRC.
  2. x86_64: `probe_x86_text(desc, cpuinfo)` (refactorizado desde `probe_x86`
     para permitir fixtures) añade `CRC32_HW` si `"sse4_2"` aparece en el texto
     y `PCLMUL` si `"pclmulqdq"`; `probe_x86` lee `/proc/cpuinfo` y delega en
     el parser.
  3. ARM64: `probe_arm` añade `CRC32_HW`/`PMULL` si `"crc32"`/`"pmull"` aparecen
     en las features de cpuinfo; la regla Device Tree `apple,` y la rama macOS
     de `_discover_cpu` los añaden para Apple Silicon. Los ARMv8 sin las
     features mantienen solo software.
  4. RISC-V y LoongArch no tienen instrucción CRC equivalente en el modelo
     actual; no se marca la capacidad y el plan usa software.
  5. `Runtime.discover()` conserva la capacidad en el `DeviceDescriptor` de la
     CPU; `hal.crc_backend(rt)` llama a `CrcPlan.from_caps(caps).path` y
     `hal.has_crc_hw(rt)` a `crc_hardware_available(caps)`.
- **Entradas:** texto de cpuinfo (real o fixture), `compat` en `probe_arm`,
  `mut desc: DeviceDescriptor`; en consulta `rt: Runtime`/`caps: CapabilitySet`.
- **Valores devueltos:** `DeviceDescriptor` actualizado en sitio; `Bool` en
  `hal.has_crc_hw`; `CrcPath` en `hal.crc_backend`.
- **Dependencias:** `core/capabilities`, `core/domain`, `sys/fs`,
  `core/runtime`, `tests/fixtures/cpuinfo_x86_sse42.txt`,
  `tests/fixtures/cpuinfo_arm_rk3588.txt`.
- **Consideraciones técnicas:** la sonda no simula resultados; en x86 depende
  de `sse4_2` real de `/proc/cpuinfo` y en ARM de `crc32` (o del contrato de
  Apple Silicon). La detección es determinista y se congela en el runtime; no
  se lee ningún fichero al calcular un CRC. `probe_x86_text` es pública para
  pruebas de regresión de flags y permite validar sin depender del host. El
  archivo de prueba `test_x86.mojo` verifica presencia y ausencia de
  `sse4_2`/`pclmulqdq`; `test_arm.mojo`/`test_apple.mojo` verifican
  `CRC32_HW` y `PMULL` en sus fixtures.

### <a id="f22-62"></a>22.62. Benchmark CRC y mediciones de ciclos (`bench_crc.mojo`)

- **Propósito general:** medir de forma reproducible throughput (GB/s y
  bytes/ciclo) y ciclos por operación de CRC-32C en las cuatro rutas
  (`hardware`, `slicing8`/slicing-by-16, `table`, `bitwise`), verificando
  corrección en cada configuración y comparando hardware frente a software.
- **Casos de uso:** validar los requisitos de rendimiento, detectar
  regresiones tras cambios en el motor, justificar los umbrales dual/multistream
  (`512`/`1024` B) y documentar cifras reales por tamaño de entrada (L1/L2/L3/RAM).
- **Funcionamiento interno (paso a paso):**
  1. Imprime modelo de CPU desde `/proc/cpuinfo`, `hal.crc_backend(rt)` y
     `hal.has_crc_hw(rt)`.
  2. Tamaños `[64, 256, 512, 1024, 4096, 65536, 1048576]` B;
     `reps = max(1, 262144 // n)` para `n <= 65536` y `1` op para 1 MiB (acota
     el tiempo total).
  3. Para cada ruta: calentamiento de 3 operaciones; `trials = 15` muestras;
     cada muestra ejecuta `reps` operaciones acumulando resultados con
     `keep()` (evita que LLVM elimine el cálculo) y mide con
     `std.time.perf_counter_ns` y `llvm.readcyclecounter` (ciclos TSC).
  4. Ordena muestras por inserción y calcula por operación:
     `ns_min`, `ns_med`, `ns_p99`, `cyc_min`, `cyc_med`; deriva
     `GB/s = n / ns_med` y `B/ciclo = n / cyc_med`.
  5. Verifica corrección con `assert_equal` contra la ruta bitwise antes de
     medir cada implementación; si no hay hardware imprime aviso y omite la
     fila `hardware`.
  6. Ilustra la comparativa con `speedup hardware vs slicing8 (mediana)`.
  7. A continuación ejecuta la sección de familias de protocolo
     (`CrcAlgorithm` representativos de CRC-8/15/16/17/21/24/32/64) en tamaños
     64/512/4096 B con el plan detectado (`hardware`, que usa CLMUL para todo lo
     que no sea CRC-32C) frente a `CrcPlan.software()`, verificando igualdad y
     reportando ns/op, ciclos TSC/op, GB/s, B/ciclo y speedup (ver §22.64).
- **Entradas:** sin argumentos; CPU/backend descubiertos en runtime; comando
  `pixi run mojo run -I src -I . tests/benchmark/bench_crc.mojo` o
  `pixi run bench` (`tools/bench/run_matrix.py` lo incluye).
- **Valores devueltos:** líneas de resultado por stdout; código 0 si todo
  compila/ejecuta y las comprobaciones pasan.
- **Dependencias:** `std.benchmark.keep`, `std.sys.intrinsics.llvm_intrinsic`,
  `std.time.perf_counter_ns`, módulos `tux_framework.api.hal`, `tux_framework.crc.*`,
  `tux_framework.sys.fs`.
- **Mediciones de referencia (host AMD Ryzen 7 4800H, Mojo 1.3.0, TSC
  ~2,89 GHz, host compartido; mediana de 15 muestras):**

| n (B) | Ruta | mediana ns/op | ciclos TSC/op (med.) | GB/s | B/ciclo TSC | speedup hw/sw |
|---:|---|---:|---:|---:|---:|---:|
| 64 | hardware | 9,00 | 26,0 | 7,11 | 2,46 | 3,4× |
| 64 | slicing-by-16 | 30,69 | 88,8 | 2,09 | 0,72 | — |
| 64 | table | 633,5 | 1833,5 | 0,101 | 0,035 | — |
| 64 | bitwise | 1091,1 | 3158,2 | 0,059 | 0,020 | — |
| 256 | hardware | 26,32 | 76,1 | 9,73 | 3,37 | 4,7× |
| 256 | slicing-by-16 | 122,9 | 355,8 | 2,08 | 0,72 | — |
| 256 | table | 1339,6 | 3877,2 | 0,191 | 0,066 | — |
| 256 | bitwise | 4311,3 | 12479,2 | 0,059 | 0,021 | — |
| 512 | hardware | 45,03 | 130,1 | 11,37 | 3,94 | 5,5× |
| 512 | slicing-by-16 | 249,2 | 721,0 | 2,05 | 0,71 | — |
| 512 | table | 2208,2 | 6391,6 | 0,232 | 0,080 | — |
| 512 | bitwise | 8611,2 | 24925,3 | 0,059 | 0,021 | — |
| 1024 | hardware | 90,48 | 261,5 | 11,32 | 3,92 | 5,4× |
| 1024 | slicing-by-16 | 491,9 | 1423,5 | 2,08 | 0,72 | — |
| 1024 | table | 3982,0 | 11525,6 | 0,257 | 0,089 | — |
| 1024 | bitwise | 17207,4 | 49806,1 | 0,060 | 0,021 | — |
| 4096 | hardware | 235,5 | 680,1 | 17,40 | 6,02 | 8,3× |
| 4096 | slicing-by-16 | 1965,4 | 5687,2 | 2,08 | 0,72 | — |
| 4096 | table | 14724,2 | 42617,8 | 0,278 | 0,096 | — |
| 4096 | bitwise | 69253,7 | 200445,3 | 0,059 | 0,020 | — |
| 65536 | hardware | 2920,5 | 8424,5 | 22,44 | 7,78 | 10,8× |
| 65536 | slicing-by-16 | 31431,5 | 90951,3 | 2,09 | 0,72 | — |
| 65536 | table | 232836,8 | 673923,8 | 0,282 | 0,097 | — |
| 65536 | bitwise | 1106153 | 3201571 | 0,059 | 0,020 | — |
| 1048576 | hardware | 46297 | 133835 | 22,65 | 7,83 | 11,1× |
| 1048576 | slicing-by-16 | 512682 | 1483814 | 2,05 | 0,71 | — |
| 1048576 | table | 3686496 | 10670376 | 0,284 | 0,098 | — |
| 1048576 | bitwise | 17638282 | 51053775 | 0,059 | 0,021 | — |

- **Ciclos de núcleo medidos con `perf stat -e cycles:u,instructions:u`**
  (64 KiB, `taskset -c 0`, 2000 operaciones por ruta): hardware ≈ 12 454
  ciclos/op (5,26 B/ciclo de núcleo, ~20 303 instrucciones/op); slicing-by-8
  de referencia ≈ 120 457 ciclos/op (0,544 B/ciclo, ~233 743 instrucciones/op).
  Con slicing-by-16 la ruta software mejora a ~2,05–2,09 GB/s. La relación frente a
  las columnas TSC refleja que el TSC es de frecuencia constante (~2,89 GHz)
  mientras el núcleo varía con turbo/frecuencia efectiva; ambas cifras son
  útiles y se reportan por separado.
- **Consideraciones técnicas:** los valores absolutos varían con carga del
  host, frecuencia y migración de núcleos; las comparativas relativas y la
  corrección KAT son estables. Para mayor repetibilidad usar `taskset -c 0`,
  gobernador `performance` y ausencia de procesos ruidosos. La tabla `table`
  construye 256 entradas por llamada (2 KiB) mediante duplicación (~255 pasos,
  ~3× más rápida que el bucle de 8 bits anterior), por eso sigue siendo lenta
  en tamaños pequeños; en grandes compite con slicing-by-16/hardware. El bitwise tiene coste
  fijo y es el más lento pero sin acceso a tabla dependiente de datos. Los
  búferes se llenan con patrón pseudoaleatorio, se calientan antes de medir y
  el resultado se acumula con `keep()`; sin esa protección LLVM puede eliminar
  el bucle (medición errónea).

### <a id="f22-63"></a>22.63. Pruebas de aceleración, validación y determinismo multiplataforma

- **Propósito general:** validar corrección, resiliencia y determinismo temporal
  de todas las rutas CRC y verificar que el código compila para los objetivos
  soportados con fallback software cuando no hay instrucción CRC.
- **Casos de uso:** CI local/remota, regresión de la aceleración hardware,
  verificación de fallback en hosts sin SSE4.2/CRC32, pruebas de tiempo
  constante y auditoría de compilación cruzada.
- **Funcionamiento interno (paso a paso):**
  1. `tests/unit/test_crc_engine.mojo` (9 tests): validación de parámetros y
     errores `invalid_argument`; `crc_compute_auto` vs bitwise en longitudes
     0..8192 y offsets 1/7 con CRC-32C/CRC-32 IEEE y `init`/`xorout`
     personalizados; tabla (construcción por duplicación) vs bitwise; semántica
     directa de slicing-by-16; ruta hardware condicional comparando 29
     longitudes (0..65537, incluidas fronteras 255/256/257, 511/512/513,
     1023/1024/1025) y offsets con bitwise, más `hal.crc32c`/`hal.crc_backend`;
     repetibilidad de 5 llamadas; equivalencia `crc_compute_clmul_alg` vs bitwise
     en las 112 variantes y 26 longitudes (0..4097); `crc_compute_clmul` con
     parámetros personalizados, polinomio par y ancho inválido; selección de
     plan con `PCLMUL`/`PMULL`/`CRC32_HW`, familias de protocolo con offsets y
     `hal.crc`. `tests/unit/test_memory.mojo` (7 tests) añade alineación mínima
     de arena, rechazo de `bytes<0` y copia/relleno SIMD con cola (len=19) y
     buffers vacíos.
  2. `tests/constant_time/test_crc_engine_ct.mojo` (3 tests): mide bitwise,
     slicing-by-16, hardware (dual/multistream con tablas de 2 bits) y CLMUL
     sobre el mismo búfer rellenado con ceros/patrón, alterna el orden de rondas,
     usa `keep()` y exige coincidencia de mínimo (≤ 1–2 %) y mediana (≤ 5 % en
     host compartido); imprime p99. El gate estricto `p99 - p50 < 1 %` se reserva
     a entorno aislado (`taskset -c 0`, prioridad RT).
  3. Tests de arquitectura: `test_x86.mojo` añade fixtures con/sin
     `sse4_2`/`pclmulqdq` y comprueba `CRC32_HW` y `PCLMUL`; `test_arm.mojo`
     comprueba `CRC32_HW`/`PMULL` en RK3588 y su ausencia en fallback;
     `test_apple.mojo` comprueba `CRC32_HW`/`PMULL` en Apple Silicon.
  4. Compilación cruzada verificada manualmente: `mojo build -I src -I .
     --target-cpu=x86-64` ejecuta el fallback software (plan no hardware/clmul)
     y mantiene paridad en las 112 variantes; `--target-triple=aarch64-unknown-linux-gnu
     --emit llvm` y `--target-triple=arm64-apple-macosx --emit llvm` generan
     `llvm.aarch64.crc32x/b` (32 referencias) y `pmull` (29 referencias);
     `--target-triple=riscv64-unknown-linux-gnu --emit llvm` compila la ruta
     software. El código ejecutado en el host x86_64 (SSE4.2+PCLMUL) corre
     hardware, CLMUL y software con paridad bit a bit; ARM/RISC-V y Apple se
     validan por compilación y la lógica de determinismo es independiente de ISA.
- **Entradas:** ejecución directa con `pixi run mojo run -I src -I . <suite>`
  o `pixi run test`; fixtures de `tests/fixtures/`.
- **Valores devueltos:** informe `TestSuite` con `pass/fail/skip`; código 0
  si todas pasan; `run-tests.sh` devuelve 1 si alguna falla.
- **Dependencias:** `std.testing.TestSuite`, `std.benchmark.keep`,
  `std.time.perf_counter_ns`, `tux_framework.crc.*`, `tux_framework.api.hal`.
- **Consideraciones técnicas:** las pruebas de tiempo usan `keep()` y búfer
  rellenado in situ para eliminar DCE y sesgos de dirección; en hosts
  compartidos la mediana/p99 puede sufrir ruido de planificación, por eso el
  criterio operativo combina mínimo/mediana y el gate estricto se aplica con
  afinidad. No se debilitan pruebas existentes; el test de tiempo constante
  original se mantiene. La ruta hardware solo se ejecuta si
  `hal.has_crc_hw(rt)` indica soporte real; en caso contrario los tests
  verifican el fallback software.

### <a id="f22-64"></a>22.64. Aceleración SIMD genérica por folding CLMUL (`crc/clmul.mojo`)

- **Propósito general:** acelerar **cualquier** variante CRC del catálogo
  (anchos 1..64 con polinomio impar) mediante folding polinómico con
  multiplicación carry-less SIMD: `PCLMULQDQ` en x86_64 y `PMULL` en ARM64.
  Cubre las familias usadas en protocolos de comunicación (UART, I2C, SPI,
  RS-485, CAN 2.0, CAN-FD, USB, Ethernet) sin ramas dependientes del contenido.
- **Casos de uso:** cálculo de CRC-8/15/16/17/21/24/32/64 por `hal.crc`,
  `crc_compute_alg_plan` y `crc_compute_clmul_alg`; tramas cortas de sensores y
  buses (4–64 B) donde el coste fijo importa; streams grandes donde el folding
  de 16 B/iter supera al software; escenarios de tiempo real que exigen
  instrucciones y accesos fijos para la misma longitud.
- **Funcionamiento interno (paso a paso):**
  1. Compilación: `X86_PCLMUL_COMPILED = is_x86() and has_sse4() and has_avx()`
     y `ARM_PMULL_COMPILED = is_arm()`; `CLMUL_COMPILED` resume ambos. Si no se
     cumple, `crc_compute_clmul*` delega en `crc_compute_auto` y los intrínsecos
     se eliminan (builds genéricos `--target-cpu=x86-64` sin fallo de LLVM).
  2. Detección: `Runtime.discover()` marca `PCLMUL` (x86, token `pclmulqdq`) o
     `PMULL` (ARM, token `pmull` y regla Apple). `CrcPlan.from_caps` elige
     `CrcPath.hardware` si hay `CRC32_HW`; si no, `CrcPath.clmul` si hay
     `PCLMUL`/`PMULL`; si no, `slicing8`. `CrcPath.clmul` y `CrcPath.hardware`
     son rutas hardware (`CrcPlan.is_hardware()`).
  3. Modelo: se trabaja en el dominio desplazado `W = reg * x^-w mod P`, con
     recurrencia por bit `W' = W*x + bit (mod P)`. El estado inicial es
     `W0 = init * x^-w mod P` (generado como `crc_winit(alg)` o calculado con
     `_winit_shifted` para parámetros arbitrarios).
  4. Folding: cada bloque de 16 bytes se carga en dos lanes de 64 bits
     big-endian (`_load_block_be` con `byte_swap` + SWAR `_reflect_bytes64` si
     `refin`; el compilador lo vectoriza con `vpshufb`) y se pliega con
     `acc = block ^ ((acc.lo * C0) ^ (acc.hi * C1))`. En x86 se usan dos
     `llvm.x86.pclmulqdq` con selectores inmediatos `UInt8(0)` y `UInt8(0x11)`;
     en ARM dos `llvm.aarch64.neon.pmull64`.
  5. ILP: para variantes del catálogo con `n >= 64` se usan 4 cadenas
     independientes `a0..a3` que procesan 4 bloques por iteración (64 B) con
     las constantes `F^4` (`x^512`/`x^576 mod P`); al final se combinan con
     `F^3(a0) ^ F^2(a1) ^ F(a2) ^ a3` (la cadena 3 absorbe `W0`). El camino
     genérico `CrcParams` usa una sola cadena.
  6. Constantes: para variantes del catálogo se usan las tablas generadas
     `crc_clmul_constants(alg)` (`x^128`, `x^192`, `x^256`, `x^320`, `x^384`,
     `x^448`, `x^512`, `x^576 mod P`), `crc_k64(alg)` y `crc_winit(alg)` (112
     casos `comptime` en `catalog.mojo`); para `CrcParams` arbitrarios se
     calculan con `_fold_constants`/`_winit_shifted`.
  7. Reducción y cola: con `K64 = x^64 mod P` se pliega la mitad alta con
     `_clmul64` (2 pliegues para ancho <= 33, 3 para <= 43, 4 para <= 48) hasta
     dejar el estado en 64 bits y se aplica Horner sobre 64 bits (`_mul_x` sin
     ramas); para ancho 64 se usa Horner de 128 bits. Los bytes restantes `< 16`
     se procesan bit a bit (reflejando el byte si `refin`). Después se deshace
     el dominio desplazado con `width` pasos de `_mul_x`, se aplica `refout`
     (`reflect_bits` SWAR) y `xorout`, y se enmascara.
  8. Umbrales deterministas (`_should_use_clmul`): `n < 16` (o `n < 32` si
     `width > 32`) delega en software; para CRC-32/ISO-HDLC e iSCSI (donde el
     software dispone de slicing-by-16) el cruce es `n < 1024`. Todos los
     umbrales dependen solo de parámetros y longitud, nunca del contenido.
- **Entradas:** `params: CrcParams` o `alg: CrcAlgorithm`,
  `src: ImmPointer[UInt8, _]`, `n: Int`; `consts: SIMD[DType.uint64, 8]` con
  las constantes `F^1..F^4`, `k64: UInt64` y `w_init: UInt64` en los núcleos
  internos.
- **Valores devueltos:** `UInt64` con el CRC canónico (incluye `refout` y
  `xorout`); `clmul_available_compiled()` y `clmul_supported_params(params)` →
  `Bool`.
- **Dependencias:** `std.bit.byte_swap`, `std.sys.intrinsics.llvm_intrinsic`,
  `std.sys.info.CompilationTarget`, `crc/catalog` (constantes generadas),
  `crc/engine`, `crc/params`, `crc/software.load64_le`.
- **Consideraciones técnicas:**
  - Requisito `poly & 1 == 1` (los 112 polinomios del catálogo lo cumplen)
    para que `x` sea invertible y el dominio desplazado sea exacto; si no,
    delega en `crc_compute_auto`.
  - Determinismo: el número de operaciones depende solo de `n`, `width`,
    `refin`/`refout` y de las constantes; no hay tablas indexadas por datos ni
    ramas por contenido. Las ramas de `refin` y `refout` dependen de metadatos.
  - La reducción y la cola dominan el coste fijo (~0,1–0,2 µs por operación)
    tras usar `K64` y constantes precomputadas; por eso las entradas muy cortas
    usan software. Las 4 cadenas suben el throughput de CLMUL ~1,4× en 4 KiB y
    reducen la dependencia serial de `pclmulqdq`.
  - Verificado bit a bit para las 112 variantes en 26 longitudes (0..4097,
    incluidas fronteras de 64 B), offsets 1/7, `init`/`xorout` personalizados y
    compilación cruzada a aarch64 (`pmull` en LLVM) y x86 genérico/riscv64
    (fallback software).
- **Mediciones de referencia (host AMD Ryzen 7 4800H, mediana; `bench_crc`,
  host compartido):**

| Variante | n=64 ns/op | speedup | n=512 ns/op | speedup | n=4096 ns/op | speedup | GB/s (4096) |
|---|---:|---:|---:|---:|---:|---:|---:|
| CRC-8/SMBUS | 208,4 | 5,27× | 247,3 | 8,91× | 619,9 | 23,5× | 6,61 |
| CRC-16/MODBUS | 219,8 | 5,01× | 281,5 | 7,77× | 794,6 | 18,4× | 5,15 |
| CRC-15/CAN | 172,9 | 6,46× | 212,6 | 40,8× | 551,7 | 126,0× | 7,42 |
| CRC-17/CAN-FD | 176,2 | 6,21× | 213,7 | 40,5× | 556,6 | 127,3× | 7,36 |
| CRC-24/OPENPGP | 188,8 | 6,01× | 225,9 | 9,64× | 566,1 | 25,8× | 7,24 |
| CRC-64/XZ | 296,7 | 3,69× | 351,0 | 6,24× | 863,5 | 17,0× | 4,74 |
| CRC-32/ISO-HDLC | 45,9 | 0,83× | 258,5 | 0,99× | 813,4 | 2,45× | 5,04 |
| CRC-32/ISCSI (CRC32 hw) | 11,8 | 3,13× | 53,4 | 4,68× | 244,3 | 8,10× | 16,77 |

  En CRC-15/CAN a 4096 B: CLMUL ≈ 1 588 ciclos TSC/op (2,58 B/ciclo) frente a
  ≈ 201 249 ciclos (0,020 B/ciclo) software. CRC-32/ISO-HDLC en n=64 y n=512
  usa slicing-by-16 por debajo del umbral de 1024 B; a partir de ahí domina
  CLMUL. Cifras completas y `perf stat` de CRC-32C en [§22.62](#f22-62).

---

### <a id="f22-65"></a>22.65. Sistema de encriptación AES multiplataforma (`crypto/`)

- **Módulos:** `sys/hwcaps`, `crypto/params`, `crypto/aes_soft`,
  `crypto/aes_hw`, `crypto/ghash`, `crypto/sha`, `crypto/drbg`,
  `crypto/engine`; fachada Tier 0 en `api/hal.mojo`.
- **Capacidades nuevas (`CapabilitySet`):** `AES_HW` (AES-NI x86, ARMv8 Crypto,
  RISC-V Zkne/Zknd), `VAES` (x86), `SHA_HW` (SHA-NI/ARM SHA2/Zknh),
  `VPCLMUL` (bit 23) y `SHA512_HW` (bit 28).
- **Detección extendida (`sys/hwcaps.mojo`):** suple lo que `CompilationTarget`
  de Mojo 1.3 no reconoce. Predicados de compilación `has_vaes()`,
  `has_vpclmulqdq()`, `has_sha_ni()` (doble compuerta `-Dvaes=true`/
  `-Dsha_ni=true` + `--target-features`); parsers puros y sondeo Linux
  (`/proc/cpuinfo`) y macOS (`sysctlbyname` para `machdep.cpu.features` y
  `leaf7_features`, `hw.optional.arm.FEAT_SHA512`).
- **Detección y plan:** `Runtime.discover()` congela `Runtime.crypto`
  (`CryptoPlan.from_caps`) y `Runtime.sha` (`ShaPlan.from_caps`). Doble
  compuerta: el binario solo contiene intrínsecos nativos si el objetivo y el
  define los habilitan, y en runtime solo los ejecuta si la capacidad está
  presente; si no, software.
- **Backends hardware:**
  - x86_64: `llvm.x86.aesni.*` (`aesenc/aesenclast/aesdec/aesdeclast/aesimc`)
    con compuerta SSE4+AVX; ruta **VAES 256** (`aesenc.256/...`) con 2 bloques
    por instrucción y 4 cadenas (8 bloques en vuelo) si `VAES` está compilado
    y declarado; SHA-256 **SHA-NI** (`sha256rnds2/msg1/msg2`).
  - ARM64/Apple: `llvm.aarch64.crypto.*` (`aese/aesd/aesmc/aesimc`).
  - RISC-V 64: `llvm.riscv.aes64{es,esm,ds,im}` (Zkne/Zknd).
  - GHASH: `PCLMULQDQ` (x86) / `PMULL` (ARM64) con respaldo software.
- **Ruta software de tiempo constante:** AES con S-box **bitsliced** (inverso
  GF(2⁸) + afin), `MixColumns` con `xtime` y máscaras; SHA-256/384/512 con
  agenda circular de 16 palabras y sin tablas por secreto; HMAC RFC 2104.
- **Modos:** ECB, CTR y CBC (NIST SP 800-38A, sin relleno), GCM autenticado
  (SP 800-38D) con IV de 96 bits o general, AAD, etiquetas de 4..16 bytes y
  verificación en tiempo constante **antes** de escribir texto plano. CTR/GCM
  y ECB procesan 4 bloques por grupo (8 con VAES); el descifrado CBC 4 bloques.
- **CSPRNG:** `CtrDrbg` CTR_DRBG AES-256 no-df (SP 800-90A §10.2.1, seedlen 48
  B), validado con vectores CAVP (240/240), entropía de `/dev/urandom` vía
  libc, límite de 64 KiB por petición y `zeroize`.
- **API Tier 0:** `crypto_backend`, `has_aes_hw`, `has_vaes`, `has_vpclmulqdq`,
  `sha_backend`, `has_sha_hw`, `crypto_self_test`, `aes_*` (clave, bloque,
  ECB/CTR/CBC/GCM), `sha256/384/512`, `hmac_sha256/512`, `random_bytes`,
  `Csprng`; higiene con `aes_zeroize`/`secure_zero`/`Csprng.zeroize`.
- **Errores:** `HalError(invalid_argument)` para longitudes inválidas
  (clave, `n` no múltiplo de 16 en ECB/CBC, longitudes negativas,
  `iv_len==0`, `tag_len` fuera de 4..16, petición DRBG >64 KiB o sin
  instanciar); `HalError(kat_failed)` en autoprueba.
- **FIPS 140-3:** FIPS-197, FIPS 180-4, SP 800-38A/38D y SP 800-90A; KAT de
  arranque y mitigaciones de canal lateral; conformidad de diseño, no
  certificación formal (requiere laboratorio CMVP).
- **Compilación cruzada verificada:** aarch64/Apple (`+aes`), riscv64
  (`+zkne,+zknd`), x86 `+sha` y `+vaes` emiten las instrucciones esperadas;
  x86 genérico elimina las rutas hardware y compila solo software.
- **Guía de integración:** [docs/guides/crypto.md](guides/crypto.md).

### <a id="f22-66"></a>22.66. Pruebas y benchmark criptográfico (`test_aes_kat`, `bench_crypto`)

- **KAT AES (`tests/kat/test_aes_kat.mojo`):** S-box e InvS-box (256 bytes),
  AES-128/192/256 (FIPS-197 Apéndice C) en software y hardware, SP 800-38A
  CTR/CBC, SP 800-38D GCM TC1..TC4 (AAD y longitudes no alineadas), GHASH y
  autoprueba (11/11).
- **KAT SHA/HMAC (`tests/kat/test_sha_kat.mojo`):** SHA-256/384/512 FIPS 180-4,
  HMAC-SHA256/512 RFC 4231 (incluida clave > tamaño de bloque), streaming
  incremental; planes software y SHA-NI (5/5).
- **KAT CSPRNG (`tests/kat/test_drbg_kat.mojo`):** CTR_DRBG AES-256 no-df con
  vectores CAVP KAT1/KAT2/KAT3 en planes soft/hw, semilla del SO, troceado
  >64 KiB, errores y `zeroize` (4/4).
- **Unitarias (`tests/unit/test_crypto_engine.mojo`):** validación de
  parámetros, fronteras 0/1/15/16/17/31/32/33/64/100, AES-192/256 CTR
  diferencial, IV general, longitudes de etiqueta 4/8/12/16, detección de
  manipulación de tag/cifrado/AAD (sin escribir `dst`), rutas de 2/4/8 bloques
  e higiene de claves (12/12).
- **Detección extendida (`tests/unit/test_hwcaps.mojo`):** parsers x86 Linux y
  macOS (tokens en mayúsculas), ARM y RISC-V, aislamiento de tokens,
  coherencia de compuertas de compilación `-Dvaes`/`-Dsha_ni` (7/7).
- **Estadísticas CSPRNG (`tests/unit/test_csprng_stats.mojo`):** monobit, runs,
  frecuencia por bloques, chi-cuadrado de bytes y pares de bits, determinismo
  soft/hw y unicidad (5/5).
- **Tiempo constante (`tests/constant_time/test_crypto_ct.mojo`):** contenido
  nulo vs pseudoaleatorio en AES y SHA-256 software, fallo de etiqueta en
  primer vs último byte; diferencia de mínimo/mediana < 0,05 % en host
  compartido (3/3).
- **Integración (`tests/integration/test_crypto_api.mojo`,
  `test_crypto_ext_api.mojo`):** plan congelado, fachada AES/SHA/HMAC/CSPRNG,
  autoprueba, línea `crypto=`/`sha=` en `diagnose()` y errores tipados (5+4).
- **Sondas (`tests/arch/*` + fixtures):** `cpuinfo_x86_aes.txt` (VAES/SHA-NI),
  `cpuinfo_riscv_zkne.txt`, ARM/Apple con `aes`/`sha2`.
- **Benchmark (`tests/benchmark/bench_crypto.mojo`, incluido en
  `tools/bench/run_matrix.py`):** bloque, CTR, CBC y GCM (cifrado/descifrado),
  AES-128/256, SHA-256/384/512, HMAC-SHA256 y CTR_DRBG; ns/op, ciclos TSC,
  GB/s, B/ciclo y speedup.
- **Mediciones destacadas (Ryzen 7 4800H, AES-NI + PCLMUL):** bloque ~7,8 ns
  (687×); CTR 16 KiB 0,766 GB/s (243×); CBC enc 16 KiB 0,514 GB/s (163×);
  GCM 16 KiB ~0,39 GB/s (131×–148×); AES-256 GCM 156×. Con SHA-NI
  (`-Dsha_ni=true --target-features=+sha`): SHA-256 1,42 GB/s (6,64×) y
  HMAC-SHA256 1,38 GB/s (6,57×); CTR_DRBG 0,146 GB/s (79,5×). Informe
  completo en [docs/CRYPTO-PERFORMANCE-REPORT.md](CRYPTO-PERFORMANCE-REPORT.md).
- **VAES:** verificado por emisión (`%ymm`, 24 instrucciones) y compuerta de
  plan; no medido en este host porque la CPU no declara `vaes`.

### <a id="f22-67"></a>22.67. Telemetría (F2) y calibración empírica (F5)

- **Propósito general:** exponer contadores de coste cero sobre las operaciones
  de la fachada y calibrar `CostModel` con mediciones reales del host.
- **Casos de uso:** perfilar qué tier/backend atendió cada operación, detectar
  degradaciones GPU→CPU, justificar el umbral de offload y calibrar por hardware.
- **Funcionamiento interno (paso a paso):**
  1. `core/telemetry.mojo` define `ENABLE_TELEMETRY` con
     `get_defined_bool["tux_framework_TELEMETRY", False]()`; los límites de `Array`
     son `306/6/3` solo si está activo (0 bytes si no).
  2. `Telemetry.record(op, tier, backend, bytes, cycles, fallback)` actualiza
     `calls`, `fallbacks` y `meta` bajo `comptime if ENABLE_TELEMETRY`, sin
     código en el modo apagado; `begin_cycles`/`elapsed_cycles` usan `rdtsc` en
     x86 o `perf_counter_ns` en el resto.
  3. `Runtime` embebe `telemetry: Telemetry` e implementa `GpuProvider`;
     `discover(calibrate)` crea cpu/topología/grafo, `GpuState` persistente,
     tabla congelada y, si `calibrate=True`, mide con `measure_empirical` y
     reconstruye tabla y registro (`_build_table` recibe el `CostModel`).
  4. La fachada (`mut rt`) mide y registra en `scale_f32`, `map_f32`,
     `reduce_f32`, `crc` y `crc32c`; `hal.stats`, `hal.telemetry_enabled` y
     `hal.calibrate` completan la API.
  5. `CostModel.measure_empirical(rt)` ejecuta el micro-benchmark CPU/GPU
     acotado y nunca deja la arena destruida antes de tiempo.
- **Entradas:** `rt: Runtime` (mutable en operaciones y calibración); flag de
  compilación `-Dtux_framework_TELEMETRY=true`; `calibrate: Bool`.
- **Valores devueltos:** `TelemetrySnapshot`/`String` para estadísticas,
  `CostModel` para calibración, `Runtime` para `discover`.
- **Dependencias:** `std.sys.inlined_assembly` (x86), `std.time`,
  `dispatch/specialization.mojo`, `tux_framework_gpu/runtime/state.mojo` (vía
  `GpuCalibrator`), `ArenaAllocator`.
- **Consideraciones técnicas:** sin flag, `size_of[Telemetry]() == 0` y
  `begin_cycles() == 0` (verificado por `test_telemetry_zero_cost_by_default`);
  con flag, el coste es un `rdtsc` y tres incrementos por llamada de frontera.
  `measure_empirical` requiere una arena viva hasta el retorno porque los
  punteros de `allocate_unchecked` no tienen origen rastreado; el micro-benchmark
  mide 256 KiB de tráfico CPU y 64 KiB GPU por iteración. Impacto en
  determinismo: nulo sin flag; con flag no altera resultados funcionales. El
  umbral calibrado puede caer en `[1024, 1_048_576]` o quedarse en el default
  conservador 16384 si el staging GPU no compensa.

---

<a id="f23"></a>
## 23. Subsistemas de plataforma: IPC, wire, RT, concurrencia y FEC

Estas funcionalidades son **genéricas y universales** (cualquier proyecto que
use tux-framework puede reutilizarlas), funcionan en Linux y macOS, no hacen
asignación dinámica en ruta de control y no dependen de `max.*`. Viven en
`src/tux_framework/` (`ipc`, `wire`, `rt`, `exec/queue`, `sys/power`, `sys/datapath`,
`sys/signals`, `sys/log`) y en `src/tux_framework_common/` (`integrity/fec`).

### 23.1. IPC sobre memoria compartida (`tux_framework.ipc`)

- **Archivos:** `src/tux_framework/ipc/shm_channel.mojo`, `src/tux_framework/ipc/uds_client.mojo`, `src/tux_framework/ipc/uds_server.mojo`, `src/tux_framework/ipc/shm_page.mojo`, `src/tux_framework/ipc/corert.mojo`, `src/tux_framework/rt/corert.mojo`.
- **ABI SHM v2.3:** `SHM_ABI_VERSION = 0x000230`, `SHM_MAGIC = 0x54555857`;
  header 64 B + ring ctrl 128 B + ranuras de 1600 B (cabecera de 16 B +
  payload de 1536 B). Grupos de 64 B para evitar *false sharing*.
- **`ShmChannel`:** vista sobre una región compartida. `init_from_region(region,
  bytes)` valida magic y versión (`>= 0x000230`); `capacity()` devuelve
  `ring_mask + 1`; como productor `claim_slot` → `write_slot(ticket, meta,
  payload)` + `commit_slot`; como consumidor `peek_slot` → `read_slot_meta` /
  `copy_slot_payload(ticket, dst, n)` → `release_slot`. Cabecera: `tsc_freq_hz`,
  `sync_mode`, `slot_stride`, `read_daemon_hb`, `write_client_hb(tsc)`. La copia
  de payload usa bloques de 8 B con cola escalar.
- **`UdsClient`:** `connect(path = DEFAULT_UDS_PATH)` con `DEFAULT_UDS_PATH =
  "/run/tux-framework-ipc.sock"`, `receive_shm_fd()` (`recvmsg` + `SCM_RIGHTS`),
  `map_shm(bytes)` (`mmap` compartido) y `close()`. `build_sockaddr_un` maneja
  el layout Linux y macOS (`sun_len` + `sun_family`).
- **Servidor UDS (`uds_server.mojo`):** `build_listen_socket(path, backlog=64,
  mode=0660)`, `accept_client`, `get_peer_credentials` (`SO_PEERCRED` en Linux;
  `LOCAL_PEERPID` + `getpeereid` en macOS) → `PeerCred(pid, uid)`,
  `set_nonblock_cloexec`, `poll_entries_fill`/`poll_entries_revents`/`poll_wait`
  (`pollfd` como dos palabras `UInt32`), `write_all`, `close_fd`, `unlink_path`.
  Lado servidor simétrico a `UdsClient`, sin asignación dinámica.
- **Página SHM (`shm_page.mojo`):** `ShmPage.create(path, size, mode=0666)` y
  `ShmPage.open_reader(path, size)` (`ok()`, `base()`, `close()`) con
  `open(O_RDWR|O_CREAT)` + `ftruncate` + `mmap(MAP_SHARED)` sobre `/dev/shm`;
  degrada inactiva en macOS. Para un anillo SPSC usar `ShmChannel`.
- **Broker de núcleos TuxCoreRT (`tux_framework.ipc.corert` y `tux_framework.rt.corert`):**
  protocolo POD v0.4 de 704 B (`CORERT_PROTO_MAGIC=0x54585244`,
  `CORERT_PROTO_VERSION=0x0004`, `CORERT_MAX_CPUS=128`, sockets
  `/run/tuxcorertd.sock`, `/var/run`, `/tmp`) con `CorertMsg`, `CorertCmd`,
  `CorertProfile`/`CorertState`/`CorertCoreState`/`CorertError`,
  `corert_msg_init`/`valid`/`encode`/`decode`/`set_text` (copias de `cpus` y
  `text` con `unsafe_memcpy`), `corert_msg_send`,
  `corert_ok_response`/`corert_error_response`/`corert_response_init`,
  `corert_cmd_from_code`, `corert_text_from_msg`/`corert_set_text_from_app_name`/
  `corert_set_text_from_detail`, `corert_set_app_name_from_string`/
  `corert_app_name_to_string`/`corert_detail_to_string`, nombres legibles
  `corert_profile_name`/`corert_state_name`/`corert_core_state_name`,
  `corert_socket_path`/`corert_available`/`corert_strerror`,
  `CorertCoreTopology`/`corert_parse_core_topology` (hermanos SMT) y
  `CorertClient` (`connect`, `acquire`, `restore_kernel`, `status`, `query`,
  `core_info`, `core_topology`, `disconnect`). `CorertSession` adquiere el
  lease de núcleo aislado (`ACQUIRE` automático o CPU explícita con `COREINFO`
  SMT y app name del consumidor), aplica la política RT de tux-framework (`bind_rt`)
  y amplía la afinidad a todos los hilos reales del núcleo físico con
  `pin_to_cpus`; degrada al plan local sin broker y libera con `close()`
  (`RELEASE`). En macOS el socket UDS funciona y afinidad/RT degradan de forma
  segura (`not_supported`).
- **Pruebas:** `tests/unit/test_ipc_shm.mojo` (6 pruebas) y
  `tests/unit/test_corert.mojo` (6 pruebas: constantes, layout, client/session,
  helpers de protocolo y `uds_server`).

```mojo
from tux_framework.ipc.uds_client import UdsClient
from tux_framework.ipc.shm_channel import ShmChannel, SHM_ABI_VERSION

var client = UdsClient.connect()          # servidor UDS local
var fd = client.receive_shm_fd()
var region = client.map_shm(65536)
var ch = ShmChannel.init_from_region(region, 65536)
var ticket = ch.claim_slot().value()
```

### 23.2. Codec wire genérico (`tux_framework.wire.pdu_codec`)

- **Archivo:** `src/tux_framework/wire/pdu_codec.mojo`.
- **Serialización LE sin copias:** `write_u16_le`, `write_u32_le`,
  `write_u64_le`, `read_u16_le`, `read_u32_le`, `read_u64_le` sobre
  `MutPointer`/`ImmPointer[UInt8, _]`, independiente del orden de bytes del
  host (`u64` desenrollado en 8 accesos explícitos).
- **CRC-32/ISO-HDLC de dos segmentos:** `crc32_ieee_two_segments(head,
  head_len, payload, payload_len)` calcula el CRC de la cabecera y del payload
  con `crc_compute_alg` (motor nativo de 112 variantes) y los recombina con
  `crc32_combine` (matrices GF(2) en pila), sin copiar ni reprocesar la cabecera.
- **Pruebas:** `tests/unit/test_wire_codec.mojo`.

### 23.3. Reloj calibrado y tiempo real (`tux_framework.rt`)

- **Archivos:** `src/tux_framework/rt/fastclock.mojo`, `src/tux_framework/rt/sched.mojo`.
- **`TscClock`:** conversión TSC→ns en punto fijo Q32.32 sin coma flotante:
  `from_freq(hz)` o `calibrate(window_ns=1_000_000)` (mide contra
  `perf_counter_ns`, nunca en ruta caliente); `cycles_to_ns(cycles)`,
  `delta_ns(t0, t1)`. `read_tsc()` lee `rdtsc` en x86 y `perf_counter_ns` en el
  resto. `heartbeat_expired(last, now, timeout=HEARTBEAT_TIMEOUT_NS=2 ms)`.
- **`LatencyHistogram`:** 4096 cubetas de 25 ns en pila (`BUCKET_NS=25`,
  `HIST_BUCKETS=4096`), índice por recíproco sin división; `record(latency_ns)`,
  `min_ns_observed()`, `mean_ns()`, `stddev_ns()`, `spike_count()` (picos >
  `SPIKE_THRESHOLD_NS = 10_000`), `p50_ns()`, `p99_ns()`, `p999_ns()`,
  `wcet_ns()`, `percentile_permille()`.
- **`Watchdog`:** `create(timeout_ns)`, `kick(now_ns)`, `elapsed_ns`,
  `expired`.
- **Aislamiento:** `mlock_all()` (`MCL_CURRENT | MCL_FUTURE`; -1 en macOS),
  `affinity_cpu_mask(cpu)`, `affinity_mask_for_cpus(cpus, count)` y
  `pin_to_cpu(cpu)`/`pin_to_cpus(cpus, count)` (`sched_setaffinity`; el
  conjunto permite fijar un núcleo físico con todos sus hermanos SMT; en macOS
  lanzan `not_supported`).
- **Scheduling:** `online_cpus()`, `isolated_cpus()` (lee
  `/sys/devices/system/cpu/{online,isolated}`), `parse_cpu_list()`/`CpuList`
  (lista fija, `MAX_CPU_IDS=256`), `cpu_is_isolated(cpu)`,
  `set_fifo_current(prioridad)` (`SCHED_FIFO` en Linux; degradación segura en
  macOS).
- **Tiempo real duro y blando (`rt/policy.mojo`):**
  - `detect_kernel_rt() -> KernelRtInfo` (y variante pura `parse_kernel_rt`)
    clasifica el soporte con `RtSupport` (`none`/`basic`/`realtime`/`full`,
    con `code()` 0..3) y el modo máximo en `RtMode` (`none`/`soft`/`hard`),
    con flags `isolcpus`, `nohz_full`, `rcu_nocbs` y la lista de CPUs aisladas.
  - `plan_cores(info) -> CorePlan`: N ≥ 3 reserva el último núcleo RT; N ≥ 5
    reserva el penúltimo como `control_cpu` dedicado; respeta los núcleos
    aislados del kernel y nunca asigna CPU 0 a RT; el resto es housekeeping.
  - `RtClass` → prioridad POSIX 1..99 (`safety` 90, `control_cycle` 85,
    `clock_sync` 70, `profile_gen` 60, `motion` 55, `io` 50, `sensor` 45,
    `thermal` 20); solo `control_cycle` requiere núcleo dedicado.
  - `bind_current(info, plan, cls, requested, lock_memory)` / `bind_rt(cls,
    requested)` aplican el enlace al hilo: en `hard` exigen `SCHED_FIFO`,
    afinidad y `mlockall`, y degradan a `soft` (`degraded=True`) si falla
    alguno; en `soft` aplican best-effort (Linux: FIFO/afinidad/mlock; macOS:
    QoS `USER_INTERACTIVE`). El resultado `RtBinding` informa modo, CPU,
    prioridad, flags aplicados y `is_hard()`.
- **Pruebas:** `tests/unit/test_rt_clock.mojo` y `tests/unit/test_rt_policy.mojo`.

### 23.4. Concurrencia sin bloqueo (`tux_framework.exec.queue`)

- **Archivo:** `src/tux_framework/exec/queue.mojo`.
- **`MpmcQueue`:** cola multi-productor/multi-consumidor de Vyukov sobre una
  región externa `MutPointer[UInt64, _]` (`init_memory(region, capacity)` con
  capacidad potencia de 2); `push(value)`/`pop()` con atómicos
  acquire/release y sin asignación.
- **`SeqLock`:** `init_memory(region)`, `read_begin()`/`read_retry(token)`,
  `write_begin()`/`write_end(token)` para lectores consistentes sin bloquear
  escritores.
- **`SnapshotAB`:** doble buffer con cabecera de 16 B (`SNAPSHOT_HDR_BYTES`):
  `write(data, size)`, `read_begin()`/`read_retry(token)`, `active_index()`,
  `buffer_ptr(index)`; publica la copia activa de forma atómica.
- **Pruebas:** `tests/unit/test_concurrency.mojo` (incluye `simd_hash`).

### 23.5. Sondas de plataforma y datapath (`tux_framework.sys`)

- **`sys/power.mojo`:** `KernelInfo`, `parse_kernel_version(text)` →
  `(mayor, menor, patch)`, `kernel_probe()` (Linux `/proc/version`),
  `kernel_supported(info)` (`KERNEL_MIN_MAJOR = 5`), `cpu_governor()`,
  `set_cpu_governor(g)` (sysfs, lanza `HalError` si falla), `turbo_disabled()`,
  `rt_runtime_us()`, `irq_lines()` (`/proc/interrupts`). Todos con degradación
  segura si el archivo no existe.
- **`sys/tuning.mojo`:** ajuste dinámico del kernel Linux con `TuningState`
  (tablas fijas: 256 CPUs y 128 IRQs) y `TuneOutcome` (`applied`/`unavailable`/
  `failed`): `apply_cpuset` (cgroup v2 `cpuset` `isolated`→`root`),
  `apply_irq_affinity` (IRQ fuera de CPUs dedicadas + `default_smp_affinity`),
  `apply_governor` (`performance` por CPU), `apply_cstates`
  (`/dev/cpu_dma_latency` a 0), `apply_thp` (`madvise`), `apply_rt_throttling`
  (`sched_rt_runtime_us = -1`), `apply_workqueue_cpumask`; `restore_*` y
  `restore_all` revierten exactamente lo aplicado (idempotentes). Helpers:
  `write_sysfs`, `parse_cpumask_hex`, `format_cpumask_hex`,
  `format_cpumask_list`, `parse_thp_policy`, `online_cpu_ids`. Sondas
  genéricas de topología: `cgroup_v2_available()` (`statfs`), `cgroup_writable()`,
  `smt_siblings[NG](cpu, out, cap, root)` (`thread_siblings_list`),
  `irq_affinity_cpus[NG](out, cap, root)` (índice por `/proc/interrupts` con
  respaldo de barrido 0..1023), `cmdline_isolated_cpus[NG]` (`isolcpus=` de
  `/proc/cmdline`) y `housekeeping_cpus[NG]`. Acepta un `root` alternativo para
  pruebas con sysfs simulado; en macOS todo es `unavailable` sin abortar.
- **`sys/signals.mojo`:** `StopWatcher` (`create`, `pending`, `last_signal`,
  `close`) sobre self-pipe con `SA_RESTART` para parada ordenada desde `SIGINT`/
  `SIGTERM`, y `install_sigpipe_ignore()`; constantes `SIGNAL_SIGINT`,
  `SIGNAL_SIGTERM`, `SIGNAL_SIGPIPE`, `SIGNAL_PIPE_WRITE_FD`.
- **`sys/log.mojo`:** `Logger(module_name, min_level)` con `from_verbose`,
  `would_emit(level)` (evita construir `String` si no se emite), `emit` y
  `debug`/`info`/`warn`/`error` (`[NIVEL] módulo: mensaje\n` por `write(2)` a
  stderr).
- **`sys/datapath.mojo`:** `simd_hash(data, n)` (32 bits determinista, palabras
  LE con `0x45d9f3b` y rotación 5). El relleno/copia SIMD se hace con
  `Buffer.fill`/`Buffer.copy_from`.
- **Pruebas:** `tests/unit/test_power_probe.mojo` (incluye `Logger` y
  `StopWatcher`) y `tests/unit/test_power_tuning.mojo` (árbol sysfs simulado y
  sondas `smt_siblings`/`housekeeping_cpus`/`cgroup_*`).

### 23.6. Integridad compartida: GF(2⁸) y Reed-Solomon (`integrity.fec`)

- **Archivos:** `src/tux_framework_common/integrity/fec/gf256.mojo` y
  `reed_solomon.mojo`; re-exports en `integrity/fec/__init__.mojo`.
- **GF(2⁸):** polinomio `0x11D` (`GF_POLY`), tablas exponencial/logarítmica en
  `.rodata` (`global_constant`); `gf8_exp`, `gf8_log`, `gf8_mul`, `gf8_inv`,
  `gf8_muladd`, `gf8_muladd_vec` (AVX2 `vpshufb` por nibbles de 32 B/iteración,
  ruta escalar portable bit-exacta).
- **Reed-Solomon sistemático de Cauchy:** `cauchy_coeff(k, j, m)`,
  `cauchy_table_get` (tablas `.rodata` para RS(10,8)/RS(16,8)),
  `rs_valid(k, n)`, `rs_mode_dims(mode)` → `(0,0)/(8,10)/(8,16)`,
  `fec_overhead_percent(k, n)`, `rs_encode(k, n, data, parity, block_len)`,
  `rs_verify(k, n, data, parity, block_len)`, `rs_decode(k, n, blocks, present,
  block_len)` (Gauss-Jordan sobre `Array[UInt8, RS_AUG_BYTES]` en pila, tiles de
  `RS_TILE = 256` B y verificación de paridad si `RS_DECODE_VERIFY`).
- **Modos genéricos:** `FEC_MODE_OFF = 0`, `FEC_MODE_LIGHT = 1` (RS(10,8), 25 %
  de sobrecarga), `FEC_MODE_ROBUST = 2` (RS(16,8), 100 %). Cualquier otro
  `(k, n)` válido (`k < n ≤ 64`) puede usarse directamente.
- **Pruebas:** `tests/unit/test_common.mojo` (leyes de campo, paridad
  vectorial, roundtrip con borrados, RS(16,8) con 8 borrados, verificación).

### 23.7. Motor asíncrono determinista (`tux_framework.exec.reactor/executor/coro_ops`)

- **Archivos:** `src/tux_framework/exec/reactor.mojo`, `executor.mojo`, `coro_ops.mojo`.
- **Reactor (`reactor.mojo`):** `Reactor.create(caps, allow_io_uring=True)` elige
  en Linux `io_uring` (`IORING_SETUP_SQPOLL` si el kernel lo permite, si no
  normal) → `epoll`+`eventfd` → `busy`; en macOS `kqueue` (`EVFILT_USER`) →
  `busy`. `poll_fd(fd, events, timeout_ns)` y `wait_flag(flag_addr,
  budget_cycles, clock, allow_park)` implementan el protocolo de 3 etapas
  (instantánea, micro-spin con `cpu_relax()` hasta `SPIN_BUDGET_CYCLES=4000`,
  park por rebanadas de `PARK_SLICE_NS=50_000`). Intrínsecos:
  `read_hw_cycles()` (`llvm.readcyclecounter`), `cpu_relax()` (PAUSE/YIELD/
  Zihintpause/fallback).
- **Planificador (`executor.mojo`):** `trait Executor`; `HalExecutor.create(rt)`
  construye `TaskRingBuffer` de 64 `TaskSlot` (`@align(SLOT_ALIGN)`), máscaras
  `active/ready/cancel/rt` y watchdog por `deadline_cycles`.
  `submit_event_wait`, `submit_graph_replay`, `submit_noop`, `poll_once`,
  `poll_all`, `wait_slot`, `cancel_slot`, `reap`, `shutdown`,
  `replay_graph_exec`. `poll_once` prioriza `rt_mask` salvo en
  `constant_time`; el vencimiento produce `wcet_exceeded` (realtime) o
  `timeout` (normal) y, si hay `device_id`, `Runtime.quarantine_device`.
  Con `CapabilitySet.HYBRID_CORES` reserva el P-Core de `rt.policy`
  (`realtime_cpu_hint`) y expone `numa_node_hint`/`device_numa_node`.
- **Corrutinas (`coro_ops.mojo`):** únicos `__async`/`__await`. Por las
  limitaciones verificadas del ABI de corrutinas de Mojo 1.3, las primitivas
  consumen escalares (`event_word`, `event_words`) y devuelven `Int`
  codificado: `await_event_deterministic`, `await_join_array[N]`,
  `await_race_array[N]`; `run_await_event`/`run_await_join`/`run_await_race`
  decodifican a `AwaitOutcome`; las fachadas `await_event`, `await_join`,
  `await_race` aceptan `Event`/`Array[Event,N]`/`MutPointer[Reactor]` y lanzan
  `HalError` (`invalid_argument`, `timeout`, `wcet_exceeded`).
- **Modo `constant_time`:** `set_constant_time(True)` desactiva la prioridad
  realtime (FIFO por slot) y el park del reactor.
- **Pruebas y benchmark:** `tests/unit/test_executor.mojo`,
  `tests/constant_time/test_executor_jitter.mojo`,
  `tests/benchmark/bench_async.mojo` (submit ~13 ns/op, footprint 4/8 KiB,
  jitter). Compuerta CI: confinamiento de `__async`/`__await`/`Coroutine` y
  futuros `async`/`await` a `exec/executor.mojo` y `exec/coro_ops.mojo`.
- **Preparación para Structured Async:** el único bloque con corrutinas en
  código es el `[FRONTERA DE MIGRACIÓN]` de `coro_ops.mojo` (`executor.mojo`
  sólo documenta/consume la API); la API pública estable no expone tokens ni
  tipos de corrutina. La migración está automatizada con
  `python3 tools/ci/migrate_async_tokens.py --to-stable` (y `--to-unstable`,
  `--check`, `--dry-run`), que reescribe solo código y respeta
  docstrings/cadenas/comentarios. `check_traceability.py` (160 rutas) escanea
  código real, vigila ambas familias de tokens, exige la marca de frontera,
  prohíbe sintaxis mixta y no permite tokens en `executor.mojo`. Al
  estabilizarse se ejecuta la herramienta, opcionalmente se simplifica la
  codificación escalar (`event_word`/`Int` → `Event`/`HalError` tipado si el
  ABI lo permite), se actualizan `check_traceability.py` y la documentación y
  se revalidan las 54 suites, los 3 modos, cross-compile IR y `bench_async`
  (`test_executor`, `test_async`, `test_executor_jitter` y `bench_async` como
  contrato de regresión).

### 23.8. Sockets L2 crudos, TDMA y almacenamiento resiliente (`tux_framework.net/rt/storage`)

- **Archivos:** `src/tux_framework/net/raw_l2.mojo`, `src/tux_framework/rt/tdma.mojo`,
  `src/tux_framework/storage/resilience.mojo`.
- **`net/raw_l2.mojo` (Linux/macOS × todas las ISA):** `RawL2Socket` abre una
  interfaz L2 para un `ethertype` (sin protocolo concreto). En Linux usa
  `AF_PACKET` + `SOCK_RAW` (`sockaddr_ll`), promiscuo/multicast broadcast vía
  `PACKET_ADD_MEMBERSHIP`, `PACKET_QDISC_BYPASS`, `SO_RCVBUF`, `SO_PRIORITY` y
  `SO_TXTIME` con `SCM_TXTIME` en `send_at` (si falla, degrada a envío
  inmediato). En macOS usa `/dev/bpf*` abierto con `openat` (evita conflictos
  de firma FFI de `open` en el objetivo `arm64-apple-macos14`), `BIOCSBLEN`,
  `BIOCSETIF`, `BIOCGDLT` (`DLT_EN10MB`), `BIOCGBLEN`, `BIOCIMMEDIATE`,
  `BIOCSHDRCMPLT`, `BIOCPROMISC` y un filtro BPF de 5 instrucciones por
  `ethertype`; `bpf_next_record` decodifica `bpf_hdr`. `recv` usa `poll(2)`
  no bloqueante (lee `revents` para evitar DSE con `-O3`) acotado por reloj
  monótono (`perf_counter_ns`). `interface_mac`, `link_bps` (Linux
  `/sys/class/net/<if>/speed`; 0 en macOS) y `raw_l2_available` completan la
  API. **Memoria:** `bpf_buf` es un `List[UInt8]` perezoso que solo se asigna
  al abrir BPF en macOS; `size_of[RawL2Socket]()` es **64 B en Linux** frente
  a los 32 KiB embebidos por socket anteriores (clave para SBC con poca RAM).
  Sin asignación dinámica en caliente; rutas por SO aisladas con `comptime if`.
- **`rt/tdma.mojo`:** `TokenBucket` (`create`, `create_by_rate`, `refill` con
  `UInt128`, `try_consume`, `available`, `occupancy_percent`, `reset`) y
  `TdmaCycle` (`set_windows`, `phase_ns` sin división, `window_at`,
  `window_remaining_ns`); `MAX_TDMA_WINDOWS=4`.
- **`storage/resilience.mojo`:** `record_crc` (CRC-32C), `WalWriter` y
  `wal_replay_count` (registro `[u32 len][u32 crc][u64 seq]`, `fsync` por
  lotes), `golden_save`/`golden_load`/`golden_crc` (`tmp`+`fsync`+`rename`,
  trailer `[u32 len][u32 crc]`), banderas de `open` seleccionadas por
  `comptime if` Linux/macOS.
- **Pruebas:** `tests/unit/test_raw_l2.mojo`, `tests/unit/test_tdma.mojo`,
  `tests/unit/test_storage_resilience.mojo`. La emisión de IR cruzada del
  daemon/pruebas con `raw_l2`, `tdma` y `resilience` está verificada para
  `aarch64-unknown-linux-gnu`, `arm64-apple-macos14` y
  `riscv64-unknown-linux-gnu`.

---

## Componente `tux_framework_db` (DBBridge)

- **Fachada portable:** `Connection`/`Transaction` sobre SQLite, PostgreSQL y
  MariaDB/MySQL; CRUD, transacciones RAII con savepoints, metadatos,
  `QueryOptions` (`max_rows`, `timeout_ms`), `RetryPolicy` con backoff acotado
  y redacción de credenciales (`redact_dsn`, `redact_secrets`).
- **Pool y lease:** `Pool`/`PoolConfig`/`PoolStats` thread-safe con `Lease`
  RAII, `PoolRef`, espera temporizada (`CondVar.timed_wait`), validación de
  salud y reconexión (failover), `DbMetrics` de adquisición y `Logger`
  (`would_emit`).
- **Observabilidad y RT:** `DbMetrics` (`LatencyHistogram` de
  `rt/fastclock`), `DbRtProfile` (`rt/policy` + `sys/tuning` con `restore`),
  `db_clock()`/`db_now_ms()` compartidos por proceso.
- **Clientes nativos:** SQLite con `dlopen`, caché de sentencias y `simd_hash`;
  PostgreSQL con `dlopen`, `ConnectionPool` (lease, reap, recycle,
  `DISCARD ALL` opcional) y bytea hex/escape optimizado; MariaDB con `dlopen`
  y `secure_zero` de la contraseña.
- **SIMD y rendimiento:** copias de bytes con `vectorize`/`unroll_factor=4`
  (`dbbridge/core/bytes.mojo`), `bench_db.mojo` (SELECT puntual/lote + pool) y
  `bench_db_simd.mojo` (copias SIMD vs escalar y helpers SQL); resultados de
  referencia en Linux x86_64: copia 1 KiB ~92 GB/s (x35 vs escalar), SELECT
  puntual ~2,3 µs/op (p50 ~1,9 µs, p99 ~3,1 µs), adquisición de pool ~1,6 µs.
- **Pruebas:** 12 suites DB (`test_dbbridge_{core,detection,memory,simd,rt,
  resilience,sqlite,mariadb,postgres,metrics,pool}` y `test_db_jitter`) más
  `scripts/run-tests-db.sh`, `pixi run bench-db` y `pixi run doc-gate`.

---

> **Documento vivo.** Toda funcionalidad nueva o cambio de contrato en
> `src/tux_framework/`, `plugins/`, `scripts/` o `docs/` debe reflejarse aquí en el
> mismo cambio.
