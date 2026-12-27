# tux-framework — capa de abstracción de hardware heterogéneo

Framework en **Mojo 1.3 + MAX 26.8** para programar de forma transparente sobre
x86_64, ARM64 (Linux y Apple Silicon), RISC-V 64 y LoongArch64, con soporte
uniforme de GPU, NPU, FPGA, DSP y aceleradores vectoriales.

## Documentación

- [Especificación técnica](docs/ESPECIFICACION-FRAMEWORK-TUX-HETEROGENEO.md)
- [Manual de funcionalidades](docs/MANUAL-FUNCIONALIDADES-tux-framework.md)
- [Manual de desarrollo](docs/MANUAL-DESARROLLO-tux-framework.md)
- [Modularización: Mojo nativo, MAX y núcleo compartido](docs/MODULARIZACION-tux-framework.md)
- [Guía multi-arquitectura](docs/guides/multiarch.md)
- [Guía de aceleradores](docs/guides/accelerators.md)
- [Guía de plugins](docs/guides/plugins.md)
- [Guía criptográfica AES/VAES/SHA/CSPRNG](docs/guides/crypto.md)
- [Informe de rendimiento criptográfico](docs/CRYPTO-PERFORMANCE-REPORT.md)

## Inicio rápido

```bash
# Herramientas de calidad (sin asignación dinámica, ABI, trazabilidad y compilación selectiva con -O3)
pixi run check

# Ejecuta todas las suites (unit, kat, integration, constant_time, conformance, arch, performance)
pixi run test

# Valida los 3 modos de uso (Mojo-only, MAX-only, combinado) y su aislamiento
pixi run test-modes

# Compila ejemplos y el driver C23 de ejemplo
pixi run build

# Empaqueta el SDK distribuible en sdk/ (tras build)
pixi run sdk

# Benchmarks de dispatch, SIMD, offload, CRC y criptografía
pixi run bench
```

## Política de compilación selectiva y optimización

Mojo 1.3 elabora en modo **programa completo**: al compilar un consumidor, solo
las funciones alcanzables desde `main` se traducen a IR y código máquina
(aunque el paquete raíz `tux_framework/__init__.mojo` re-exporte toda la API) y las
tablas `comptime` de módulos no usados no se materializan. No hace falta
excluir archivos ni módulos manualmente.

- **Optimización nivel 3 explícita (`-O3`):** `scripts/build-release.sh`,
  `scripts/run-tests.sh`, `scripts/run-modes.sh` y `tools/bench/run_matrix.py`
  compilan con `-O3` (nivel máximo de Mojo 1.3; también es el valor por defecto
  de `mojo build`/`mojo run`, pero se fija de forma explícita para no depender
  del default).
- **Verificación automática:** `tools/ci/check_selective_compile.py` (incluida
  en `pixi run check`) compila `examples/map_cpu.mojo` con `--emit llvm -O3` y
  comprueba que los símbolos usados (`discover`, `diagnose`, `scale_f32`,
  `reduce_f32`) están en el IR y que no aparecen símbolos de subsistemas no
  referenciados (cripto, CRC, IPC, wire, planificador asíncrono, GPU nativa,
  política RT, FEC, plugins, UDS).
- **Consumo:** importa los submódulos concretos (`import tux_framework.api.hal as hal`,
  `from tux_framework.crc.engine import ...`) en lugar de depender de re-exportaciones
  globales; el codegen sigue siendo selectivo en ambos casos.

## Rendimiento medido

Mediciones de una ejecución representativa en **AMD Ryzen 7 4800H (Zen 2,
AES-NI/PCLMUL/AVX2/SHA-NI, Linux x86_64, Mojo 1.3.0)**, host compartido
(la frecuencia efectiva y el ruido de planificación varían). Los ciclos son
TSC (`llvm.readcyclecounter`); throughput en GB/s decimales (`1 GB/s = 10⁹ B/s`)
y potencias de 1024 para KiB. Metodología completa en
[CRYPTO-PERFORMANCE-REPORT.md](docs/CRYPTO-PERFORMANCE-REPORT.md) y en las
secciones §22.62 y §22.64 del [manual de funcionalidades](docs/MANUAL-FUNCIONALIDADES-tux-framework.md).

