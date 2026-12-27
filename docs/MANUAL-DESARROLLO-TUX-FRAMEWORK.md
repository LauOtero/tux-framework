# Manual de Desarrollo de tux-framework

**Framework de abstracción de hardware heterogéneo para Mojo 1.3 y MAX 26.8**

| Campo | Valor |
|---|---|
| Versión del framework | `0.1.0` (ABI de plugins `1`) |
| Lenguaje | Mojo 1.3 |
| Plataforma | MAX 26.8 · Linux / macOS · x86_64 / ARM64 / RISC-V 64 / LoongArch64 |
| Documento base | [Especificación técnica](ESPECIFICACION-FRAMEWORK-TUX-HETEROGENEO.md) |
| Propósito | Manual de programación y contribución sobre el código implementado en `src/tux_framework/` |

---

## Índice

1. [Cómo leer este manual](#c1)
2. [Preparación del entorno](#c2)
3. [Organización del repositorio](#c3)
4. [Modelo mental de tux-framework](#c4)
5. [Primer programa](#c5)
6. [Tipos de dominio y capacidades](#c6)
7. [Descubrimiento de hardware](#c7)
8. [Configuración del runtime](#c8)
9. [Memoria heterogénea y arenas](#c9)
10. [Modelo de ejecución asíncrono](#c10)
11. [Dispatch determinista y KSC](#c11)
12. [Kernels CPU SIMD y catálogo CRC](#c12)
13. [Aceleración GPU con MAX 26.8](#c13)
14. [Plugins y ABI C23](#c14)
15. [Errores y degradación segura](#c15)
16. [Programación multi-arquitectura y multi-SO](#c16)
17. [Pruebas, KAT y validación continua](#c17)
18. [Construcción, benchmarks y SDK](#c18)
19. [Depuración y problemas frecuentes](#c19)
20. [Guía de estilo y contribución](#c20)
21. [Recetario (cookbook)](#c21)
22. [Apéndices](#apendices)

---

<a id="c1"></a>
## 1. Cómo leer este manual

Este manual describe **cómo programar con el framework ya implementado**, no una
propuesta. Cada fragmento de código corresponde a APIs reales de `src/tux_framework/` y
puede compilarse con:

```bash
pixi run mojo run -I src/tux_framework_common -I src/tux_framework_gpu -I src -I . <archivo.mojo>
```

Convenciones de lectura:

- **Tier 0**: fachada de alto nivel en `tux_framework.api.hal` (lo que usa el 95 % de
  los usuarios).
- **Tier 1**: API explícita de tipos y dispatch (`DeviceGraph`, `DispatchTable`,
  `Buffer`, `ArenaAllocator`, etc.).
- **Tier 2**: contratos internos (`trait Allocator`, `PluginHooks`, ABI C).
- Las rutas de archivo son relativas a la raíz del repositorio.
- Los ejemplos usan variables explícitas (`var`), punteros obtenidos con
  `unsafe_ptr()` y llamadas marcadas con `raises` cuando lanzan `HalError`.

Qué necesitas saber antes de empezar:

- Sintaxis Mojo 1.3: `def`, `var`, `comptime`, `match`, `guard`, `raises`,
  `out self`, punteros con origins.
- Conceptos básicos de SIMD y de ejecución heterogénea (host/device).
- Que el proyecto **prohíbe la asignación dinámica en rutas de runtime**.

<a id="c2"></a>
## 2. Preparación del entorno

El repositorio usa `pixi` como gestor del toolchain. `pixi.toml` declara Mojo
1.3, Python 3.12+ y MAX 26.8 (canal `max`).

```bash
# Verificar toolchain
pixi run mojo --version        # Mojo 1.3.0
pixi run mojo --help

# Tareas del proyecto
pixi run check                 # compuertas CI (malloc, ABI, trazabilidad, modularidad)
pixi run test                  # 54 suites Mojo
pixi run test-modes            # valida los 3 modos (Mojo-only, MAX-only, combinado)
pixi run build                 # ejecutables de examples/ + driver C del plugin
pixi run bench                 # matriz de benchmarks
pixi run sdk                   # empaqueta sdk/ (requiere build previo)
pixi run format                # mojo format sobre fuentes del proyecto
```

Comandos base de Mojo que usarás constantemente (el detalle por modo está en
[MODULARIZACION-tux-framework.md](MODULARIZACION-tux-framework.md)):

| Comando | Uso |
|---|---|
| `mojo run -I src/tux_framework_common -I src/tux_framework_gpu -I src -I . file.mojo` | Ejecutar un ejemplo, test o benchmark |
| `mojo run -I src/tux_framework_common -I src file.mojo` | Modo Mojo-only (sin MAX) |
| `mojo run -I src/tux_framework_common -I src/tux_framework_gpu file.mojo` | Modo MAX-only (sin `tux-framework`) |
| `mojo build -I src/tux_framework_common -I src/tux_framework_gpu -I src -o build/bin/app file.mojo` | Compilar ejecutable optimizado |
| `mojo format file.mojo` | Formatear fuente |
| `mojo doc -o api.json src/tux_framework` | Generar documentación JSON |
| `mojo debug file.mojo` | Sesión de depuración |
| `mojo precompile ...` | Precompilar paquetes `.mojoc` |

> **Nota:** la CLI de Mojo 1.3 no incluye `mojo test`. Los tests se ejecutan con
> `mojo run` sobre archivos que usan `std.testing.TestSuite`.

<a id="c3"></a>
## 3. Organización del repositorio

La estructura implementa el Anexo D de la especificación:

```text
tux-framework/
├── src/tux_framework_common/          # Núcleo compartido sin runtime (-I src/tux_framework_common)
│   ├── contracts/              # errors, domain, capabilities, tensor, config,
│   │                           # placement, logging, gpu_iface (GpuProvider)
│   ├── memory/                 # buffer, arena
│   └── integrity/              # fec/gf256, fec/reed_solomon (CRC vive en tux_framework/crc)
├── src/tux_framework_gpu/             # Componente MAX/GPU (-I src/tux_framework_gpu)
│   ├── runtime/                # state (GpuState), session (GpuSession), calibrate
│   ├── kernels/                # generic + arch/{nvidia,amd,apple}
│   ├── operators/              # general, plan, buffer (DeviceTensor)
│   ├── inference/              # engine (MaxModel, load_model, infer)
│   └── facade/                 # API pública (create_session, load_model…)
├── src/tux_framework/                 # HAL Mojo nativo (-I src)
│   ├── __init__.mojo           # Re-export del paquete
│   ├── core/                   # runtime, telemetry
│   ├── sys/                    # cpuid, devicetree, fs, hwcaps, topology, power, datapath, tuning, signals, log
│   ├── memory/                 # pool (BufferPool + prefault), zerocopy
│   ├── exec/                   # stream, event, task, graph, queue (MpmcQueue/SeqLock/SnapshotAB), reactor, executor, coro_ops
│   ├── dispatch/               # table, cost, specialization, fusion, registry
│   ├── plugin/                 # driver_abi, hooks, loader
│   ├── backend/                # cpu_simd, plugin_bridge
│   ├── gpu/                    # ruta nativa Mojo: hw, init, kernels, driver
│   ├── crc/                    # params, engine, software, hw, clmul, catalog (112 variantes)
│   ├── crypto/                 # params, aes_soft, aes_hw, ghash, sha, drbg, engine
│   ├── ipc/                    # shm_channel (ABI 0x000230), uds_client (SCM_RIGHTS), uds_server, shm_page, corert
│   ├── net/                    # raw_l2 (AF_PACKET en Linux, /dev/bpf* en macOS)
│   ├── wire/                   # pdu_codec (LE helpers + CRC de dos segmentos)
│   ├── storage/                # resilience (WAL con CRC-32C, golden image atómica)
│   ├── rt/                     # fastclock, sched (FIFO/CPUs/CpuList), policy (RT duro/blando), tdma (TokenBucket/TdmaCycle)
│   └── api/                    # hal.mojo (fachada Tier 0)
├── plugins/example/            # Plugin conforme: toml + targets + hooks + csrc
├── tests/{unit,kat,integration,constant_time,conformance,arch,performance,modes,fixtures}
├── examples/                   # Ejemplos ejecutables
├── docs/                       # Especificación, manuales, modularización, guías, diagrams
├── scripts/                    # run-tests.sh, run-modes.sh, build-release.sh, package-sdk.sh
├── tools/{wcet,crcgen,bench,ci}
├── sdk/                        # Distribución externa (solo artefactos)
├── build/                      # Artefactos (no versionado)
└── pixi.toml
```

Reglas de ubicación:

1. Un módulo Mojo nuevo va en la capa y componente que correspondan:
   `src/tux_framework_common/<paquete>/<nombre>.mojo` (sin runtime),
   `src/tux_framework_gpu/<paquete>/<nombre>.mojo` (requiere MAX) o
   `src/tux_framework/<capa>/<nombre>.mojo` (HAL Mojo nativo), en `snake_case`.
2. Un plugin nuevo va en `plugins/<nombre>/` con `plugin.toml`, `targets.mojo`,
   `hooks.mojo` y `csrc/` si necesita driver C.
3. Un test va en `tests/<tipo>/test_<módulo>.mojo`; los datos de entrada van en
   `tests/fixtures/`.
4. Un ejemplo nuevo va en `examples/<caso>.mojo` y solo importa la API pública.
5. `sdk/` solo contiene artefactos; CI rechaza cualquier `.mojo` o `.c` bajo `sdk/`.
6. Los imports siempre son relativos al paquete (`from tux-framework...`), nunca rutas
   absolutas de máquina.

<a id="c4"></a>
## 4. Modelo mental de tux-framework

tux-framework se organiza en capas:

```mermaid
flowchart TB
    L5["API pública (api/hal.mojo)"] --> L4["Ejecución y dispatch (dispatch/, exec/)"]
    L4 --> L3["Memoria (memory/)"]
    L4 --> L2["Contratos y capacidades (tux_framework_common/contracts/)"]
    L3 --> L2
    L2 --> L1["Descubrimiento (sys/, backend/)"]
    L1 --> L0["Plugins externos (plugins/)"]
```

El ciclo de vida de una sesión es siempre el mismo:

1. **Descubrir** (`discover()`): se sondea la CPU y los aceleradores, se rellena
   el `DeviceGraph` y se **congela** la `DispatchTable`.
2. **Diagnosticar** (`diagnose(rt)`): texto determinista de dispositivos,
   backends y capacidades.
3. **Ejecutar** (`scale_f32`, `reduce_f32`, `crc32c`): se resuelve el slot en la
   tabla y se ejecuta el backend elegido, degradando si es necesario.
4. **Refrescar** (`rt.refresh()`): reconstruye grafo y tabla fuera de rutas
   críticas, por ejemplo tras un cambio de hardware o de configuración.

Principios que el código respeta y que tus contribuciones deben respetar:

- **D**: dispatch determinista; la tabla no cambia mientras se ejecuta.
- **M**: cero asignación dinámica en rutas de ejecución.
- **S**: especialización en compilación (KSC) en lugar de ramas en caliente.
- **E**: errores tipados (`HalError`) y degradación explícita.
- **A**: una sola fuente de verdad por detección/ABI/versión.

<a id="c5"></a>
## 5. Primer programa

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

    var total = reduce_f32(rt, src.unsafe_ptr(), len(src))
    print("suma =", total)

    var data: List[UInt8] = [49, 50, 51, 52, 53, 54, 55, 56, 57]  # "123456789"
    print("CRC-32C =", crc32c(rt, data.unsafe_ptr(), len(data)))
```

Salida típica en un host con GPU (varía según el hardware):

```text
tux-framework 0.1
  os=OS.linux
  devices=2
  [0] kind=DeviceKind.cpu backend=BackendId.cpu_simd simd=32B caps=0x83886083
  [1] kind=DeviceKind.gpu backend=BackendId.cuda simd=16B caps=0x83951619
dispositivos: 2
dst = 2.0 4.0 6.0 8.0
suma = 10.0
CRC-32C = 3808858755
```

Reglas de uso del Tier 0:

- `discover()` se llama **una vez** al inicio (o tras `refresh`), nunca dentro de
  un bucle caliente.
- Las funciones `scale_f32`, `reduce_f32` y `crc32c` lanzan `HalError`; el
  llamador debe marcar `raises` o capturar el error.
- `n < 0` produce `HalErrorKind.invalid_argument`; `n == 0` es un no-op seguro.

<a id="c6"></a>
## 6. Tipos de dominio y capacidades

`src/tux_framework_common/contracts/domain.mojo` define enums cerrados y copiables:

```mojo
from contracts.domain import Arch, BackendId, DeviceKind, MemorySpace, MemorySpaceMask, MicroArch, OS, Vendor

def ejemplo():
    var arch = Arch.x86_64
    var kind = DeviceKind.gpu
    var space = MemorySpace.managed
    print("{} {} {}".format(arch, kind, space))   # Writable implementado
```

Los enums conforman `Equatable, ImplicitlyCopyable, Writable`, lo que permite
compararlos con `==`, usarlos en `match` exhaustivo y formatearlos con `"{}"`.

`MemorySpaceMask` es una máscara de bits con helpers `has`, `join` y `without`:

```mojo
var mask = MemorySpaceMask(MemorySpaceMask.HOST | MemorySpaceMask.DEVICE)
var mask2 = mask.join(MemorySpaceMask.DMABUF)
print(mask2.has(MemorySpaceMask.DMABUF))   # True
```

Capacidades y descriptores (`src/tux_framework_common/contracts/capabilities.mojo`):

```mojo
from contracts.capabilities import CapabilitySet, DeviceGraph, empty_device

var caps = CapabilitySet(0)
caps = caps.add(CapabilitySet.AVX).add(CapabilitySet.AVX512)
print(caps.has(CapabilitySet.AVX512))      # True

var graph = DeviceGraph()
var cpu = empty_device()
cpu.kind = DeviceKind.cpu
cpu.healthy = true
cpu.simd_bytes = 32
graph.add(cpu)
print(graph.first_cpu().optimal_width[DType.float32]())   # 8
print(graph.has_kind(DeviceKind.gpu))                      # False
```

Puntos clave:

- `CapabilitySet` usa bits de 64 bits: ISA (`AVX*`, `NEON`, `SVE*`, `RVV`,
  `LSX/LASX`), aceleradores (`GPU_COMPUTE`, `NPU`, `FPGA`, `DSP`) y sistema
  (`DMA_BUF`, `UNIFIED_MEM`, `IO_URING`, `HYBRID_CORES`).
- `DeviceDescriptor` está alineado a 64 bytes (`@align(64)`) para evitar
  falsos compartidos de caché entre hilos.
- `DeviceGraph` es una colección **fija** de `MAX_DEVICES = 8`; `add` satura en
  vez de asignar memoria.
- `optimal_width[dtype]()` divide `simd_bytes` entre `size_of[dtype]()`.

<a id="c7"></a>
## 7. Descubrimiento de hardware

El descubrimiento se concentra en `src/tux_framework/core/runtime.mojo` y las sondas en
`src/tux_framework/sys/`:

| Arquitectura | Sonda | Fuente real de datos |
|---|---|---|
| x86_64 | `probe_x86_native` + `probe_x86` (`sys/cpuid.mojo`) | `CPUID` nativo (`inlined_assembly`): vendor, familia/modelo, AVX/AVX2/AVX-512/AVX10, AMX, AES/VAES/VPCLMUL/SHA-NI/SHA512, SSE4.2; `/proc/cpuinfo` como respaldo/extra |
| ARM64 | `probe_arm` + `detect_cpu_caps` (`sys/devicetree.mojo`, `sys/hwcaps.mojo`) | `getauxval(AT_HWCAP/AT_HWCAP2)`, Device Tree (`compatible`) + `/proc/cpuinfo` (SVE/SVE2/SME) |
| RISC-V 64 | `probe_riscv` + `detect_cpu_caps` | `riscv_hwprobe` (syscall 258) + `/proc/cpuinfo` (ISA `rvv`/`zk*`/`zvbc`) + `DT_RULES` |
| LoongArch64 | `probe_loongarch` + `detect_cpu_caps` | `getauxval(AT_HWCAP)` (LSX/LASX/CRC32) + `/proc/cpuinfo` |
| Apple Silicon | `probe_arm` + `CompilationTarget.is_macos()` | regla `apple,`, `sysctl` (`FEAT_SHA512/SHA3/DotProd/SME`), memoria unificada y Metal |
| Topología | `Topology.probe()` (`sys/topology.mojo`) | sysfs (`cache/index*/size`, `node/online`, `cpu*/cpu_capacity`, `mem_info_vram_total`), `/proc/meminfo`, `sysctl` en macOS |
| Zero-copy | `ZeroCopyInfo.probe()` | `/dev/dma_heap/system` accesible, macOS |

Cada sonda rellena `DeviceDescriptor` sin asignar memoria dinámica y se ejecuta
una única vez en `discover()`. La selección de arquitectura se hace con
`comptime if CompilationTarget.is_x86()/is_arm()/is_riscv()/is_macos()`.

Las sondas ARM/RISC-V/LoongArch son funciones puras que aceptan cadenas, lo que
permite probarlas con fixtures:

```mojo
from std.pathlib import Path
from contracts.capabilities import empty_device
from tux_framework.sys.devicetree import probe_arm

def main() raises:
    var compat = Path("tests/fixtures/compatible_rk3588.txt").read_text()
    var cpuinfo = Path("tests/fixtures/cpuinfo_arm_rk3588.txt").read_text()
    var desc = empty_device()
    probe_arm(desc, compat, cpuinfo)
    print(desc.vendor, desc.uarch, desc.backend)
```

> La tabla `DT_RULES` de `devicetree.mojo` se recorre con `comptime for`, de
> modo que no se materializa un `Array` en runtime y las reglas quedan
> resueltas como comparaciones literales deterministas.

Cómo añadir una arquitectura o SoC:

1. Añade el caso en `Arch` / `Vendor` / `MicroArch` / `BackendId` si falta.
2. Añade la regla en `DT_RULES` o la rama en `probe_*`.
3. Engánchala en `_discover_cpu()` con `comptime if`.
4. Añade fixture en `tests/fixtures/` y prueba en `tests/arch/`.

<a id="c8"></a>
## 8. Configuración del runtime

`Config` (`src/tux_framework/api/hal.mojo`) es inmutable por valor y se transforma con
métodos encadenables:

```mojo
from tux_framework.api.hal import Config
from contracts.placement import PlacementPolicy

var cfg = Config.auto()                         # policy=auto, realtime=False
var rt_cfg = cfg.with_budget_ns(5000)           # presupuesto WCET en ns
var realtime = cfg.as_realtime()                # fuerza staging determinista
var staged = cfg.with_policy(PlacementPolicy.staging)
```

Políticas de colocación de memoria (`src/tux_framework_common/contracts/placement.mojo`):

| Política | Cuándo se elige |
|---|---|
| `managed` | Memoria unificada/gestionada disponible y no hay modo realtime |
| `zerocopy` | DMA-BUF disponible y no hay modo realtime |
| `staging` | Modo realtime o sin mecanismos zero-copy |

`choose_policy(available_mask, realtime)` implementa esta decisión y se usa para
determinar el camino de copia seguro.

<a id="c9"></a>
## 9. Memoria heterogénea y arenas

### 9.1. Espacios de memoria

`MemorySpace` es un parámetro de compilación (`type-state`): el espacio viaja en
el tipo del buffer, por lo que no puede olvidarse ni confundirse en runtime:

```mojo
from contracts.domain import MemorySpace
from memory.buffer import Buffer

def accept_host(b: Buffer[DType.float32, MemorySpace.host]):
    _ = b
```

### 9.2. `ArenaAllocator`

`src/tux_framework_common/memory/arena.mojo` implementa una arena *bump* sobre un
`Allocation[UInt8, alignment=64 B]`: la base y cada asignación tienen alineación
mínima de 64 B (`_align = max(alignment, 64)`).

```mojo
from contracts.domain import MemorySpace
from memory.arena import ArenaAllocator

def main() raises:
    var arena = ArenaAllocator(capacity=4096, alignment=64)
    var buf = arena.allocate_buffer[DType.float32, MemorySpace.host](len=16)
    buf.fill(1.0)
    print("len:", buf.len(), "usado:", arena.used_bytes())

    var raw = arena.allocate(bytes=100, align=64)
    print("offset tras 100 B:", arena.used_bytes())  # 64 + 100 = 164
    _ = raw
```

Propiedades:

- `allocate(bytes, align)` rechaza `bytes < 0` con `invalid_argument`, redondea
  el offset con `align_up` y lanza `HalErrorKind.out_of_memory` si no cabe: no
  hay `malloc` ni fragmentación.
- La liberación es colectiva: `deallocate` es no-op; `__deinit__` llama a
  `dealloc(self._storage^)` cuando la arena sale de ámbito.
- `allocate_buffer[dtype, space](len)` crea un `Buffer` tipado con versión 0.

### 9.3. `Buffer`

`Buffer[dtype, space]` es una vista **no propietaria** con versión para
dependencias asíncronas:

```mojo
var b = arena.allocate_buffer[DType.float32, MemorySpace.device](len=4)
b.unsafe_ptr().unsafe_store(0, 3.0)
print(b.unsafe_ptr().unsafe_load(0))     # 3.0
print(b.version())                       # 0
b.bump_version()
print(b.version())                       # 1
```

`copy_from(src_imm_pointer)` y `fill(value)` usan `vectorize` con
`simd_width_of[Scalar[dtype]]()`, `unroll_factor=4` y cola escalar; con
`len == 0` retornan sin tocar memoria. Un `MutPointer` se convierte
implícitamente a `ImmPointer` en argumentos `_`. `is_shared_memory()` es `True`
para vistas `dmabuf`/`managed` (memoria compartida CPU/GPU sin copia).

### 9.4. Memoria zero-copy (`DmaBufAllocator` y `UnifiedAppleAllocator`)

`src/tux_framework/memory/zerocopy.mojo`:

```mojo
from tux_framework.memory.zerocopy import DmaBufAllocator, UnifiedAppleAllocator

var alloc = DmaBufAllocator(16384)          # fd DMA-BUF + mmap (o respaldo)
var buf = alloc.to_buffer[DType.float32, MemorySpace.dmabuf](4096)
alloc.begin_cpu_access()                    # DMA_BUF_IOCTL_SYNC START
buf.fill(1.0)
alloc.end_cpu_access()                      # DMA_BUF_IOCTL_SYNC END
```

- `DmaBufAllocator` (Linux): `open("/dev/dma_heap/system")` +
  `ioctl(DMA_HEAP_IOCTL_ALLOC)` + `mmap(MAP_SHARED)`. Expone `fd()`, `ptr()`,
  `is_dma_buf()`; si el heap no es accesible degrada a `mmap` anónimo alineado
  (`is_dma_buf() == False`, `fd() == -1`). RAII: `__deinit__` hace `munmap` y
  `close(fd)`.
- `UnifiedAppleAllocator`: memoria alineada a 16 KiB (`_PAGE_APPLE`) apta para
  Metal/UMA; sin sincronización explícita (coherente).
- `begin_cpu_access()`/`end_cpu_access()` emiten `DMA_BUF_IOCTL_SYNC` si hay fd
  y son no-op en el respaldo/unified.
- Los `Buffer` devueltos por `to_buffer` son vistas no propietarias: mantenga
  vivo el asignador mientras use el buffer.
- Integración GPU: `scale_f32_zero_copy(gpu.state_or_raise(), src_ptr, dst_ptr, n, factor)`
  (de `tux_framework_gpu`, re-exportado por `facade`) envuelve la memoria con
  `DeviceContext.wrap_host_memory` (copia cero; Metal exige base y longitud de
  página) y devuelve `False` si no es posible.

### 9.5. `BufferPool` (F4)

`src/tux_framework/memory/pool.mojo` pre-asigna en construcción un bloque contiguo de
`num_slots` (máximo `MAX_POOL_SLOTS = 64`) slots de tamaño fijo, con stride
alineado a `POOL_ALIGN` (64 B en Linux, 128 B en Apple Silicon) y una pila
intrusiva `Array[Int16, MAX_POOL_SLOTS]` de índices libres.

```mojo
from contracts.domain import MemorySpace
from tux_framework.memory.pool import BufferPool

var pool = BufferPool(slot_bytes=256, num_slots=8)
var buf = pool.acquire_buffer[DType.float32, MemorySpace.host](len=32)
buf.fill(1.0)
print(pool.available(), pool.in_use())  # 7 1
assert_true(pool.release_buffer(buf))
```

- `acquire()`/`try_acquire()` reservan en O(1) sin syscalls ni fragmentación;
  `acquire()` lanza `out_of_memory` si está agotado.
- `release(ptr)` valida pertenencia y alineación al stride (devuelve `False`
  para punteros ajenos o doble liberación); la pila es LIFO determinista.
- `reset()` restablece todos los slots; `__deinit__` libera el bloque con
  `dealloc` (cero `malloc` en operación).

<a id="c10"></a>
## 10. Modelo de ejecución asíncrono

Los tipos asíncronos son deterministas y no asignan memoria en su operación
(`src/tux_framework/exec/`):

```mojo
from std.memory import unsafe_stack_allocation
from tux_framework.core.runtime import Runtime
from tux_framework.dispatch.table import OpId
from tux_framework.exec.graph import CommandNode
from tux_framework.exec.stream import Stream
from tux_framework.exec.task import Task

def main() raises:
    # Stream + evento
    var stream = Stream(device_id=2)
    var ev = stream.enqueue_event()          # Event ya completado
    print(ev.query(), stream.pending)        # True 1
    stream.wait(ev)
    stream.synchronize()
    print(stream.pending)                    # 0

    # Grafo ejecutable: 32 nodos fijos, replay FIFO sin malloc
    var rt = Runtime.discover()
    var src = unsafe_stack_allocation[8, Float32]()
    var dst = unsafe_stack_allocation[8, Float32]()
    var graph = stream.capture()
    graph.record(
        CommandNode(OpId.map_f32, UInt64(Int(src)), UInt64(Int(dst)), 8, 2.0)
    )
    print("replay:", graph.replay(rt))       # 1 (slots pre-resueltos)

    # Tareas tipadas e integración
    var done = Task.completed(42)
    print(done.ready(), done.wait())         # True 42
    var task = stream.submit_graph(graph, rt)
    print(task.wait())                       # 1
```

Semántica:

- `Event`: `query()` devuelve el estado; `record()`/`signal()` lo completan.
- `Task[T]`: `wait()` devuelve `T` o lanza `HalErrorKind.timeout` si no está
  lista; `cancel()` marca la tarea como completada artificialmente.
- `Stream`: mantiene el contador `pending`, acepta eventos, sincroniza, captura
  grafos y los integra con `enqueue_graph`/`submit_graph` y `cancel`.
- `CommandGraph`: `record(CommandNode)` con capacidad fija de 32 (lanza
  `out_of_memory` al llenarse); `prepare(rt)` resuelve los slots de dispatch una
  sola vez; `replay(rt)` ejecuta en orden FIFO (`map_f32`, `reduce_f32`,
  `crc32c`, `crc`, `generic`) sin revalidar capacidades; `cancel()` descarta
  nodos pendientes dejando el grafo reutilizable.

<a id="c11"></a>
## 11. Dispatch determinista y KSC

### 11.1. Tabla congelada

```mojo
from contracts.domain import BackendId
from tux_framework.dispatch.table import DispatchSlot, DispatchTable, OpId, Tier

def main():
    var table = DispatchTable()
    table.add(DispatchSlot(OpId.map_f32, Tier.software, BackendId.software, 0, 0, True))
    table.add(DispatchSlot(OpId.map_f32, Tier.cpu_simd, BackendId.cpu_simd, 0, 0, True))
    table.add(DispatchSlot(OpId.map_f32, Tier.accelerator, BackendId.cuda, 1024, 0, True))
    table.freeze()
    print(table.resolve(OpId.map_f32, 512).tier)     # Tier.cpu_simd
    print(table.resolve(OpId.map_f32, 2048).tier)    # Tier.accelerator
```

Algoritmo de `resolve(op, elems)`:

1. Busca el slot habilitado con **mayor tier** cuyo `threshold <= elems`.
2. Si ninguno cumple umbral, elige el **menor tier** habilitado para la op.
3. Si no existe ningún slot para la operación, devuelve el fallback
   `software` universal.

`resolve` está marcado `@inline(.always)`, no asigna memoria y asume la tabla
congelada: si se llama antes de `freeze()`, aborta con un mensaje explícito.

### 11.2. Modelo de coste

`CostModel.calibrated()` expone las constantes de calibración y
`break_even_elements(bytes_per_elem)` aplica:

```
T_cpu(n)   = n * bpe / B_cpu
T_accel(n) = 2 * n * bpe / B_link + n * bpe / B_accel + L_launch + L_sync
```

Si el enlace de staging no deja ventaja neta frente a la CPU, devuelve el
**umbral conservador 16384** (alineado con la especificación). El umbral se
guarda en `DispatchSlot.threshold` cuando `_build_table()` añade el slot GPU.

Calibración empírica (F5): `CostModel.measure_empirical(rt)` (o
`hal.calibrate(rt)`) mide en < 2 ms el ancho de banda real de
`scale_f32_dispatch` (2×128 KiB en `ArenaAllocator`) y, si hay `GpuState`, el
lanzamiento/sincronización, la copia host↔device y la copia device→device.
`hal.discover(calibrate=True)` reconstruye tabla y registro con el `CostModel`
medido; la arena se mantiene viva hasta el retorno porque los punteros de
`arena.allocate_unchecked` tienen origen no rastreado (Mojo la destruiría ASAP):

```mojo
var rt = hal.discover(calibrate=True)
print(rt.cost.cpu_bw_mb_s, rt.cost.launch_us)
var measured = hal.calibrate(rt)
```

### 11.3. Kernel Specialization Cache (KSC)

`src/tux_framework/dispatch/specialization.mojo` es el punto único de especialización
por ancho SIMD:

```mojo
@inline(policy)
def scale_impl[policy: InlineLevel, width: Int, unroll: Int](
    src: ImmPointer[Float32, _],
    dst: MutPointer[Float32, _],
    n: Int,
    factor: Float32,
):
    guard n > 0 else:
        return
    def _body[w: Int](i: Int) {imm dst, imm src, factor}:
        var f = SIMD[DType.float32, w](factor)
        dst.unsafe_store[width=w](i, src.unsafe_load[width=w](i) * f)
    vectorize[width, unroll_factor=unroll](n, _body)
```

Y `scale_f32_dispatch` elige el brazo con `comptime match`:

```mojo
comptime width = simd_width_of[DType.float32]()
comptime match width:
    case 16: scale_impl[.always, 16, 2](src, dst, n, factor)
    case 8:  scale_impl[.always, 8, 4](src, dst, n, factor)
    case 4:  scale_impl[.always, 4, 4](src, dst, n, factor)
    case _:  scale_impl[.always, 1, 1](src, dst, n, factor)
```

Detalles importantes de Mojo 1.3 que este archivo demuestra:

- `vectorize[width, unroll_factor=...]` recorre `n` y gestiona el resto con
  iteraciones de ancho decreciente.
- Los punteros son *register passable*, por lo que el closure captura `dst` y
  `src` como `imm` (capturar por `mut` no está permitido); la mutabilidad del
  pointee la aporta el tipo `MutPointer`.
- El closure declara su lista de captura explícita `{imm dst, imm src, factor}`.

### 11.4. Fusión de operaciones (F1)

`src/tux_framework/dispatch/fusion.mojo` compone dos transformaciones element-wise en
un único recorrido `vectorize`:

```mojo
from tux_framework.dispatch.fusion import fuse_map2, fuse_scale_bias, op_scale_f32, op_bias_f32

fuse_scale_bias(src, dst, n, 2.0, 1.0)  # dst = src * 2 + 1
fuse_map2[.float32](src, dst, n, 2.0, 1.0, op_scale_f32, op_bias_f32)
```

Las operaciones son funciones paramétricas `[w: Int](SIMD[dtype, w],
Scalar[dtype]) -> SIMD[dtype, w]` pasadas como argumentos (`F1`/`F2` se infieren
del tipo de la función). En GPU, `GpuState.fused_linear` (en `tux_framework_gpu`)
compila `fused_linear_kernel` (`dst = src * scale + bias`) una sola vez y
`fuse_linear_on_state`/`fuse_linear_f32` (y el atajo `fusion.fuse_scale_bias_gpu`)
lo ejecutan degradando a CPU con `False`.
El resultado CPU es bit-idéntico a aplicar las operaciones por separado y la
ruta GPU tiene paridad dentro de tolerancia IEEE-754.

### 11.5. Registro de kernels

`src/tux_framework/dispatch/registry.mojo` mantiene metadatos acotados de kernels:

```mojo
from contracts.capabilities import CapabilitySet
from tux_framework.dispatch.registry import KernelRegistry, KernelSpec
from tux_framework.dispatch.table import OpId

var registry = KernelRegistry()
registry.register(KernelSpec(OpId.map_f32, CapabilitySet(CapabilitySet.AVX2), 1200))
var spec = registry.find(OpId.map_f32)
print(spec.required_caps.has(CapabilitySet.AVX2), spec.wcet_ns)
```

### 11.6. Telemetría de coste cero (F2)

`src/tux_framework/core/telemetry.mojo` define `ENABLE_TELEMETRY` con
`get_defined_bool["tux_framework_TELEMETRY", False]()`. Sin
`-Dtux_framework_TELEMETRY=true`, los `Array` de `Telemetry` tienen longitud 0
(`size_of[Telemetry]() == 0`), `begin_cycles()`/`elapsed_cycles()` devuelven 0 y
`record()` no emite código. Con el flag, `Runtime.telemetry` acumula llamadas
por `(OpId, Tier, BackendId)`, degradaciones GPU→CPU, ciclos (`rdtsc` en x86,
`perf_counter_ns` en el resto) y bytes; las operaciones de fachada
`scale_f32`, `map_f32`, `reduce_f32`, `crc` y `crc32c` reciben `mut rt: Runtime`
para registrar.

```mojo
var rt = hal.discover()
var n = hal.scale_f32(rt, src, dst, len, 2.0)
print(hal.telemetry_enabled(rt))
print(hal.stats(rt))
rt.telemetry.reset()
```

`tests/integration/test_telemetry.mojo` se ejecuta con el flag (caso especial de
`scripts/run-tests.sh`); `tests/unit/test_tux-framework.mojo` verifica el modo apagado.

<a id="c12"></a>
## 12. Kernels CPU SIMD y catálogo CRC

### 12.1. Kernels de referencia

`src/tux_framework/backend/cpu_simd.mojo` contiene la referencia software:

| Función | Firma | Notas |
|---|---|---|
| `scale_f32(src, dst, n, factor=2.0)` | `@inline(.always)` → KSC | Ruta rápida portable |
| `scale_f32_scalar(src, dst, n, factor)` | bucle escalar | Referencia para KAT |
| `sum_f32(src, n) -> Float32` | reducción secuencial | Determinista, mismo orden |
| `crc32c(src, n, init=0xFFFFFFFF, xorout=0xFFFFFFFF)` | bitwise reflejado | Polinomio `0x82F63B78` |

KAT estándar de CRC-32C:

```text
CRC-32C("123456789") = 0xE3069283 (3808858755)
CRC-32C("")          = 0x00000000
CRC-32C("The quick brown fox jumps over the lazy dog") = 0x22620404
```

Al añadir un kernel:

1. Implementa la referencia escalar (para KAT).
2. Añade la ruta SIMD con `vectorize`/closures y el KSC con `comptime match`.
3. Registra metadatos WCET en `KernelRegistry` y añade slot en
   `_build_table()`.
4. Añade prueba en `tests/kat/` y comparativa en `tests/benchmark/`.

### 12.2. Catálogo CRC parametrizado

`src/tux_framework/crc/` implementa **112 variantes estándar** del catálogo CRC RevEng
(CRC-3/GSM … CRC-64/XZ). CRC-82/DARC se omite porque excede el registro
`UInt64` del motor.

| Módulo | API | Rol |
|---|---|---|
| `crc/params.mojo` | `CrcParams`, `width_mask(width)` | `width`, `poly`, `init`, `refin`, `refout`, `xorout`, `check` |
| `crc/engine.mojo` | `crc_compute`, `crc_compute_table`, `crc_compute_auto`, `crc_validate_params`, `crc_compute_checked`, `is_crc32c_reflected`, `is_crc32_ieee_reflected`, `reflected_init32`, `reflect_byte`, `reflect_bits`, `crc32_combine` | Motor genérico 1..64, validación, reflexión SWAR y combinación GF(2) de CRC-32 |
| `crc/software.mojo` | `crc32c_slicing8`, `crc32_ieee_slicing8`, `load64_le`, `CRC32C_SLICING16`, `CRC32_IEEE_SLICING16` | Tablas slicing-by-16 (`global_constant`, 16 KiB por polinomio; nombres de función históricos) |
| `crc/hw.mojo` | `CrcPath`, `CrcPlan`, `crc32c_hardware`, `crc_compute_plan`, `crc_compute_plan_checked`, `crc_compute_alg_plan`, `crc_compute_named_plan`, `crc_hardware_available` | SSE4.2/ARM CRC32, dual/multistream GF(2) con chunks de 2 bits y plan congelado (`hardware`/`clmul`/`slicing8`) |
| `crc/clmul.mojo` | `clmul_available_compiled`, `clmul_supported_params`, `crc_compute_clmul`, `crc_compute_clmul_alg` | Folding CLMUL genérico 4 cadenas (`PCLMULQDQ` x86 / `PMULL` ARM64) y reducción `K64` para 1..64 bits |
| `crc/catalog.mojo` | `CrcAlgorithm`, `CRC_COUNT`, `all_crc_algorithms`, `crc_name`, `crc_params`, `crc_clmul_constants`, `crc_fold_constants`, `crc_k64`, `crc_winit`, `crc_find`, `crc_compute_alg`, `crc_compute_alg_table`, `crc_compute_named` | Catálogo tipado, constantes CLMUL generadas (`x^128..x^576`, `K64`, `W0`) y búsqueda por nombre/alias |

Modelo canónico: `reg = init & mask`; si `refin` se refleja cada byte de
entrada; se procesan 8 bits por byte en orden MSB-first con `poly`; si `refout`
se refleja el registro final; por último `reg ^= xorout` y se enmascara.
La ruta bitwise usa máscaras aritméticas (`apply = 0 - (top ^ ibit)`) y
`reflect_bits` SWAR, sin ramas dependientes del contenido.

- `crc_compute`: ruta bitwise sin tabla, operaciones independientes del
  contenido, apta para tiempo constante; con `width` inválido devuelve 0 sin
  leer el puntero.
- `crc_compute_table`: tabla de 256 entradas en `Array[UInt64, 256]` (2 KiB en
  pila), construida por duplicación `table[2j+b] = table[j]*x + b*K` en ~255
  pasos; solo para anchos múltiplos de 8.
- `crc_compute_auto`: slicing-by-16 precomputado para CRC-32C y
  CRC-32/ISO-HDLC reflejados; tabla para otros byte-alineados con `n >= 512`;
  bitwise en el resto. `crc_compute_alg` lo utiliza.
- `crc_validate_params` / `*_checked`: validación de frontera
  (`width` 1..64, bits fuera de ancho y `n < 0` → `HalError invalid_argument`).
- `CrcPlan`: `from_caps(caps)` elige `CrcPath.hardware` si
  `CapabilitySet.CRC32_HW` está activo y la ruta hardware está compilada; si
  no, `CrcPath.clmul` si hay `PCLMUL`/`PMULL`; si no, `CrcPath.slicing8`.
  `CrcPlan.constant_time()` fuerza bitwise; `CrcPlan.software()` fuerza
  slicing/auto; `CrcPlan.hardware()` y `CrcPlan.clmul()` fuerzan hardware.
  `is_hardware()` es verdadero para `hardware` y `clmul`.
- `crc/clmul.mojo` acelera cualquier variante con polinomio impar: folding de
  16 B/iter con 4 cadenas independientes (64 B/grupo) y `PCLMULQDQ`/`PMULL`,
  estado en dominio desplazado `W = reg * x^-w mod P`, reducción con `K64` y
  Horner de 64 bits (ancho <= 48), y `crc_clmul_constants`/`crc_k64`/
  `crc_winit` precomputados por variante en el catálogo. Umbrales: `n < 16`
  (`n < 32` si `width > 32`) y `n < 1024` para CRC-32/32C con slicing-by-16
  delegan en software. `crc_compute_alg_plan` usa la ruta CLMUL con constantes
  generadas; `hal.crc(rt, alg, src, n)` es la fachada Tier 0.

Detección y aceleración hardware:

- Capacidades `CapabilitySet.CRC32_HW` (bit 13), `PCLMUL` (bit 14) y `PMULL`
  (bit 15): x86 `sse4_2`/`pclmulqdq` en `/proc/cpuinfo`; ARM `crc32`/`pmull`
  en features; Apple Silicon por ISA/regla Apple. Se detectan una sola vez en
  `Runtime.discover()`.
- `crc/hw.mojo` usa `llvm.x86.sse42.crc32.*` en x86 y `llvm.aarch64.crc32x/b`
  en ARM con `has_side_effect=False`; `crc/clmul.mojo` usa
  `llvm.x86.pclmulqdq` (selectores inmediatos 0 y 0x11) y
  `llvm.aarch64.neon.pmull64`. Gates de compilación: en x86 se exige
  `has_sse4()` + `has_avx()` (evita el fallo de selección de LLVM en builds
  genéricos sin `+crc32`/`+pclmul`); en ARM basta `is_arm()`. Si no se compila
  hardware/SIMD, el plan cae a software.
- La ruta hardware CRC-32C usa dos flujos para `n >= 512` y cuatro para
  `n >= 1024`, combinados con matrices GF(2) precomputadas (`global_constant`,
  64 potencias × 16 chunks de 2 bits × 4 valores = 16 KiB); `_shift_apply`
  resuelve 32 bits con 16 accesos sin ramas ni desplazamientos variables.
- `hal.crc32c(rt, ...)` selecciona la ruta con `CrcPlan.from_caps(caps)`;
  `hal.crc_backend(rt)` devuelve la ruta congelada y `hal.has_crc_hw(rt)`
  indica si se usará hardware.
- `tests/benchmark/bench_crc.mojo` mide `hardware`, `slicing8`
  (slicing-by-16), `table` y `bitwise` en 64 B–1 MiB con `trials=15`, `keep()`
  y ciclos TSC (`llvm.readcyclecounter`), y familias de protocolo CLMUL vs
  software. En el host de referencia (Ryzen 7 4800H): hardware ~7–23 GB/s,
  slicing-by-16 ~2,05–2,09 GB/s, tabla ~0,10–0,28 GB/s, bitwise ~0,06 GB/s;
  CLMUL hasta 7,4 GB/s y 127× software; ver tablas y `perf stat` en
  `docs/MANUAL-FUNCIONALIDADES-tux-framework.md` §22.62 y §22.64.

```mojo
from contracts.capabilities import CapabilitySet
from tux_framework.crc.catalog import CrcAlgorithm, crc_params
from tux_framework.crc.hw import CrcPlan, crc_compute_plan

var plan = CrcPlan.from_caps(CapabilitySet(1 << 13))  # o rt.graph.first_cpu().caps
var data: List[UInt8] = [49, 50, 51, 52, 53, 54, 55, 56, 57]
print(crc_compute_plan(plan, crc_params(CrcAlgorithm.crc_32_iscsi), data.unsafe_ptr(), len(data)))
```

Para tiempo constante estricto usar `CrcPlan.constant_time()` (bitwise),
la ruta hardware o CLMUL; slicing-by-16 tiene operaciones fijas pero accesos a tabla
dependientes del contenido (caché L1). Ninguna ruta asigna memoria dinámica ni
consulta el sistema en caliente.

Uso directo del catálogo software:

```mojo
from tux_framework.crc.catalog import crc_compute_named, crc_compute_alg, CrcAlgorithm

var data: List[UInt8] = [49, 50, 51, 52, 53, 54, 55, 56, 57]
print(crc_compute_alg(CrcAlgorithm.crc_16_modbus, data.unsafe_ptr(), len(data)))  # 19255 (0x4B37)
print(crc_compute_named("CRC-32/ISO-HDLC", data.unsafe_ptr(), len(data)))         # 3421780262 (0xCBF43926)
```

Alias de `crc_find`: `CRC-32` → `CRC-32/ISO-HDLC`, `CRC-32C` y `CRC-32C/iSCSI`
→ `CRC-32/ISCSI`, `CRC-16/CCITT-FALSE` → `CRC-16/IBM-3740`, `CRC-16/Modbus`
→ `CRC-16/MODBUS`. Si el nombre no existe se lanza
`HalError(kind=HalErrorKind.not_found)`.

`src/tux_framework/crc/catalog.mojo` y `tests/kat/test_crc_catalog_kat.mojo` son
generados; no se editan a mano. El flujo es:

```bash
# 1. Editar tools/crcgen/crc_catalog.csv (una fila por variante)
# 2. Validar cada check oficial y regenerar catálogo + KAT
python3 tools/crcgen/generate_mojo_crc.py
# 3. Ejecutar la suite KAT (117 pruebas)
pixi run mojo run -I src -I . tests/kat/test_crc_catalog_kat.mojo
```

### 12.3. Criptografía AES, VAES, SHA y CSPRNG (tux-framework Crypto)

`src/tux_framework/crypto/` implementa AES-128/192/256 (FIPS-197) en modos ECB, CTR,
CBC y GCM (NIST SP 800-38A/38D), SHA-256/384/512 (FIPS 180-4) con HMAC (RFC
2104), y un CSPRNG CTR_DRBG AES-256 (SP 800-90A), con planes congelados en
`Runtime.crypto` y `Runtime.sha`:

```mojo
import tux_framework.api.hal as hal
from tux_framework.crypto.params import CipherAlg, aes_zeroize

var rt = hal.discover()
print(hal.crypto_backend(rt))        # soft | x86_aesni | x86_vaes | arm_crypto | riscv_zkne
print(hal.sha_backend(rt))           # ShaPath.software | ShaPath.sha_ni
print(hal.has_vaes(rt), hal.has_sha_hw(rt))
_ = hal.crypto_self_test(rt)         # KAT de arranque (lanza kat_failed si falla)

var key_bytes: List[UInt8] = [/* 16 bytes */]
var key = hal.aes_key(CipherAlg.aes_128, key_bytes.unsafe_ptr(), 16)

var iv = List[UInt8](length=12, fill=0)
var tag = List[UInt8](length=16, fill=0)
hal.aes_gcm_encrypt(
    rt, key, iv.unsafe_ptr(), 12,
    aad.unsafe_ptr(), aad_len,
    pt.unsafe_ptr(), pt_len,
    ct.unsafe_ptr(), tag.unsafe_ptr(), 16,
)
var ok = hal.aes_gcm_decrypt(
    rt, key, iv.unsafe_ptr(), 12,
    aad.unsafe_ptr(), aad_len,
    ct.unsafe_ptr(), pt_len,
    pt_out.unsafe_ptr(), tag.unsafe_ptr(), 16,
)
aes_zeroize(key)

# SHA-2 / HMAC / CSPRNG
var msg: List[UInt8] = [/* ... */]
var dig = List[UInt8](length=64, fill=0)
hal.sha256(rt, msg.unsafe_ptr(), msg_len, dig.unsafe_ptr())
hal.sha512(rt, msg.unsafe_ptr(), msg_len, dig.unsafe_ptr())
hal.hmac_sha256(rt, key_bytes.unsafe_ptr(), 16,
                msg.unsafe_ptr(), msg_len, dig.unsafe_ptr())
var rnd = List[UInt8](length=32, fill=0)
hal.random_bytes(rt, rnd.unsafe_ptr(), 32)
var rng = hal.Csprng.init(rt)
rng.fill(rt, rnd.unsafe_ptr(), 32)
rng.zeroize()
```

- **Selección automática:** `CryptoPlan.from_caps` elige VAES 256 (si
  `VAES_COMPILED` y `CapabilitySet.VAES`), AES-NI (x86), ARMv8 Crypto
  (ARM/Apple), RISC-V Zkne/Zknd o software; `ShaPlan.from_caps` elige SHA-NI x86
  (si `SHA_NI_COMPILED` y `CapabilitySet.SHA_HW`) o software. La doble
  compuerta compilación+runtime mantiene compatibilidad binaria entre
  generaciones de CPU.
- **Detección extendida (`sys/hwcaps.mojo`):** Mojo 1.3 no expone VAES,
  VPCLMULQDQ ni SHA-NI en `CompilationTarget`; `has_vaes()`,
  `has_vpclmulqdq()` y `has_sha_ni()` requieren `--target-features` y
  `-Dvaes=true`/`-Dsha_ni=true`. El sondeo multiplataforma usa `/proc/cpuinfo`
  (Linux) y `sysctlbyname` (macOS x86) o extensiones ARM + `sysctl` (Apple).
- **Modos:** `hal.aes_ctr`, `hal.aes_cbc_encrypt`, `hal.aes_cbc_decrypt`,
  `hal.aes_ecb_*`, `hal.aes_gcm_*`. ECB/CBC exigen múltiplo de 16; CTR/GCM
  aceptan cualquier longitud. CTR/GCM/ECB procesan 4 bloques por grupo (8 con
  VAES); el descifrado CBC 4 bloques.
- **Seguridad:** S-box software bitsliced sin tablas dependientes de secretos,
  SHA software sin tablas por secreto, GHASH con CLMUL/PMULL o software sin
  ramas, comparación de etiquetas en tiempo constante e incrementos de contador
  sin ramas. `aes_gcm_decrypt` verifica la etiqueta antes de escribir texto
  plano. `CtrDrbg` valida longitudes y tiene `zeroize`.
- **Referencias:** [docs/guides/crypto.md](guides/crypto.md) y
  [docs/CRYPTO-PERFORMANCE-REPORT.md](CRYPTO-PERFORMANCE-REPORT.md).

### 12.4. Servicios de sistema: IPC, wire, RT y concurrencia

Estas capas son **genéricas** (cualquier proyecto las reutiliza sin acoplarse a
un consumidor) y no usan asignación dinámica ni `max.*`.

- **IPC SHM (`tux_framework.ipc.shm_channel`)**: anillo SPSC lock-free sobre memoria
  compartida con ABI v2.3 (`SHM_ABI_VERSION = 0x000230`, header 64 B, ring
  ctrl 128 B, slot 1600 B con payload de 1536 B). El productor reserva con
  `claim_slot`, escribe con `write_slot(..., payload_ptr)` y publica con
  `commit_slot`; el consumidor usa `peek_slot`, `copy_slot_payload` y
  `release_slot`. Cabecera: `tsc_freq_hz`, `sync_mode`, `read_daemon_hb`,
  `write_client_hb`.
- **Cliente UDS (`tux_framework.ipc.uds_client`)**: `UdsClient.connect(path)` sobre
  `DEFAULT_UDS_PATH` (`/run/tux-framework-ipc.sock`), `receive_shm_fd()` con
  `SCM_RIGHTS`, `map_shm(bytes)`, `close()`. `build_sockaddr_un` soporta
  Linux y macOS.
- **Servidor UDS (`tux_framework.ipc.uds_server`)**: `build_listen_socket(path,
  backlog, mode)`, `accept_client`, `get_peer_credentials` (`SO_PEERCRED` en
  Linux; `LOCAL_PEERPID` + `getpeereid` en macOS), `set_nonblock_cloexec`,
  `poll_entries_fill`/`poll_entries_revents`/`poll_wait` (`pollfd` como dos
  palabras `UInt32`), `write_all`, `close_fd`, `unlink_path`. Lado servidor
  simétrico a `uds_client`, sin asignación dinámica.
- **Página SHM (`tux_framework.ipc.shm_page`)**: `ShmPage.create(path, size, mode)` /
  `ShmPage.open_reader(path, size)` (`ok()`, `base()`, `close()`) con
  `open`+`ftruncate`+`mmap(MAP_SHARED)` sobre `/dev/shm`; degrada inactiva en
  macOS. Para un anillo SPSC usar `ipc/shm_channel`; `ShmPage` es el mapeo
  genérico de una página SHM para snapshots/telemetría.
- **Broker de núcleos TuxCoreRT (`tux_framework.ipc.corert` + `tux_framework.rt.corert`)**:
  `CorertClient` habla el protocolo POD v0.4 de 704 B (`ACQUIRE`/`QUERY`/
  `COREINFO`/`RELEASE`, `COREINFO` con hermanos SMT); `CorertSession` compone
  el lease de núcleo aislado con `bind_rt`/`pin_to_cpus` de tux-framework y degrada
  al plan local si no hay broker. La app name es un parámetro del consumidor
  (no se fija en el framework). El módulo expone además los helpers del wire
  para servidores: `corert_msg_send`, `corert_ok_response`,
  `corert_error_response`, `corert_response_init`, `corert_cmd_from_code`,
  `corert_text_from_msg`/`corert_set_text_from_app_name`/
  `corert_set_text_from_detail`, `corert_set_app_name_from_string`/
  `corert_app_name_to_string`/`corert_detail_to_string` y los nombres legibles
  `corert_profile_name`/`corert_state_name`/`corert_core_state_name`.
- **Wire (`tux_framework.wire.pdu_codec`)**: `write_u16/32/64_le`,
  `read_u16/32/64_le` y `crc32_ieee_two_segments(head, head_len, payload,
  payload_len)`, que calcula cada segmento con `crc_compute_alg` (motor nativo
  de 112 variantes) y los recombina con `crc32_combine` (GF(2)) sin copiar ni
  reprocesar la cabecera.
- **Reloj y tiempo real (`tux_framework.rt`)**: `TscClock.from_freq` /
  `TscClock.calibrate(window_ns)` con conversión Q32.32 sin float;
  `LatencyHistogram` (4096 cubetas de 25 ns en pila, mínimo/media/desviación,
  p50/p99/p99.9/WCET, picos > 10 µs); `Watchdog` (`create`, `kick`, `expired`);
  `mlock_all`, `affinity_cpu_mask`, `affinity_mask_for_cpus`, `pin_to_cpu`,
  `pin_to_cpus`; y en `rt.sched`:
  `online_cpus`, `isolated_cpus`, `cpu_is_isolated`, `set_fifo_current`.
- **Concurrencia (`tux_framework.exec.queue`)**: `MpmcQueue` (Vyukov sobre memoria
  externa atómica), `SeqLock` (lectores consistentes sin bloqueo) y
  `SnapshotAB` (doble buffer con cabecera de 16 B: `write`/`read_begin`/
  `read_retry`).
- **Motor asíncrono determinista (`tux_framework.exec.{reactor,executor,coro_ops}`)**:
  ver sección 12.7 (reactor Linux/macOS, anillo fijo de 64 ranuras, watchdog
  WCET, modo `constant_time` y primitivas `__async`/`__await` confinadas).
- **Sondas de plataforma (`tux_framework.sys`)**: `power.mojo` (`kernel_probe`,
  `kernel_supported`, `cpu_governor`, `set_cpu_governor`, `turbo_disabled`,
  `rt_runtime_us`, `irq_lines`), `tuning.mojo` (aplicación/restauración de los
  7 mecanismos y sondas genéricas `cgroup_v2_available`, `cgroup_writable`,
  `smt_siblings`, `irq_affinity_cpus`, `cmdline_isolated_cpus`,
  `housekeeping_cpus`) y `datapath.simd_hash`. El relleno/copia SIMD se hace
  con `Buffer.fill`/`Buffer.copy_from`; el anillo SPSC con `ipc/shm_channel`
  (no duplicar).
- **Servicios de proceso (`tux_framework.sys.signals`, `tux_framework.sys.log`)**:
  `StopWatcher` (`create`, `pending`, `last_signal`, `close`) con self-pipe y
  `SA_RESTART` más `install_sigpipe_ignore()`; `Logger(module_name, min_level)`
  con `from_verbose`, `would_emit` (evita construir `String` si el nivel no se
  emite), `emit` y `debug/info/warn/error` por `write(2)` a stderr.

### 12.5. Integridad compartida: GF(2⁸) y Reed-Solomon

`src/tux_framework_common/integrity/fec/` funciona igual en Mojo puro y en MAX:

```mojo
from integrity.fec.reed_solomon import (
    FEC_MODE_LIGHT, FEC_MODE_ROBUST, FEC_MODE_OFF,
    rs_encode, rs_decode, rs_verify, rs_mode_dims, fec_overhead_percent,
)
from integrity.fec.gf256 import gf8_mul, gf8_inv, gf8_muladd_vec
```

- **GF(2⁸)** con polinomio `0x11D`, tablas exp/log en `.rodata`
  (`global_constant`), `gf8_mul`/`gf8_inv` y kernel vectorial
  `gf8_muladd_vec` (AVX2 `vpshufb` en x86; resto bit-exacto escalar).
- **Reed-Solomon sistemático** con matriz de Cauchy: `rs_encode(k, n, data,
  parity, block_len)`, `rs_decode(k, n, blocks, present, block_len)` (borrados
  mezclados datos/paridad, verificación de paridad posterior) y `rs_verify`.
  Modos: `FEC_MODE_OFF=0`, `FEC_MODE_LIGHT=1` → RS(10,8), `FEC_MODE_ROBUST=2`
  → RS(16,8); `rs_mode_dims(mode)` devuelve `(k, n)`.
- **CRC no se duplica aquí**: usar siempre `tux_framework/crc` (112 variantes).

### 12.6. Tiempo real duro y blando (`tux_framework.rt.policy`)

`src/tux_framework/rt/policy.mojo` separa la **política** (detección del kernel, plan
de núcleos, prioridades y modo efectivo) del **mecanismo** (`sched.mojo`,
`fastclock.mojo`, `sys/power.mojo`). Es portable Linux/macOS y no lanza
excepciones:

```mojo
from tux_framework.rt.policy import (
    RtClass, RtMode, bind_rt, detect_kernel_rt, plan_cores,
)

var info = detect_kernel_rt()
var plan = plan_cores(info)
print(info)   # kernel 6.8.0 platform=Linux preempt_rt=False support_level=1 ...
print(plan)   # coreplan cpus=8 housekeeping=6 rt=2 control_cpu=6 ...

# Tiempo real duro: si el kernel no es RT o falta privilegio degrada a soft.
var binding = bind_rt(RtClass.control_cycle, RtMode.hard)
print(binding)
if binding.is_hard():
    # SCHED_FIFO + afinidad al núcleo RT + memoria bloqueada
    ...

# Tiempo real blando: Linux estándar (SCHED_FIFO best-effort) o macOS (QoS).
var soft = bind_rt(RtClass.thermal, RtMode.soft)
```

- **Detección (`KernelRtInfo`):** `detect_kernel_rt()` lee `/proc/version`,
  `/proc/cmdline` y `/sys/devices/system/cpu/isolated` reutilizando
  `parse_kernel_version` y `read_text_or_empty`; `parse_kernel_rt(textos...)`
  es la variante pura para pruebas. Niveles (`RtSupport`): `none` (0),
  `basic` (1, blando), `realtime` (2, `PREEMPT_RT`), `full` (3, Linux 7.x);
  `support_level.code()` devuelve el código numérico estable. En macOS el
  soporte es `RtSupport.basic` (blando: no hay `PREEMPT_RT` ni afinidad).
- **Plan de núcleos (`plan_cores`):** con núcleos aislados por el kernel los
  respeta (ignorando CPU 0); si no, N ≥ 3 reserva el último núcleo para RT y
  N ≥ 5 reserva el penúltimo como núcleo dedicado al ciclo de control
  (`control_cpu`, `control_dedicated`). CPU 0 nunca va a RT. Usa `CpuList`
  fijo (`Array[UInt32, MAX_CPU_IDS]`, 0 malloc).
- **Prioridades (`RtClass`):** `safety` (90), `control_cycle` (85),
  `clock_sync` (70), `profile_gen` (60), `motion` (55), `io` (50), `sensor`
  (45), `thermal` (20); solo `control_cycle` exige núcleo dedicado.
- **Enlace (`bind_current` / `bind_rt`):** `effective_mode` degrada `hard` a
  `soft` si el kernel no es duro o el plan no reserva RT. En `hard` exige
  `SCHED_FIFO`, afinidad y `mlockall`; si falla alguno pasa a `soft` con
  `degraded=True`. En `soft` aplica best-effort (`SCHED_FIFO`/afinidad en
  Linux, QoS `USER_INTERACTIVE` en macOS; `mlock_all` devuelve -1 en macOS y
  `pin_to_cpu` lanza `not_supported`). Para monitorizar latencias se compone
  con `TscClock`, `LatencyHistogram` y `Watchdog` (sección 12.4).

### 12.7. Motor asíncrono determinista (`tux_framework.exec`)

`src/tux_framework/exec/` implementa un planificador asíncrono de ultra baja latencia
en Mojo 1.3 puro, portable Linux/macOS y multiarquitectura (x86_64, ARM64
Linux/Apple Silicon, RISC-V 64 y LoongArch64):

```mojo
from contracts.errors import HalError
from tux_framework.core.runtime import Runtime
from tux_framework.exec.executor import HalExecutor, replay_graph_exec
from tux_framework.exec.stream import Stream

var rt = Runtime.discover()
var ex = HalExecutor.create(rt)          # reactor + reloj + anillo de 64 slots
var stream = Stream(0)
var graph = stream.capture()             # CommandGraph a grabar con graph.record(...)
try:
    var slot = stream.submit_graph_async(graph, ex, budget_ns=50_000, realtime=True)
    var task = stream.wait_graph_async(slot, rt, ex)
    print(task.query())
except HalError as e:
    print(e)
```

- **`reactor.mojo`:** `read_hw_cycles()` (RDTSC x86, CNTVCT_EL0 ARM,
  RDCYCLE RISC-V) y `cpu_relax()` (PAUSE x86, YIELD ARM, Zihintpause RISC-V,
  fallback `readcyclecounter`). `Reactor.create(caps)` elige: Linux `io_uring`
  (SQPOLL si es posible, si no normal) → `epoll`+`eventfd` → `busy`; macOS
  `kqueue` (`EVFILT_USER`) → `busy`. `wait_flag` aplica 3 etapas con
  `SPIN_BUDGET_CYCLES=4000` y `PARK_SLICE_NS=50_000`.
- **`executor.mojo`:** `HalExecutor` con `TaskRingBuffer` de 64 `TaskSlot`
  (`@align(64)` Linux/ARM/RISC-V/LoongArch, `@align(128)` macOS → 4 KiB/8 KiB),
  máscaras `UInt64` (`active/ready/cancel/rt`), selección O(1) con
  `llvm.cttz.i64`/`llvm.ctpop.i64`, watchdog WCET (`wcet_exceeded` realtime /
  `timeout` normal), cuarentena vía `Runtime.quarantine_device`, modo
  `constant_time` (FIFO sin park), afinidad a P-Cores con
  `CapabilitySet.HYBRID_CORES` (`realtime_cpu_hint`), localidad NUMA
  (`numa_node_hint`, `device_numa_node`) y `replay_graph_exec`/`submit_graph_replay`.
- **`coro_ops.mojo`:** únicos `__async`/`__await` del framework. Primitivas
  `await_event_deterministic`, `await_join_array[N]`, `await_race_array[N]` y
  fachadas síncronas `await_event`, `await_join`, `await_race` (lanzan
  `HalError` tipado). Por el ABI de corrutinas de Mojo 1.3 (errores aplanados a
  `Error`, solo escalares `Int`/`Bool` y sin estado mutable a través de la
  suspensión) las primitivas usan `event_word`/`event_words`, devuelven `Int`
  codificado y los runners `run_await_event`/`run_await_join`/`run_await_race`
  decodifican a `AwaitOutcome`. `Event` admite bandera atómica
  (`Event.from_atomic_addr`, `signal()` con store release).
- **Compuertas:** `check_traceability.py` confina `__async`/`__await`/
  `Coroutine` (y los futuros tokens estables `async`/`await`) a
  `exec/executor.mojo` y `exec/coro_ops.mojo`; `test_executor.mojo` (unit),
  `test_executor_jitter.mojo` (constant_time) y `bench_async.mojo` (submit
  ~13 ns/op, footprint 4/8 KiB, jitter p50/p99).
- **Preparación para Structured Async (Mojo futuro):** el bloque
  `[FRONTERA DE MIGRACIÓN]` de `coro_ops.mojo` es el único con
  `__async`/`__await` en código (`executor.mojo` sólo los documenta/consume);
  la API pública (`HalExecutor`, `Executor`, `Event`, `Task[T]`, `Stream`,
  `CommandGraph`, `await_event`/`await_join`/`await_race` y `run_await_*`) no
  expone tokens ni tipos de corrutina.
  - **Herramienta de migración:** `python3 tools/ci/migrate_async_tokens.py
    --to-stable` reescribe `__async`→`async` y `__await`→`await` solo en código
    (omite docstrings, cadenas y comentarios); admite `--check --to-stable`,
    `--to-unstable` (reversa), `--dry-run` y `--root <ruta>` para pruebas. El
    recorrido ida/vuelta está verificado sin cambios en la API.
  - **Compuerta CI:** `check_traceability.py` (160 rutas) escanea solo código
    real, bloquea ambas familias (`__async`/`__await`/`Coroutine` y futuro
    `async def`/`await`) fuera de `exec/coro_ops.mojo` y `exec/executor.mojo`,
    exige la marca `[FRONTERA DE MIGRACIÓN]` con todos los tokens en/tras ella,
    prohíbe sintaxis mixta y exige que `executor.mojo` no declare tokens en
    código.
  - **Pasos al estabilizarse:** (1) ejecutar la herramienta y validar con
    `--check --to-stable`; (2) si el nuevo ABI lo permite, retirar la tabla
    escalar (`event_word`/`event_words`) y devolver `AwaitOutcome`/`HalError`
    tipado desde las primitivas, manteniendo intactas runners y fachadas;
    (3) actualizar `check_traceability.py` (patrones/allowlist) y esta
    documentación; (4) revalidar `pixi run check`, `pixi run test` (54 suites),
    `pixi run test-modes`, cross-compile IR y `bench_async`. Los tests
    `test_executor`, `test_async`, `test_executor_jitter` y `bench_async` son el
    contrato de regresión.

<a id="c13"></a>
## 13. Aceleración GPU con MAX 26.8 (`tux_framework_gpu`)

Todo el código dependiente de MAX (`max.gpu`, `max.gpu.host`, `libmax`) vive
en `src/tux_framework_gpu/`, que nunca importa `tux-framework`; el contrato común es
`GpuProvider` (`src/tux_framework_common/contracts/gpu_iface.mojo`). La organización,
interfaces y procedimientos de build de los tres modos están en
[MODULARIZACION-tux-framework.md](MODULARIZACION-tux-framework.md).

### 13.1. Sesión, estado persistente y degradación

```mojo
from facade import GpuSession, create_session, gpu_available

def main() raises:
    var gpu = create_session()      # GpuSession (implementa GpuProvider)
    if gpu.gpu_available():
        print("GPU MAX utilizable")
```

`runtime/state.mojo` (`GpuState`) guarda el `DeviceContext` y los kernels
precompilados (`generic_map_kernel[.float32, _op_mul]`, `reduce_partial_kernel`
y `reduce_final_kernel`) una sola vez; `runtime/session.mojo` (`GpuSession`) lo
posee y expone `offload_scale_f32`, `offload_reduce_f32`,
`offload_fuse_linear_f32` y `measure_gpu`. La reducción suma por bloque con
warp shuffles + memoria compartida y una segunda fase fija, sin atomics
(determinista).

En modo combinado la `GpuSession` se inyecta en la capa HAL:
`hal.discover_with_gpu(gpu, calibrate=True)` habilita los slots
`Tier.accelerator` y calibra con las mediciones del proveedor.

### 13.1.1. Tensores persistentes en dispositivo

`operators/buffer.mojo` define `DeviceTensor[dtype]` (RAII sobre
`DeviceBuffer[dtype]` de `max.gpu`):

```mojo
from facade import (
    create_session, alloc_device_tensor, copy_to_device, copy_from_device,
    map_f32_device, reduce_f32_device, synchronize_device,
)

var gpu = create_session()
var a = alloc_device_tensor[.float32](gpu, n)
var b = alloc_device_tensor[.float32](gpu, n)
copy_to_device(gpu, a, src.unsafe_ptr())
map_f32_device(gpu, a, b, 2.0)
map_f32_device(gpu, b, a, 0.5)
copy_from_device(gpu, a, dst.unsafe_ptr())
synchronize_device(gpu)
var total = reduce_f32_device(gpu, a)
```

`map_f32_device` no sincroniza (permite encadenar operaciones en VRAM/UMA);
`copy_to_device`/`copy_from_device` son asincrónicas y `synchronize_device`
espera a todo el stream. Si `cfg.realtime` está activo o el backend preferido
es CPU/software, las operaciones de dispositivo lanzan
`HalErrorKind.not_supported`.

### 13.2. Kernel GPU

Requisitos que el compilador de MAX impone (y que el código ya cumple):

- Los punteros a `DeviceBuffer` llegan al kernel como `MutPointer` (o
  `ImmPointer` si no se escriben).
- Los escalares deben ser tipos `DevicePassable`: usa `Int32`, `Uint32`,
  `Float32`, etc. (no `Int` ni `UInt`).
- Calcula el índice global con `thread_idx.x`, `block_idx.x` y `block_dim.x`.
- `enqueue_function` acepta `grid_dim`/`block_dim` como `Int` o tupla; evita
  construir `Dim(...)` manualmente.

```mojo
def _scale_kernel(
    src: MutPointer[Float32, MutUntrackedOrigin],
    dst: MutPointer[Float32, MutUntrackedOrigin],
    n: Int32,
    factor: Float32,
):
    var i = Int32(block_idx.x * block_dim.x + thread_idx.x)
    guard i < n else:
        return
    dst.unsafe_store(Int(i), src.unsafe_load(Int(i)) * factor)
```

Lanzamiento desde host:

```mojo
var h_src = ctx.enqueue_create_host_buffer[.float32](n)
var h_dst = ctx.enqueue_create_host_buffer[.float32](n)
ctx.synchronize()
for i in range(n):
    h_src[i] = src.unsafe_load(i)
var d_src = ctx.enqueue_create_buffer[.float32](n)
var d_dst = ctx.enqueue_create_buffer[.float32](n)
ctx.enqueue_copy(dst_buf=d_src, src_buf=h_src)
var compiled = ctx.compile_function[_scale_kernel]()
ctx.enqueue_function(
    compiled, d_src, d_dst, Int32(n), factor,
    grid_dim=ceildiv(n, 256), block_dim=256,
)
ctx.enqueue_copy(dst_buf=h_dst, src_buf=d_dst)
ctx.synchronize()
```

Los operadores generales (`operators/general.mojo`) exponen
`scale_on_state(state, src, dst, n, factor)`, `reduce_on_state`,
`fuse_linear_on_state`, `scale_f32_zero_copy(state, ...)`, las variantes sin
estado `scale_f32`/`reduce_f32`/`fuse_linear_f32`, `map_buffer`, `reduce_buffer`
y `synchronize`. La capa HAL consume el backend con `hal.scale_f32_gpu(gpu, ...)`,
`hal.reduce_f32_gpu(gpu, ...)` y `fuse_scale_bias_gpu(gpu, ...)`; sin proveedor,
`hal.scale_f32`/`hal.map_f32`/`hal.reduce_f32` usan CPU SIMD
(`backend/cpu_simd.mojo`). El umbral de offload es
`CostModel.break_even_elements()` (16 384 por defecto si el staging no compensa).

### 13.3. Inferencia

`src/tux_framework_gpu/inference/engine.mojo` envuelve la API C estable de MAX 26.8
(`libmax.so`, resuelta con `dlopen`) en Mojo puro y `facade` la re-exporta:

```mojo
from facade import engine_status, inference_available, load_model, infer
from contracts.tensor import Tensor

print(inference_available())            # Bool: motor MAX cargable
print(engine_status())                  # texto de diagnóstico
var model = load_model("modelo.mef")    # MaxModel (RAII)
var out = infer(model, inputs)          # List[Tensor]
```

- `inference_available()` indica si el motor puede usarse en este proceso
  (binario AOT con `libmax` localizable).
- `MaxModel` (propietario conjunto de contexto, modelo compilado y modelo
  inicializado) compila con el acelerador si existe (`allow_accelerator=True`) y
  degrada a CPU automáticamente; detecta cuantización (`QuantFormat.none`,
  `nvfp4`, `mxfp4`, `mxfp8`) por marcadores del artefacto.
- **Plataforma:** el JIT de Mojo (`mojo run`) registra opciones LLVM duplicadas
  con `libmax`; la inferencia requiere binarios AOT (`mojo build`). En JIT se
  lanza `HalErrorKind.not_supported`. Los binarios deben lanzarse con el
  entorno Pixi activo (`pixi run ...`) para localizar `libmax`.
- **Vida de las salidas:** `infer` devuelve vistas `Tensor` sobre la arena
  de salida del `MaxModel`; mantenga el modelo vivo hasta terminar de leerlas.
- `Tensor` es un descriptor copiable (dtype, forma fija de hasta 8 ejes,
  puntero, numel y nombre); no usa tipos de MAX en la fachada (ADR-09).

<a id="c14"></a>
## 14. Plugins y ABI C23

Un plugin es un directorio autocontenido:

```text
plugins/example/
├── plugin.toml          # manifiesto
├── targets.mojo         # constantes de destino
├── hooks.mojo           # implementación de PluginHooks
├── csrc/driver_shim.c   # vtable C23
└── CMakeLists.txt
```

### 14.1. Manifiesto

```toml
name=example-accelerator
abi_version=1
kind=accelerator
backend=opencl
wcet_ns=50000
library=tux_framework_example_driver
entry_symbol=tux_framework_example_vtable
```

`load_manifest(path)` (`src/tux_framework/plugin/loader.mojo`) valida
`abi_version == tux_framework_ABI_VERSION`, parsea `library` y `entry_symbol` y
convierte cualquier fallo en `HalErrorKind.plugin_load_failed`.

`resolve_library_path(library)` resuelve el nombre según `CompilationTarget`:
`lib<name>.so` en Linux y `lib<name>.dylib` en macOS, buscando en `build/lib/` y
`sdk/lib/`. Una ruta con `/` se usa explícitamente completando la extensión.

```mojo
from tux_framework.plugin.loader import load_manifest, resolve_library_path

def main() raises:
    var manifest = load_manifest("plugins/example/plugin.toml")
    print(manifest.name, manifest.abi_version, manifest.backend)
    print(manifest.library, manifest.entry_symbol)
    print(resolve_library_path(manifest.library))
```

### 14.2. Hooks y targets

`PluginHooks` declara tres métodos obligatorios:

```mojo
trait PluginHooks:
    def device_kind(self) -> DeviceKind: ...
    def backend(self) -> BackendId: ...
    def hooks_version(self) -> Int: ...
```

`plugins/example/hooks.mojo` implementa `ExampleHooks` y `make_hooks()`;
`src/tux_framework/plugin/hooks.mojo` provee `GenericHooks` y
`default_generic_hooks()`.

### 14.3. Driver C23

La cabecera canónica está en `sdk/include/tux_framework/tux_framework_abi.h`:

```c
#define tux_framework_ABI_VERSION 1u

typedef struct tux-frameworkDriverVTable {
    const char *name;
    uint32_t device_count;
    int (*probe)(tux-frameworkDriver **out);
    int (*context_create)(tux-frameworkDriver *d, uint32_t dev, void **ctx);
    /* ... queue_create, mem_alloc, mem_free, mem_copy, kernel_launch,
       event_create, event_sync, event_query, destroy ... */
} tux-frameworkDriverVTable;
```

El driver `plugins/example/csrc/driver_shim.c` la incluye y exporta
`tux_framework_example_vtable()`. Es funcional: `probe()` registra un dispositivo
lógico, `mem_alloc` reparte bloques alineados a 64 B desde una arena estática
de 64 KiB (sin `malloc`) y `kernel_launch` invoca el callback del host. Reglas
obligatorias:

- Compilar con `-std=c23 -Wall -Wextra -Werror -Wpedantic`.
- Prohibido `malloc`/`free` en las operaciones de la vtable.
- Devolver códigos de error, no abortar.
- Mantener `tux_framework_ABI_VERSION` sincronizada con
  `src/tux_framework/plugin/driver_abi.mojo` y `plugin.toml` (CI lo verifica).

### 14.4. Puente, carga dinámica y conformidad

```mojo
from tux_framework.backend.plugin_bridge import PluginBackend, PluginBridge

def main() raises:
    var bridge = PluginBridge.open("plugins/example/plugin.toml")
    print(bridge.is_ready(), bridge.manifest.backend)

    var backend = PluginBackend.load("plugins/example/plugin.toml")
    print(backend.is_loaded(), backend.is_healthy(), backend.device_count)
    print(backend.self_test())
```

`PluginBackend.load` abre la biblioteca con `OwnedDLHandle` (RAII), resuelve
`entry_symbol` y la vtable C, invoca `probe()` y ejecuta un KAT inicial de
memoria/copia/eventos. Los fallos estructurales lanzan
`HalErrorKind.plugin_load_failed`; si `probe()` no encuentra hardware o el KAT
falla, el backend queda con `healthy=False` y el runtime degrada a CPU. En
`__deinit__` se invoca `destroy()` y se libera el handle.

La suite de conformidad se ejecuta con:

```bash
pixi run mojo run -I src -I . tests/conformance/test_plugin_conformance.mojo
```

<a id="c15"></a>
## 15. Errores y degradación segura

`src/tux_framework_common/contracts/errors.mojo` define:

```mojo
enum HalErrorKind(Writable):
    case not_found
    case not_supported
    case out_of_memory
    case invalid_argument
    case device_fault
    case kat_failed
    case wcet_exceeded
    case timeout
    case plugin_load_failed

@fieldwise_init
struct HalError(Copyable, Writable):
    var kind: HalErrorKind
    var detail: String
    var device: Int32
```

Patrón de captura tipada:

```mojo
from tux_framework.api.hal import discover, scale_f32
from contracts.errors import HalError, HalErrorKind

def run() raises:
    var rt = discover()
    var src: List[Float32] = [1.0]
    var dst = List[Float32](length=1, fill=0.0)
    try:
        scale_f32(rt, src.unsafe_ptr(), dst.unsafe_ptr(), -1, 2.0)
    except HalError as error:
        if error.kind == HalErrorKind.invalid_argument:
            print("entrada inválida:", error)
        else:
            raise error^
```

Reglas de error:

- Valida argumentos en la frontera pública (por ejemplo `n < 0`).
- Usa `HalErrorKind.out_of_memory` para arena agotada.
- La degradación de backend nunca lanza desde el adaptador: devuelve `False`
  (GPU) y la fachada decide el siguiente tier.
- Al re-lanzar un error capturado usa `raise error^` (transferencia) o
  `.copy()`, porque `HalError` no es `ImplicitlyCopyable`.

<a id="c16"></a>
## 16. Programación multi-arquitectura y multi-SO

tux-framework aísla toda la variabilidad de plataforma en puntos únicos:

| Variabilidad | Se aísla en |
|---|---|
| Detección ISA/SIMD | `sys/cpuid.mojo`, `sys/devicetree.mojo` |
| Selección de código SIMD | `dispatch/specialization.mojo` |
| Backend CPU | `backend/cpu_simd.mojo` |
| Backend GPU (MAX) | `tux_framework_gpu/operators/general.mojo`, `runtime/state.mojo` |
| GPU nativa Mojo | `tux_framework/gpu/{hw,init,kernels,driver}.mojo` |
| Zero-copy/dma-buf/UMA | `memory/zerocopy.mojo` |
| SO | `core/runtime.mojo` (`OS.linux`/`OS.macos`) |

El código de usuario no contiene ramas de arquitectura:

```mojo
# Igual en x86_64, ARM64, RISC-V 64 o Apple Silicon
hal.scale_f32(rt, src.unsafe_ptr(), dst.unsafe_ptr(), n, 2.0)
```

Diferencias Linux/macOS ya resueltas por el framework:

- En macOS, `_discover_cpu()` configura `Vendor.apple`,
  `MicroArch.apple_m_series`, `BackendId.metal`, `UNIFIED_MEM` y línea de caché
  de 128 B.
- En Linux, se usa `/proc/cpuinfo` y Device Tree; `ZeroCopyInfo` detecta DMA-BUF.
- La rama `comptime if` elimina del binario final el código de plataformas no
  objetivo, reduciendo tamaño y WCET.

<a id="c17"></a>
## 17. Pruebas, KAT y validación continua

### 17.1. Estructura de pruebas

| Carpeta | Objetivo | Ejemplos |
|---|---|---|
| `tests/unit/` | Unidades por módulo | `test_domain.mojo`, `test_memory.mojo`, `test_async.mojo`, `test_crc_engine.mojo` |
| `tests/kat/` | Known Answer Tests | `test_crc_kat.mojo`, `test_crc_catalog_kat.mojo`, `test_dispatch_kat.mojo` |
| `tests/integration/` | Capas y fachada | `test_fallback.mojo`, `test_cross_backend.mojo` |
| `tests/constant_time/` | Independencia de datos/coste | `test_constant_time.mojo`, `test_crc_engine_ct.mojo` |
| `tests/conformance/` | Conformidad de plugins | `test_plugin_conformance.mojo` |
| `tests/arch/` | Sondas por arquitectura | `test_x86/arm/riscv/apple.mojo` |
| `tests/performance/` | Sobrecarga de la separación modular | `test_modular_overhead.mojo` |
| `tests/modes/` | Modos Mojo-only, MAX-only y combinado | `test_mojo_only`, `test_max_only`, `test_combined` |
| `tests/benchmark/` | Rendimiento | `bench_dispatch/simd/offload/crc.mojo` |
| `tests/fixtures/` | Datos de entrada | cpuinfo (incl. `cpuinfo_x86_sse42.txt`), compatible, toml inválido |

### 17.2. Escribir una suite con `TestSuite`

```mojo
from std.testing import TestSuite, assert_equal, assert_true

def test_algo() raises:
    assert_equal(2 + 2, 4)
    assert_true(true)

def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
```

Notas prácticas:

- Marca `raises` en las funciones de test: `assert_equal`/`assert_true` pueden
  lanzar.
- `__functions_in_module()` descubre automáticamente las funciones `test_*`.
- Para lanzar manualmente sin `assert_raises`:

```mojo
var raised = false
try:
    _ = funcion_que_falla()
except HalError:
    raised = true
assert_true(raised)
```

### 17.3. Tiempo constante

`tests/constant_time/test_constant_time.mojo` compara el coste de CRC-32C sobre
dos contenidos distintos (ceros y pseudoaleatorio). Criterio operativo:

- El **mínimo** y la **mediana** de lotes deben coincidir dentro del 1 %.
- El cuantil `p99` se imprime para entornos aislados. En un host compartido la
  planificación del SO puede introducir outliers de wall-clock; para aplicar el
  gate estricto `p99 - p50 < 1 %` ejecuta con afinidad de CPU (`taskset -c 0`) y
  prioridad en tiempo real.

### 17.4. Ejecución

```bash
# Todas las suites
./scripts/run-tests.sh

# Una suite concreta
pixi run mojo run -I src -I . tests/kat/test_crc_kat.mojo

# Compuertas de calidad
python3 tools/ci/check_no_malloc.py
python3 tools/ci/check_abi_versions.py
python3 tools/ci/check_traceability.py
python3 tools/ci/check_selective_compile.py
```

`check_no_malloc.py` prohíbe `malloc/calloc/realloc/free/aligned_alloc/posix_memalign`
en `src/`, `plugins/` y `sdk/include/`. `check_abi_versions.py` exige que
`driver_abi.mojo`, `tux_framework_abi.h` y cada `plugin.toml` compartan versión.
`check_traceability.py` valida rutas, imports y ausencia de sintaxis obsoleta.
`check_selective_compile.py` compila `examples/map_cpu.mojo` con `--emit llvm
-O3` y comprueba que el IR solo contiene los subsistemas realmente usados
(Mojo 1.3 elabora en programa completo: solo se emite el código alcanzable
desde `main`).

<a id="c18"></a>
## 18. Construcción, benchmarks y SDK

### 18.1. Scripts y tareas

| Tarea `pixi` | Script | Efecto |
|---|---|---|
| `pixi run test` | `scripts/run-tests.sh` | Ejecuta las 54 suites Mojo (la de inferencia se compila AOT y la de telemetría con `-Dtux_framework_TELEMETRY=true`) |
| `pixi run build` | `scripts/build-release.sh` | `mojo build` de ejemplos + `.so` C23 |
| `pixi run sdk` | `scripts/package-sdk.sh` | Genera `package.json`, CMake, README y copia `.so` en `sdk/` |
| `pixi run bench` | `tools/bench/run_matrix.py` | Ejecuta la matriz de benchmarks |
| `pixi run check` | `tools/ci/*.py` | Compuertas de calidad (incluye compilación selectiva con `-O3`) |

Todos los `mojo build`/`mojo run` de estos scripts y del runner de benchmarks
usan `-O3` explícito (nivel 3, el máximo de Mojo 1.3). Mojo elabora en modo
programa completo y solo emite a IR/código el código alcanzable desde `main`;
`tools/ci/check_selective_compile.py` verifica ese invariante.

### 18.2. Benchmarks

```bash
pixi run mojo run -I src tests/benchmark/bench_dispatch.mojo
pixi run mojo run -I src tests/benchmark/bench_simd.mojo
pixi run mojo run -I src tests/benchmark/bench_offload.mojo
pixi run mojo run -I src -I . tests/benchmark/bench_crc.mojo
```

Resultados de referencia en el host de desarrollo (AMD Ryzen 7 4800H + GPU
CUDA vía MAX):

| Benchmark | Medición |
|---|---|
| `bench_dispatch` | ~8 ns/op en `DispatchTable.resolve` (presupuesto ≤ 5 µs) |
| `bench_simd` | KSC ~2,9× frente a escalar (63,8 vs 21,9 GB/s) |
| `bench_offload` | staging GPU ~5,4 ms vs CPU ~0,6 ms para 1M Float32 |
| `bench_crc` | hardware ~7–23 GB/s, slicing-by-16 ~2,05–2,09 GB/s, bitwise ~0,06 GB/s; 3–11× hardware/software; familias CRC CLMUL hasta 7,4 GB/s y 127× software; tablas de ciclos en `MANUAL-FUNCIONALIDADES-tux-framework.md` §22.62 y §22.64 |

Interpretación: el modelo de coste devuelve el umbral conservador `16384`
cuando el enlace de staging no compensa; la escalera de fallback y `resolve`
garantizan corrección aunque el offload no sea rentable.

### 18.3. SDK distribuible

`scripts/package-sdk.sh` verifica que `build/lib` tenga artefactos, extrae
`VERSION` de `src/tux_framework/__init__.mojo` y la ABI de
`src/tux_framework/plugin/driver_abi.mojo`, escribe `sdk/package.json`,
`sdk/share/cmake/tux-frameworkConfig.cmake` y `sdk/README.md`, y rechaza fuentes bajo
`sdk/`. La cabecera `sdk/include/tux_framework/tux_framework_abi.h` es la única fuente de la
ABI C y la comparten plugin y SDK.

<a id="c19"></a>
## 19. Depuración y problemas frecuentes

### 19.1. Diagnóstico del runtime

```mojo
from tux_framework.api.hal import diagnose, discover
var rt = discover()
print(diagnose(rt))
```

Revisa `os`, número de dispositivos, `kind`, `backend`, `simd_bytes` y
`caps` (hex). Si un acelerador no aparece, comprueba los nodos que sondea
`_probe_accelerators()` (`/dev/nvidia0`, `/dev/kfd`, `/dev/dri/renderD128`,
`/dev/davinci0`, `/sys/class/fpga*`, `/dev/fastrpc-*`).

### 19.2. Errores frecuentes de Mojo 1.3 y su solución

| Error del compilador | Causa | Solución aplicada en tux-framework |
|---|---|---|
| `cannot be implicitly copied, it does not conform to 'ImplicitlyCopyable'` | Pasar por valor un struct con `String`/`Array` | Transferir con `^` o usar `.copy()` |
| `cannot materialize comptime value of type 'Array[...]'` | Iterar un `comptime` `Array` en runtime | Recorrer con `comptime for` (`DT_RULES`) |
| `register passible value 'dst' can not be captured by 'mut'` | Closure sobre punteros | Capturar como `imm` |
| `unqualified access to struct parameter 'T'` | Campo/método de struct parametrizado | Usar `Self.T` |
| `trait method with a return type must not use 'pass'` | Método requerido de trait | Usar `...` como cuerpo |
| `cannot call function that may raise in a context that cannot raise` | `Int(String)`, `assert_*`, APIs `raises` | Marcar `raises` o `try/except` |
| `unexpected token in expression` en `var ref = ...` | `ref` es palabra reservada | Renombrar variable (`expected`) |
| `constraint failed: Int and UInt do not conform to DevicePassable` | Argumento escalar de kernel GPU | Usar `Int32`/`Uint32`/`Float32` |
| `List has no attribute 'sort'` | API no disponible | Ordenación manual o `Array` fijo |

### 19.3. Depuración con el toolchain

```bash
# Sesión interactiva con LLDB (VS Code o terminal)
pixi run mojo debug -I src examples/map_cpu.mojo

# Desambiguar símbolos mangleados
pixi run mojo demangle _ZN...

# Diagnóstico de compilación
pixi run mojo build --elaboration-stats -I src examples/map_cpu.mojo
```

<a id="c20"></a>
## 20. Guía de estilo y contribución

### 20.1. Convenciones de nombres (Anexo B)

| Elemento | Convención | Ejemplo |
|---|---|---|
| Tipos | `PascalCase` | `DeviceDescriptor` |
| Casos de `enum` | `snake_case` | `.x86_64`, `.managed` |
| Traits | `PascalCase` sin prefijo | `Allocator`, `PluginHooks` |
| Funciones públicas | `snake_case` | `discover()`, `enqueue_function()` |
| Constantes de capacidad | `MAYÚSCULAS` | `CapabilitySet.AVX512` |
| Archivos Mojo | `snake_case.mojo` | `dispatch_table.mojo` |
| Carpetas | `snake_case` | `tests/constant_time/` |
| Símbolos C de ABI | prefijo `tux_framework_`/`tux-framework` | `tux-frameworkDriverVTable` |

### 20.2. Reglas de código

- Español en comentarios, docstrings y mensajes de diagnóstico.
- Sin `fn`, `UnsafePointer`, `@always_inline`, `@noinline`, `@parameter`,
  `__del__` ni `InlineArray` (la compuerta CI los rechaza).
- Usa `def`, `var`, `comptime`, `match`, `guard`, `@fieldwise_init`,
  `@inline(.always/.never)`.
- Toda función que use `Int(String)`, `Path.read_text`, `assert_*` o APIs de
  `<HalError>` debe declarar `raises` o capturar.
- No añadas abstracciones para un solo uso; mantén la solución mínima.
- No toques código ajeno en el mismo cambio (cambios quirúrgicos).
- Los imports van al inicio y solo de módulos `std.*`, `max.*` o `tux-framework.*`.
- Si añades un símbolo público, re-exporta en `src/tux_framework/__init__.mojo` solo
  cuando corresponda a la fachada; las capas internas se importan por ruta.

### 20.3. Lista de verificación antes de integrar

1. `pixi run check` en verde (malloc, ABI, trazabilidad).
2. `pixi run test` en verde (todas las suites).
3. `pixi run build` y `pixi run sdk` sin errores si afectas a C/ABI.
4. `mojo format` aplicado a los `.mojo` tocados.
5. Documentación actualizada: especificación (§), manual y guía de la clase
   afectada.
6. KAT nuevo si añades operación o backend; comparativa con referencia CPU si
   añades acelerador.

<a id="c21"></a>
## 21. Recetario (cookbook)

### 21.1. Añadir una operación

1. Añade el caso en `OpId` (`dispatch/table.mojo`).
2. Implementa referencia escalar y ruta SIMD en `backend/cpu_simd.mojo`.
3. Añade la especialización KSC en `dispatch/specialization.mojo` si aplica.
4. Registra el slot CPU en `_build_table()` (`core/runtime.mojo`).
5. Si hay acelerador, añade el slot con `threshold` del `CostModel`.
6. Expón la función en `api/hal.mojo` y, si es Tier 0, en `__init__.mojo`.
7. Añade KAT en `tests/kat/` e integración en `tests/integration/`.

### 21.2. Añadir un backend de acelerador

1. Implementa un adaptador en `backend/<nombre>.mojo` que devuelva `Bool` y
   degrade sin lanzar, o un plugin en `plugins/<nombre>/`.
2. Detecta el dispositivo en `_probe_accelerators()` y crea su
   `DeviceDescriptor` (`DeviceKind`, `Vendor`, `BackendId`, `CapabilitySet`).
3. Añade el slot correspondiente en `_build_table()`.
4. Crea una prueba cruzada contra CPU en `tests/integration/test_cross_backend.mojo`
   (condicional a la disponibilidad).
5. Documenta la detección en `docs/guides/accelerators.md`.

### 21.3. Añadir una arquitectura o SoC

1. Amplía enums si hace falta.
2. Añade regla en `DT_RULES` o rama en `probe_*`.
3. Añade `comptime if` en `_discover_cpu()`.
4. Crea fixture y prueba en `tests/arch/`.
5. Actualiza `docs/guides/multiarch.md`.

### 21.4. Añadir un plugin

1. Copia `plugins/example/` a `plugins/<nombre>/`.
2. Cambia `plugin.toml` (nombre, backend, kind, WCET, `library`, `entry_symbol`)
   y mantén `abi_version=1`.
3. Ajusta `targets.mojo` y `hooks.mojo`.
4. Implementa la vtable en `csrc/driver_shim.c` incluyendo
   `"tux_framework/tux_framework_abi.h"`.
5. Compila con CMake y verifica conformidad en
   `tests/conformance/test_plugin_conformance.mojo`.
6. Ejecuta `tools/ci/check_abi_versions.py`.

### 21.5. Usar arena en un camino de control

```mojo
from contracts.domain import MemorySpace
from memory.arena import ArenaAllocator

def proceso(entrada: Int) raises:
    var arena = ArenaAllocator(capacity=8192, alignment=64)
    var scratch = arena.allocate_buffer[DType.float32, MemorySpace.host](len=entrada)
    scratch.fill(0.0)
    print("capacidad usada:", arena.used_bytes())
```

La arena se destruye al salir de `proceso` y libera su `Allocation` interna; no
hay `malloc` en la función.

<a id="apendices"></a>
## 22. Apéndices

### Apéndice A — Mapa de módulos

| Módulo | Responsabilidad |
|---|---|
| `tux_framework_common/contracts/domain.mojo` | Enums de dominio y `MemorySpaceMask` |
| `tux_framework_common/contracts/errors.mojo` | `HalError`, `HalErrorKind` (`Writable`) |
| `tux_framework_common/contracts/capabilities.mojo` | `CapabilitySet`, `DeviceDescriptor`, `DeviceGraph` |
| `tux_framework_common/contracts/gpu_iface.mojo` | `GpuMeasure`, `GpuCalibrator`, `GpuBackend`, `GpuProvider` |
| `tux_framework_common/integrity/fec/*.mojo` | `gf8_mul/inv/muladd/muladd_vec` y `rs_encode/rs_decode/rs_verify` (GF 0x11D, modos `FEC_MODE_*`; CRC nativo en `tux_framework/crc`) |
| `core/runtime.mojo` | `Runtime.discover(calibrate)/refresh/diagnose`, `_build_table` |
| `core/telemetry.mojo` | `ENABLE_TELEMETRY`, `Telemetry`, `TelemetrySnapshot`, `begin_cycles`/`elapsed_cycles` |
| `sys/fs.mojo` | `path_exists`, `read_text_or_empty` |
| `sys/cpuid.mojo` | Sonda x86_64: `CPUID` nativo (`inlined_assembly`) con respaldo `/proc/cpuinfo` |
| `sys/topology.mojo` | `Topology.probe()`: cachés L1/L2/L3, memoria, NUMA, P/E y VRAM |
| `sys/hwcaps.mojo` | Capacidades extendidas y sondas nativas (`getauxval`, `riscv_hwprobe`, `sysctl`) |
| `sys/devicetree.mojo` | `DT_RULES`, `probe_arm/riscv/loongarch` |
| `tux_framework_common/memory/buffer.mojo` | `Buffer[dtype, space]` |
| `tux_framework_common/memory/arena.mojo` | `trait Allocator`, `ArenaAllocator` |
| `tux_framework_common/contracts/placement.mojo` | `PlacementPolicy`, `choose_policy` |
| `memory/zerocopy.mojo` | `ZeroCopyInfo`, `ZeroCopyKind`, `DmaBufAllocator`, `UnifiedAppleAllocator` |
| `memory/pool.mojo` | `BufferPool` (`acquire`/`release`, `prefault`), `MAX_POOL_SLOTS`, `POOL_ALIGN` (slots fijos, pila intrusiva) |
| `exec/event.mojo` | `Event` |
| `exec/task.mojo` | `Task[T]` |
| `exec/stream.mojo` | `Stream` (`enqueue_graph`, `submit_graph`, `cancel`) |
| `exec/graph.mojo` | `CommandNode`, `CommandGraph` (`MAX_GRAPH_NODES=32`, `record`, `prepare`, `replay`, `cancel`) |
| `dispatch/table.mojo` | `OpId`, `Tier`, `DispatchSlot`, `DispatchTable` |
| `dispatch/cost.mojo` | `CostModel`, `measure_empirical[GpuCalibrator]`, `break_even_elements` |
| `dispatch/specialization.mojo` | KSC: `scale_impl`, `scale_f32_dispatch` |
| `dispatch/fusion.mojo` | `fuse_map2`, `fuse_scale_bias`, `fuse_scale_bias_gpu`, operaciones `op_*` |
| `dispatch/registry.mojo` | `KernelRegistry`, `KernelSpec` |
| `backend/cpu_simd.mojo` | `scale_f32`, `scale_f32_scalar`, `sum_f32`, `crc32c` |
| `crc/params.mojo` | `CrcParams`, `width_mask` |
| `crc/engine.mojo` | `crc_compute`, `crc_compute_table`, `crc_compute_auto`, `crc_validate_params`, `crc_compute_checked`, `is_crc32c_reflected`, `is_crc32_ieee_reflected`, `reflected_init32`, `reflect_byte`, `reflect_bits`, `crc32_combine` |
| `ipc/shm_channel.mojo` | `ShmChannel`, `ShmHeader`, `ShmRingCtrl`, `ShmSlot`, `ShmSlotMeta`, `ShmTicket`, `shm_header_new`, `SHM_ABI_VERSION`/`SHM_MAGIC`/`SHM_*_BYTES` |
| `ipc/uds_client.mojo` | `UdsClient`, `build_sockaddr_un`, `connect_unix`, `recv_fd`, `map_shm_fd`, `DEFAULT_UDS_PATH` |
| `ipc/uds_server.mojo` | `PeerCred`, `build_listen_socket`, `accept_client`, `get_peer_credentials`, `set_nonblock_cloexec`, `close_fd`, `unlink_path`, `poll_entries_fill`, `poll_entries_revents`, `poll_wait`, `write_all`, `POLLIN`/`POLLOUT`/`POLLERR`/`POLLHUP`/`POLLNVAL`, `DEFAULT_LISTEN_BACKLOG`, `DEFAULT_SOCKET_MODE` |
| `ipc/shm_page.mojo` | `ShmPage` (`create`, `open_reader`, `ok`, `base`, `close`), `SHM_DEFAULT_MODE` |
| `ipc/corert.mojo` | `CORERT_PROTO_MAGIC`, `CORERT_PROTO_VERSION`, `CORERT_MSG_BYTES`, `CORERT_MAX_CPUS`, `CorertMsg`, `CorertCmd`, `CorertProfile`, `CorertState`, `CorertCoreState`, `CorertError`, `CorertCoreTopology`, `CorertClient`, `corert_msg_init`, `corert_msg_valid`, `corert_msg_set_text`, `corert_msg_encode`, `corert_msg_decode`, `corert_msg_send`, `corert_ok_response`, `corert_error_response`, `corert_response_init`, `corert_cmd_from_code`, `corert_text_from_msg`, `corert_set_text_from_app_name`, `corert_set_text_from_detail`, `corert_set_app_name_from_string`, `corert_app_name_to_string`, `corert_detail_to_string`, `corert_profile_name`, `corert_state_name`, `corert_core_state_name`, `corert_parse_core_topology`, `corert_socket_path`, `corert_available`, `corert_strerror` |
| `wire/pdu_codec.mojo` | `write_u16/32/64_le`, `read_u16/32/64_le`, `crc32_ieee_two_segments` |
| `net/raw_l2.mojo` | `RawL2Socket` (`open`/`close`/`send`/`send_at`/`recv`; `bpf_buf` `List[UInt8]` perezoso solo macOS → 64 B en Linux), `RawL2Backend`, `bpf_next_record`, `interface_mac`, `link_bps`, `raw_l2_available`, `RAW_L2_MAX_FRAME`/`RAW_L2_BPF_BUFSIZE` |
| `storage/resilience.mojo` | `record_crc`, `WalWriter`, `wal_replay_count`, `golden_save`, `golden_load`, `golden_crc`, `WAL_HDR_BYTES`, `GOLDEN_TRAILER_BYTES` |
| `rt/fastclock.mojo` | `read_tsc`, `TscClock`, `LatencyHistogram`, `Watchdog`, `heartbeat_expired`, `mlock_all`, `affinity_cpu_mask`, `affinity_mask_for_cpus`, `pin_to_cpu`, `pin_to_cpus` |
| `rt/sched.mojo` | `CpuList`, `parse_cpu_list`, `MAX_CPU_IDS`, `online_cpus`, `isolated_cpus`, `cpu_is_isolated`, `set_fifo_current` |
| `rt/corert.mojo` | `CorertSession` (`acquire`, `bind_rt`, `session`, `state`, `active`, `attempted`, `close`) |
| `rt/policy.mojo` | `RtSupport`, `RtMode`, `RtClass`, `KernelRtInfo`, `parse_kernel_rt`, `detect_kernel_rt`, `CorePlan`, `plan_cores`, `rt_priority`, `requires_dedicated_core`, `select_cpu`, `effective_mode`, `RtBinding`, `bind_current`, `bind_rt` |
| `rt/tdma.mojo` | `TokenBucket` (`create`, `create_by_rate`, `refill`, `try_consume`, `available`, `occupancy_percent`, `reset`), `TdmaCycle` (`set_windows`, `phase_ns`, `window_at`, `window_remaining_ns`), `MAX_TDMA_WINDOWS` |
| `exec/queue.mojo` | `MpmcQueue`, `SeqLock`, `SnapshotAB`, `SNAPSHOT_HDR_BYTES` |
| `exec/reactor.mojo` | `Reactor`, `ReactorKind`, `read_hw_cycles`, `cpu_relax`, `SPIN_BUDGET_CYCLES`, `PARK_SLICE_NS` |
| `exec/executor.mojo` | `Executor`, `HalExecutor`, `TaskRingBuffer`, `TaskSlot`, `TaskState`, `TaskPriority`, `TaskKind`, `TaskResult`, `first_set_bit`, `popcount64`, `replay_graph_exec`, `MAX_INFLIGHT_TASKS`, `SLOT_ALIGN`, `TASK_RING_BYTES` |
| `exec/coro_ops.mojo` | `AwaitOutcome`, `await_event_deterministic`, `await_join_array`, `await_race_array`, `event_word`, `event_words`, `run_await_event`, `run_await_join`, `run_await_race`, `await_event`, `await_join`, `await_race` |
| `sys/power.mojo` | `KernelInfo`, `parse_kernel_version`, `kernel_probe`, `kernel_supported`, `cpu_governor`, `set_cpu_governor`, `turbo_disabled`, `rt_runtime_us`, `irq_lines` |
| `sys/tuning.mojo` | `TuneOutcome`, `TuningState` (`apply_cpuset`, `apply_irq_affinity`, `apply_governor`, `apply_cstates`, `apply_thp`, `apply_rt_throttling`, `apply_workqueue_cpumask`, `restore_*`/`restore_all`), `write_sysfs`, `parse_cpumask_hex`, `format_cpumask_hex`, `format_cpumask_list`, `parse_thp_policy`, `online_cpu_ids`, `cgroup_v2_available`, `cgroup_writable`, `smt_siblings`, `irq_affinity_cpus`, `cmdline_isolated_cpus`, `housekeeping_cpus`, `TUNE_MAX_CPUS`, `TUNE_MAX_IRQS` |
| `sys/signals.mojo` | `StopWatcher` (`create`, `pending`, `last_signal`, `close`), `install_sigpipe_ignore`, `SIGNAL_SIGINT`, `SIGNAL_SIGTERM`, `SIGNAL_SIGPIPE`, `SIGNAL_PIPE_WRITE_FD` |
| `sys/log.mojo` | `Logger` (`from_verbose`, `would_emit`, `emit`, `debug`, `info`, `warn`, `error`) |
| `sys/datapath.mojo` | `simd_hash` |
| `crc/software.mojo` | `crc32c_slicing8`, `crc32_ieee_slicing8`, `load64_le`, `CRC32C_SLICING16`, `CRC32_IEEE_SLICING16` |
| `crc/hw.mojo` | `CrcPath`, `CrcPlan`, `crc32c_hardware`, `crc_compute_plan`, `crc_compute_plan_checked`, `crc_compute_alg_plan`, `crc_compute_named_plan`, `crc_hardware_available` |
| `crc/clmul.mojo` | `clmul_available_compiled`, `clmul_supported_params`, `crc_compute_clmul`, `crc_compute_clmul_alg` |
| `crc/catalog.mojo` | `CrcAlgorithm`, `CRC_COUNT`, `all_crc_algorithms`, `crc_name`, `crc_params`, `crc_clmul_constants`, `crc_fold_constants`, `crc_k64`, `crc_winit`, `crc_find`, `crc_compute_alg`, `crc_compute_alg_table`, `crc_compute_named` |
| `tux_framework_gpu/runtime/{state,session,calibrate}.mojo` | `GpuState`, `GpuSession` (implementa `GpuProvider`), `measure_gpu_empirical` |
| `tux_framework_gpu/kernels/{generic,arch/*}.mojo` | Kernels MAX genéricos y perfiles NVIDIA/AMD/Apple |
| `tux_framework_gpu/operators/{general,plan,buffer}.mojo` | `scale_f32`, `reduce_f32`, `fuse_linear_f32`, `DeviceTensor`, `LaunchPlan` |
| `tux_framework_common/contracts/tensor.mojo` | `Tensor`, `TensorDType`, `QuantFormat`, `MAX_TENSOR_RANK`, `MAX_MODEL_OUTPUTS` |
| `tux_framework_gpu/inference/engine.mojo` | `MaxModel`, `load_model`, `inference_available`, `engine_status`, `detect_quantization` |
| `tux_framework_gpu/facade/{api,__init__}.mojo` | API pública del componente: sesión, tensores, operadores, inferencia |
| `backend/plugin_bridge.mojo` | `PluginBridge`, `PluginBackend` |
| `plugin/driver_abi.mojo` | `tux_framework_ABI_VERSION`, `PluginManifest`, `PluginInfo` |
| `plugin/hooks.mojo` | `PluginHooks`, `GenericHooks` |
| `plugin/loader.mojo` | `load_manifest`, `resolve_library_path` |
| `api/hal.mojo` | `Config`, `discover(calibrate)`, `diagnose`, `scale_f32`, `reduce_f32`, `crc`, `crc32c`, `stats`, `telemetry_enabled`, `calibrate` |

### Apéndice B — Chuleta de comandos

```bash
# Ejecutar un test o ejemplo (modo combinado)
pixi run mojo run -I src/tux_framework_common -I src/tux_framework_gpu -I src -I . <fichero.mojo>

# Modo Mojo-only / MAX-only
pixi run mojo run -I src/tux_framework_common -I src <fichero.mojo>
pixi run mojo run -I src/tux_framework_common -I src/tux_framework_gpu <fichero.mojo>

# Formatear y documentar
pixi run mojo format src/tux_framework src/tux_framework_common src/tux_framework_gpu
pixi run mojo doc -o api.json src/tux_framework

# Construir y empaquetar
./scripts/build-release.sh
./scripts/package-sdk.sh

# Calidad
./scripts/run-tests.sh
python3 tools/ci/check_no_malloc.py
python3 tools/ci/check_abi_versions.py
python3 tools/ci/check_traceability.py
python3 tools/bench/run_matrix.py

# Driver C del plugin
cc -std=c23 -Wall -Wextra -Werror -Wpedantic -I sdk/include \
   -shared -fPIC plugins/example/csrc/driver_shim.c \
   -o build/lib/libtux_framework_example_driver.so
```

### Apéndice C — Glosario

- **KSC (Kernel Specialization Cache)**: especialización en compilación por
  ancho SIMD mediante `comptime match` y `@inline(policy)`.
- **Tabla congelada**: `DispatchTable` que rechaza ser usada antes de
  `freeze()` y no cambia durante la ejecución.
- **Tier**: nivel de ejecución (`software`, `cpu_simd`, `accelerator`).
- **Cost model**: estimación analítica del umbral de rentabilidad del offload.
- **Staging**: copia host↔device mediante buffers intermedios.
- **Zero-copy**: uso de DMA-BUF o memoria unificada para evitar copias.
- **WCET**: tiempo de ejecución en el peor caso (*worst-case execution time*).
- **ABI de plugin**: contrato C (`tux-frameworkDriverVTable`) con versión
  `tux_framework_ABI_VERSION`.
- **ABI SHM**: layout binario versionado del canal de memoria compartida
  (`SHM_ABI_VERSION = 0x000230`, header 64 B + ring ctrl 128 B + slot 1600 B).
- **FEC**: corrección de errores hacia delante (Reed-Solomon sobre GF(2⁸)
  `0x11D`, modos `FEC_MODE_OFF/LIGHT/ROBUST`).
- **TSC**: *Time Stamp Counter*; `TscClock` lo convierte a nanosegundos en
  punto fijo Q32.32 sin coma flotante.
- **Tiempo real duro/blando**: `RtMode.hard` (Linux `PREEMPT_RT` + núcleos RT +
  `SCHED_FIFO` + afinidad + `mlockall`) y `RtMode.soft` (Linux estándar o
  macOS con QoS, degradación segura y monitorización de latencias).
- **Housekeeping**: núcleos reservados para tareas generales, IRQ y red; el
  resto quedan en `CorePlan.rt_cpus` para tiempo real.

### Apéndice D — Trazabilidad con la especificación

| Sección de este manual | Sección de la especificación |
|---|---|
| 4–5 | §5 Arquitectura, §7.1 Tier 0 |
| 6–7 | §6 Modelo de capacidades, §8 Detección |
| 8 | §7.1 Configuración, §10.3 Políticas |
| 9 | §10 Memoria heterogénea |
| 10 | §11 Modelo asíncrono |
| 11–12 | §9 Dispatch y KSC, §7.9 Innovaciones |
| 13 | §7.7 MAX 26.8, §12.6 Aceleradores GPU/NPU |
| 14 | §12 Plugins y ABI C |
| 15 | §7.4 Modelo de errores |
| 16 | §8.5–8.6 Multi-arquitectura y multi-SO |
| 17 | §13.4 Validación, Anexo C |
| 18 | §16 Plan de fases, §18 ADR |
| 19–21 | §20 Anexos A–D |

---

---

## Componente `tux_framework_db` (DBBridge): uso y desarrollo

- **Include y dependencias:** compilar con `-O3 -I src/tux_framework_common -I src
  -I .`; importar `from tux_framework_db import connect, EngineConfig, Params,
  QueryOptions, RetryPolicy, Pool, PoolConfig, Lease, PoolRef, DbMetrics,
  DbRtProfile, redact_dsn, redact_secrets`. Los clientes usan `dlopen` vía
  `tux_framework.sys.dynlib`; si falta la biblioteca el error es
  `DbErrorKind.unsupported`/`connection` con `HalError` en la sonda.
- **Conexión y consultas:** `connect(EngineConfig.for_sqlite(":memory:"))`,
  `connect(Backend.postgres, dsn)`, `connect("mysql://...")`; `execute`,
  `query`, `insert`, `update`, `delete`, `select`, transacciones RAII
  (`begin`/`begin_with`, `savepoint`, `rollback_to`, `release`), metadatos
  (`tables`, `table_columns`). `QueryOptions(max_rows, timeout_ms)` aplica
  timeout determinista (hilo temporizador con `Event`+`Reactor.wait_flag` y
  cancelación nativa); `RetryPolicy(max_attempts, base_delay_ns, max_delay_ns,
  retry_connection)` reintenta `timeout`/`deadlock` (y `connection` si se
  habilita) con backoff acotado; `retry_connection` sobre escrituras debe
  habilitarse de forma consciente.
- **Pool thread-safe:** `Pool(EngineConfig, PoolConfig(max_size,
  validate_on_acquire, acquire_timeout_ms))`, `pool.lease()` con `with`,
  `pool.ref()` para hilos (`PoolRef`), `pool.acquire()`/`release()`,
  `pool.stats()`, `pool.acquire_metrics()`, `pool.close()`. Descarta
  conexiones muertas y reconecta en la siguiente adquisición.
- **Observabilidad y RT:** `db.enable_metrics(True)` + `metrics()`
  (`DbMetrics`/`LatencyHistogram`), `pool.acquire_metrics()`;
  `DbRtProfile.apply(cls, requested, tune)` aplica `rt/policy` +
  `sys/tuning` con `restore()`. `Logger` del pool usa `would_emit()` y no
  registra SQL ni credenciales.
- **Secretos:** `redact_dsn`/`redact_secrets` en mensajes y logs; los errores
  nativos se redactan en los adaptadores; la contraseña de MariaDB se borra
  con `secure_zero` tras `mysql_real_connect`.
- **Pruebas y benchmarks:** `./scripts/run-tests-db.sh {sqlite|mysql|postgres|all}`
  (PostgreSQL exige `DBBRIDGE_TEST_PG_DSN`), `pixi run bench-db`. Las suites
  live no se ejecutan en `pixi run test` salvo `TUX_FRAMEWORK_DB_LIVE=1`.
- **Compuerta documental:** `pixi run doc-gate` (`tools/ci/check_docs.py`).

---

> **Documento vivo.** Mantén este manual sincronizado con `src/tux_framework/` y con la
> [especificación técnica](ESPECIFICACION-FRAMEWORK-TUX-HETEROGENEO.md). Toda
> nueva API pública o módulo debe reflejarse aquí en el mismo cambio.