### 1. Dispatch, memoria, SIMD y offload

| Funcionalidad | Escenario | Métrica | Valor | Comparación / presupuesto |
|---|---|---|---|---|
| `DispatchTable.resolve` | resolución de operación | ns/op | ~8 ns | ~0,16 % del presupuesto WCET (≤ 5 µs = 5 000 ns) |
| `Buffer.copy_from` | 2¹⁸ Float32 | B/ciclo TSC | SIMD 10,9 vs escalar 3,8 | 2,9× el escalar (~+187 %) |
| `Buffer.fill` | 2¹⁸ Float32 | B/ciclo TSC | SIMD 20,5 | — |
| `scale_f32` (KSC SIMD) | 2¹⁸ Float32 | GB/s | ~63 GB/s vs escalar 16–22 GB/s | 2,9–4× (~+190 % a +300 %) |
| `ArenaAllocator` | alineación y asignación bump | bytes / malloc | 64 B / 0 malloc en caliente | — |
| `scale_f32` GPU MAX (staging, `bench_offload`) | 1M Float32 | ms/op | ~3,3–5,4 ms | Dominado por copias host↔device; CPU ~0,46–0,6 ms |
| `hal.map_f32` GPU persistente (host) | 1M Float32 | ms/op | ~3,3 ms | ~3,6 ms con contexto legacy por llamada |
| Cadena de 8 mapas en `Buffer[dtype, device]` | 1M Float32 | ms/op | ~0,77 ms/op | ~4,4× frente a staging host (~3,3 ms/op) |
| `hal.reduce_f32` GPU determinista | 1M Float32 | ms/op | ~1,6 ms | CPU secuencial ~1,1 ms; fallback CPU bit-idéntico |
| `CostModel.break_even_elements` | umbral de offload | elementos | 16 384 por defecto | Se aplica cuando el staging no compensa |

### 2. Criptografía: AES y VAES

| Operación (n) | Ruta | ns/op (mediana) | Throughput | B/ciclo | Speedup vs software |
|---|---|---:|---:|---:|---:|
| AES-128 cifrado bloque (16 B) | software | 5 364,52 | 3,0 MB/s | 0,0010 | — |
| AES-128 cifrado bloque (16 B) | AES-NI | **7,81** | **2,05 GB/s** | 0,746 | **687×** |
| AES-128 descifrado bloque (16 B) | software | 5 338,27 | 3,0 MB/s | 0,0010 | — |
| AES-128 descifrado bloque (16 B) | AES-NI | **7,11** | **2,25 GB/s** | 0,823 | **751×** |
| AES-128 CTR (64 B) | software | 20 463,77 | 3,1 MB/s | 0,0011 | — |
| AES-128 CTR (64 B) | AES-NI | **120,08** | 533 MB/s | 0,184 | **170×** |
| AES-128 CTR (1 024 B) | AES-NI | **1 351,27** | 0,758 GB/s | 0,262 | **242×** |
| AES-128 CTR (16 KiB) | software | 5 204 530 | 3,1 MB/s | 0,0011 | — |
| AES-128 CTR (16 KiB) | AES-NI | **21 380** | **0,766 GB/s** | 0,265 | **243×** |
| AES-128 CBC enc (16 KiB) | AES-NI | **31 900** | 0,514 GB/s | 0,178 | **163×** |
| AES-128 GCM enc (16 KiB) | AES-NI | **42 239** | 0,388 GB/s | 0,134 | **131×** |
| AES-128 GCM dec (16 KiB) | AES-NI | **41 979** | 0,390 GB/s | 0,135 | **148×** |
| AES-256 GCM enc (1 024 B) | AES-NI | **3 344,53** | 306 MB/s | 0,106 | **156×** |
| VAES 256 (8 bloques) | VAES (`-Dvaes=true`, `+vaes`) | no medida¹ | — | — | 4 cadenas de 2 bloques |

¹ El host no declara `vaes`: la ruta se verificó por emisión de ensamblador
(24 instrucciones `vaesenc/vaesdec/...` sobre `%ymm`) y por la compuerta de
`CryptoPlan` (no se selecciona `x86_vaes` sin `CapabilitySet.VAES`).

### 3. Criptografía: SHA-2, HMAC y CSPRNG

| Operación (salvo indicación) | Ruta | ns/op (mediana) | Throughput | B/ciclo | Speedup vs software |
|---|---|---:|---:|---:|---:|
| SHA-256 (16 KiB) | software | 76 673,25 | 214 MB/s | 0,074 | — |
| SHA-256 (16 KiB) | SHA-NI² | **11 539,00** | **1,42 GB/s** | 0,491 | **6,64×** |
| SHA-384 (16 KiB) | software | 48 663,25 | 337 MB/s | 0,116 | — |
| SHA-512 (16 KiB) | software | 48 728,50 | 336 MB/s | 0,116 | — |
| HMAC-SHA256 (16 KiB) | software | 77 893,00 | 211 MB/s | 0,073 | — |
| HMAC-SHA256 (16 KiB) | SHA-NI² | **11 864,50** | **1,38 GB/s** | 0,478 | **6,57×** |
| CSPRNG CTR_DRBG AES-256 (1 024 B) | software | 558 153,63 | 1,8 MB/s | 0,0006 | — |
| CSPRNG CTR_DRBG AES-256 (1 024 B) | AES-NI | **7 021,88** | **146 MB/s** | 0,050 | **79,5×** |

² Medido compilando con `-Dsha_ni=true --target-features=+sha`; sin esos flags
se usa la ruta software portable.

### 4. CRC-32C y CRC por CLMUL

CRC-32C (`bench_crc`, mediana de 15 muestras; speedup = hardware/slicing-by-16):

| n (B) | Hardware ns/op | Hardware GB/s | Slicing-by-16 GB/s | Bitwise GB/s | Speedup |
|---:|---:|---:|---:|---:|---:|
| 64 | 9,00 | 7,11 | 2,09 | 0,059 | 3,4× |
| 256 | 26,32 | 9,73 | 2,08 | 0,059 | 4,7× |
| 512 | 45,03 | 11,37 | 2,05 | 0,059 | 5,5× |
| 1 024 | 90,48 | 11,32 | 2,08 | 0,060 | 5,4× |
| 4 096 | 235,50 | 17,40 | 2,08 | 0,059 | 8,3× |
| 65 536 | 2 920,50 | 22,44 | 2,09 | 0,059 | 10,8× |
| 1 048 576 | 46 297 | 22,65 | 2,05 | 0,059 | 11,1× |

La ruta `table` se sitúa en ~0,10–0,28 GB/s (0,035–0,098 B/ciclo TSC). Con
`perf stat` (64 KiB, núcleo aislado): hardware ≈ 12 454 ciclos/op (5,26 B/ciclo
de núcleo); slicing-by-8 de referencia ≈ 120 457 ciclos/op (0,544 B/ciclo).

Familias de protocolo con folding CLMUL/PMULL (4 096 B, plan hardware vs
software):

| Variante | ns/op | GB/s | Speedup vs software |
|---|---:|---:|---:|
| CRC-8/SMBUS | 619,9 | 6,61 | 23,5× |
| CRC-15/CAN | 551,7 | 7,42 | 126,0× |
| CRC-16/MODBUS | 794,6 | 5,15 | 18,4× |
| CRC-17/CAN-FD | 556,6 | 7,36 | 127,3× |
| CRC-24/OPENPGP | 566,1 | 7,24 | 25,8× |
| CRC-32/ISCSI (CRC32 hw) | 244,3 | 16,77 | 8,10× |
| CRC-32/ISO-HDLC | 813,4 | 5,04 | 2,45× |
| CRC-64/XZ | 863,5 | 4,74 | 17,0× |

En CRC-15/CAN a 4 096 B: CLMUL ≈ 1 588 ciclos TSC/op (2,58 B/ciclo) frente a
≈ 201 249 ciclos (0,020 B/ciclo) software.

### 5. Determinismo temporal y resistencia a canal lateral

Dos contenidos alternados por ronda (patrón A/B) en host compartido; criterio
estricto `p99 − p50 < 1 %` reservado a entorno aislado (`taskset -c 0`,
prioridad RT):

| Operación | Mínimo A / B (ns) | Mediana A / B (ns) | Variación mediana | Estado |
|---|---|---|---|---|
| AES software (S-box bitsliced) | 105 727 / 105 717 | 106 569 / 106 559 | < 0,03 % | OK |
| AES-GCM fallo de tag byte 0 vs 15 | 89 256 / 89 256 | 89 537 / 89 567 | < 0,05 % | OK |
| SHA-256 software | 5 299 / 5 300 | 5 310 / 5 310 | < 0,02 % | OK |
| CRC-32C bitwise | 340 827 / 340 828 | 340 878 / 340 878 | < 0,01 % | OK |
| CRC-32C slicing-by-16 | 49 182 / 48 711 | 50 043 / 48 741 | ~2,7 % | OK en host compartido³ |
| CRC-32C hardware | 70 511 / 70 411 | 70 722 / 70 722 | < 0,15 % | OK |
| CRC-32C CLMUL | 64 601 / 64 590 | 65 152 / 65 142 | < 0,02 % | OK |

³ El gate de host compartido exige mínimo ≤ 1–2 % y mediana ≤ 5 %; en entorno
aislado se aplica el gate estricto `p99 − p50 < 1 %`. Los p99 medidos se
imprimen en cada ejecución de `tests/constant_time/` (pueden mostrar picos de
ruido del host).

### 6. Verificación y compuertas

| Verificación | Resultado |
|---|---|
| `pixi run test` | **54 suites** TestSuite en verde (incluye 117 KAT CRC, 11 KAT AES, 5 SHA/HMAC, 4 CTR_DRBG, 12 motor cripto, 7 hwcaps, 5 estadísticas CSPRNG, 4 tiempo constante, 7 motor asíncrono (reactor/executor/coro_ops), 1 jitter del planificador, 6 integración GPU/plugin, 8 de inferencia AOT, 6 de memoria zero-copy, 6 de grafo de comandos, 6 de sondas nativas/topología, 5 de fusión/pool, 3 de telemetría/calibración con `-Dtux_framework_TELEMETRY=true`, 10 de núcleo compartido, 5 de GPU MAX autónomo, 4 de sobrecarga modular, 3 de wire, 4 de TDMA/TokenBucket, 3 de almacenamiento resiliente (WAL/golden), 4 de sockets L2 crudos, 6 de IPC SHM, 6 de TuxCoreRT (`test_corert`, incl. `uds_server`), 5 de reloj RT, 8 de política RT duro/blando, 3 de GPU nativa, 4 de concurrencia/datapath, 5 de sondas/scheduling (`Logger`/`StopWatcher`) y 4 de ajuste del kernel y sondas de topología (`test_power_tuning`)) |
| `tests/benchmark/bench_async.mojo` (con `-I src/tux_framework_common -I src -I .`) | submit ~13 ns/op (objetivo ≤ 15 ns), resolución de bitset O(1), huella 4 KiB Linux / 8 KiB macOS, jitter p50/p99 |
| `pixi run test-modes` | **3 modos** de uso validados (Mojo-only, MAX-only, combinado) con aislamiento estático de `max.*`/`tux-framework` |
| `pixi run check` | **160 rutas** trazables, 0 asignaciones dinámicas (`malloc/free`), ABI 1 coherente, modularidad sin ciclos, frontera de corrutinas y preparación de migración `__async`/`__await` → `async`/`await` (`tools/ci/migrate_async_tokens.py`) |
| Compilación cruzada | x86 genérico (0 instrucciones nativas), x86 `+sha` / `+vaes`, aarch64, Apple Silicon y riscv64 (`+zkne,+zknd`) |
| KAT y estadísticas CSPRNG | FIPS-197, FIPS 180-4, RFC 4231, SP 800-38A/38D, SP 800-90A; monobit, runs, bloques, chi-cuadrado bytes/pares |

## Datos de líneas de código fuente

| Componente | Archivos .mojo | Líneas de código | Observaciones |
|---|---|---|---|
| `tux_framework_common` | 14 | 1,639 | Núcleo compartido: contratos, memoria, integridad/FEC |
| `tux_framework` | 72 | 23,315 | HAL nativo: core, sys, memory, exec, dispatch, plugin, backend, gpu, crc, crypto, ipc, wire, rt, api |
| `tux_framework_gpu` | 14 | 1,996 | MAX/GPU: runtime, kernels, operators, inference, facade |
| `plugins` | 2 | 36 | Drivers y hooks de plugins C23/Mojo |
| **Subtotal .mojo (src/plugins)** | **~102** | **~26,986** | Incluye todos los submódulos anidados en src/ y plugins/ |
| **Archivos .c/.h del proyecto** | 16 | 2,170 | ABI C23, drivers, sdk/include/tux_framework_abi.h |
| **SDK (incluye abi.h)** | 1 | 38 | Header de compatibilidad C23 para distribución |
| **TOTAL .mojo + .c/.h** | **425** | **103,117** | Todas las suites de tests y benchmarks incluidos |

### Desglose por directorio

| Directorio | Archivos .mojo | Total archivos | Descripción |
|---|---|---|---|
| `tests/` | 82 | 106 | unit, kat, integration, constant_time, conformance, arch, performance, modes, fixtures, stress |
| `examples/` | 5 | 5 | Ejemplos ejecutables: crc_pipeline, infer_model, map_cpu, map_gpu_max, plugin_custom |
| `tools/` | 12 | 17 | Scripts Python: check_*, bench_*, crcgen, migrate_async_tokens, wcet, y más |

*Conteo basado en `find . -name "*.mojo" -type f | wc -l` (425 archivos, 99,954 líneas) y
`find . -name "*.c" -o -name "*.h"` (16 archivos del proyecto + 1 SDK, 2,170 líneas), excluyendo builds y distribuciones.

Adicional: tests/ (82 .mojo/106 total), examples/ (5 archivos), tools/ (12 scripts Python/17 total).

### Mudanza de módulo de harnais de benchmarks

El archivo `docs/bench.mojo` se ha reubicado a `src/tux_framework_common/bench/bench.mojo` para formar parte del código fuente del framework en lugar de permanecer en documentación estática. Este harnais de benchmarks autoalojado para Mojo 1.3 incluye:

- **Estructuras:** `Metric` (bytes, elements, flops), `Host` (detecta CPU/OS/arquitectura), `Benchmark` y `BenchResult` (estadísticas completas)
- **Muestreo:** Por iteración o batched, warmup, calibración de referencia
- **Salida:** JSON, CSV y formato de tabla formateado
- **Estabilidad:** Sondas de referencia, detección de carga, reproducibility checking

El módulo se puede importar como `from tux_framework_common.bench import Benchmark, BenchResult, Metric` y está incluido en el recuento de líneas de código del componente `tux_framework_common`.

*Ubicación anterior: `docs/bench.mojo` (documentación estática)*
*Ubicación actual: `src/tux_framework_common/bench/bench.mojo` (módulo de código fuente)**


## Uso en un proyecto nuevo

El framework se usa siempre incluyendo `src/tux_framework_common`; según se necesite
inferencia se añade `src/tux_framework` o `src/tux_framework_gpu`:

| Necesidad del proyecto | Raíces `-I` | Punto de entrada |
|---|---|---|
| HAL Mojo sin inferencia (CRC, cripto, dispatch, IPC/wire/rt, GPU nativa) | `-I src/tux_framework_common -I src` | `from tux_framework.api.hal import ...` |
| Con inferencia / GPU MAX | `-I src/tux_framework_common -I src/tux_framework_gpu -I src` | `from facade import ...` + `tux_framework.api.hal` |
| Solo GPU/inferencia MAX (sin HAL Mojo) | `-I src/tux_framework_common -I src/tux_framework_gpu` | `from facade import ...` |

Detalle de interfaces, dependencias y compuertas en
[docs/MODULARIZACION-tux-framework.md](docs/MODULARIZACION-tux-framework.md).

## Uso mínimo de la API

```mojo
from tux_framework.api.hal import crc32c, discover, diagnose, scale_f32

def main() raises:
    var rt = discover()          # detecta hardware y congela la tabla
    print(diagnose(rt))

    var src: List[Float32] = [1.0, 2.0, 3.0, 4.0]
    var dst = List[Float32](length=len(src), fill=0.0)
    scale_f32(rt, src.unsafe_ptr(), dst.unsafe_ptr(), len(src), 2.0)
```

## Inferencia con MAX

El componente `tux_framework_gpu` expone la API en `facade`:
`load_model(path, allow_accelerator=True)` carga un artefacto AOT MEF/`.m` (con
detección heurística de cuantización NVFP4/MXFP4/MXFP8) y `model.infer(inputs)`
(alias `infer`) ejecuta el grafo en GPU/NPU o degrada automáticamente a CPU. La
API C de MAX (`libmax`) convive con el JIT de Mojo mediante ejecución AOT
(`mojo build`); las salidas son vistas sobre la arena del `MaxModel` y
requieren mantenerlo vivo mientras se leen. La capa HAL Mojo (`tux-framework`) no
importa MAX: en modo combinado se le inyecta una `GpuSession` (que implementa
`GpuProvider`) mediante `hal.discover_with_gpu(gpu)`.

## Memoria zero-copy

`DmaBufAllocator` (Linux) obtiene un fd compartible con
`ioctl(DMA_HEAP_IOCTL_ALLOC)` sobre `/dev/dma_heap/system`, lo mapea y sincroniza
con `DMA_BUF_IOCTL_SYNC`; si el heap no es accesible degrada a un mapeo anónimo
alineado. `UnifiedAppleAllocator` asigna memoria alineada a 16 KiB (página de
Apple Silicon) para UMA/Metal. Ambos exponen vistas `Buffer[dtype, .dmabuf|.managed]`
y el backend GPU puede envolverlas con `DeviceContext.wrap_host_memory`
(`facade.scale_f32_zero_copy`) sin copia host↔device.

## Fusión y pool de buffers

`dispatch/fusion.mojo` compone dos operaciones element-wise en un solo bucle
`vectorize` (`fuse_map2`, `fuse_scale_bias`) y dispone de kernel GPU fusionado
(`operators.general.fuse_linear_f32*`, `fuse_scale_bias_gpu`). `memory/pool.mojo`
ofrece `BufferPool`: bloque contiguo de slots fijos alineados (64 B Linux / 128 B
macOS) con pila `Array[Int16, 64]` y `acquire`/`release` O(1) sin malloc.

## Sondas nativas y topología

x86_64 usa `CPUID` nativo vía `std.sys.inlined_assembly` (AVX2/AVX-512/AVX10,
AMX, AES-NI/VAES/VPCLMULQDQ, SHA-NI/SHA512, SSE4.2) con `/proc/cpuinfo` como
respaldo; ARM64 y LoongArch consultan `getauxval(AT_HWCAP/AT_HWCAP2)` y RISC-V
`riscv_hwprobe` (syscall 258). `sys/topology.mojo` rellena cachés L1/L2/L3,
memoria, NUMA, núcleos híbridos P/E y VRAM desde sysfs/sysctl.

## Telemetría y calibración empírica

`core/telemetry.mojo` registra llamadas por `(OpId, Tier, BackendId)`,
degradaciones a CPU, ciclos TSC y bytes procesados solo si se compila con
`-Dtux_framework_TELEMETRY=true`; sin el flag `Telemetry` ocupa 0 bytes y
`begin_cycles`/`elapsed_cycles` se pliegan a 0. `hal.stats(rt)` devuelve el
informe y `hal.telemetry_enabled(rt)` el estado. `hal.scale_f32`, `map_f32`,
`reduce_f32`, `crc` y `crc32c` reciben `mut rt: Runtime` para acumular
contadores. `CostModel.measure_empirical(rt)` y `hal.calibrate(rt)` miden en
< 2 ms el ancho de banda CPU y, si el `GpuProvider` inyectado aporta mediciones
(`GpuMeasure`), el enlace host↔device, el lanzamiento y la sincronización GPU;
`hal.discover(calibrate=True)` reconstruye la tabla con el umbral resultante y
`hal.discover_with_gpu(gpu, calibrate=True)` hace lo mismo en modo combinado.

## Grafo de comandos ejecutable

`CommandGraph` almacena hasta 32 `CommandNode` en un `Array` fijo y los
reproduce en orden FIFO (`record`, `prepare`, `replay(rt)`, `cancel`). Los
slots de dispatch se resuelven una sola vez con `prepare`; `replay` reutiliza
los slots sin revalidar capacidades ni consultar el sistema. `Stream`
`enqueue_graph`/`submit_graph` integran el grafo con `Event`/`Task`.

## Estructura del repositorio

```
src/tux_framework_common/ # Núcleo compartido sin runtime: contracts, memory, integrity (CRC/GF/RS)
src/tux_framework_gpu/    # Componente MAX: runtime, kernels, operators, inference, facade
src/tux_framework/        # HAL Mojo nativo por capas (core, sys, memory, exec, dispatch,
                   # plugin, backend, gpu, crc, crypto, ipc, wire, rt, api)
plugins/example/   # Plantilla de plugin: manifiesto, targets, hooks y driver C23
tests/             # unit, kat, integration, constant_time, conformance, arch,
                   # performance, modes, fixtures
docs/              # Especificación, manuales, modularización, guías y diagramas (.mmd)
examples/          # Ejemplos ejecutables sobre la API pública
scripts/           # run-tests.sh, run-modes.sh, build-release.sh, package-sdk.sh
tools/             # wcet, crcgen, bench (matriz) y compuertas CI
sdk/               # Distribución externa (solo artefactos)
```

Detalle de la separación, interfaces públicas, manifiestos `BUILD.toml` y los
procedimientos de build para los tres modos en
[docs/MODULARIZACION-tux-framework.md](docs/MODULARIZACION-tux-framework.md).

## Principios de ingeniería

- **Cero asignación dinámica en rutas críticas**: arenas con alineación de 64 B.
- **Dispatch determinista**: tabla congelada en `discover()` y resolución sin
  consultas al sistema.
- **KSC**: especialización por ancho SIMD con `comptime match` y `@inline`.
- **Degradación segura**: errores tipados `HalError` y escalera de fallback
  acelerador → CPU SIMD → software.
- **Multi-arquitectura real**: sondas sobre `/proc/cpuinfo`, Device Tree y
  capacidades del sistema, sin ramas de ISA en el código de usuario.

## Licencia

**PolyForm Noncommercial License 1.0.0**. Véase [LICENSE](LICENSE).

> **Nota**: El uso no comercial es libre. **El uso comercial requiere contribución financiera obligatoria** (código, documentación, tests, bugs, o soporte financiero). Véase [CONTRIBUTING.md](CONTRIBUTING.md).

## Contribuir

¡Las contribuciones son bienvenidas! Ver [CONTRIBUTING.md](CONTRIBUTING.md) para:

- Modelo de licencia (PolyForm Noncommercial 1.0.0)
- Cómo reportar bugs y features
- Criterios de aceptación de Pull Requests
- Verificación de compilación y tests
- Requisitos de documentación

## GitHub Actions CI

El proyecto incluye GitHub Actions en `.github/workflows/ci.yml` que ejecuta:

- Compilación en x86_64, ARM64 Linux/macOS, RISC-V 64, LoongArch64
- 4 compuertas CI (check_no_malloc, check_abi_versions, check_traceability, check_selective_compile)
- 67 suites de tests (unit, kat, integration, constant_time, conformance, arch, performance)
- 3 modos de consumo (Mojo-only, MAX-only, combinado)
- Benchmarks y tests de estrés
- Cross-compile IR verification
- Documentación gate (doc-gate)
- Build de SDK y release

---

*Instrucciones para añadir repositorio remoto:*
```bash
git remote add origin https://github.com/tu-usuario/tux-framework.git
git push -u origin main
```
