# Guía de aceleradores heterogéneos

tux-framework expone una interfaz uniforme para GPU, NPU, FPGA, DSP y aceleradores
vectoriales. El usuario describe la operación (`OpId`) y el tamaño; el runtime
decide el tier, el backend y si el offload es rentable.

## 1. Contrato uniforme

| Concepto | Tipo | Ubicación |
|---|---|---|
| Clase de dispositivo | `DeviceKind` | `src/tux_framework_common/contracts/domain.mojo` |
| Backend | `BackendId` | `src/tux_framework_common/contracts/domain.mojo` |
| Capacidades | `CapabilitySet` | `src/tux_framework_common/contracts/capabilities.mojo` |
| Descriptor | `DeviceDescriptor` | `src/tux_framework_common/contracts/capabilities.mojo` |
| Operación | `OpId` | `src/tux_framework/dispatch/table.mojo` |
| Slot | `DispatchSlot` | `src/tux_framework/dispatch/table.mojo` |

Todos los aceleradores se representan como `DeviceDescriptor` dentro de
`DeviceGraph`; no existen APIs distintas por fabricante en la fachada pública.

## 2. Ruta GPU con MAX 26.8 (`tux_framework_gpu`)

Todo el código MAX vive en `src/tux_framework_gpu/` (raíz `-I src/tux_framework_gpu`) y no
importa `tux-framework`; la capa HAL Mojo lo consume mediante el trait `GpuProvider`
(`contracts.gpu_iface`). Estructura y build de los tres modos en
[MODULARIZACION-tux-framework.md](../MODULARIZACION-tux-framework.md).

- `runtime/state.mojo` (`GpuState`): `DeviceContext` único y kernels
  precompilados una sola vez (`generic_map_kernel[.float32, _op_mul]`,
  `reduce_partial_kernel`, `reduce_final_kernel`) bajo
  `comptime if has_accelerator()`; `runtime/session.mojo` (`GpuSession`) lo
  posee e implementa `GpuProvider` (`offload_scale_f32`, `offload_reduce_f32`,
  `offload_fuse_linear_f32`, `measure_gpu`).
- `operators/general.mojo`: `scale_on_state(state, src, dst, n, factor)` y
  `reduce_on_state(state, src, n)` usan ese estado; `hal.scale_f32_gpu(rt, gpu,
  ...)` / `hal.reduce_f32_gpu(rt, gpu, ...)` delegan en el proveedor según la
  tabla y degradan a CPU SIMD si devuelve `False`/`None`. La ruta Tier 0
  `hal.scale_f32`/`hal.reduce_f32` es CPU determinista.
- `operators/buffer.mojo` (`DeviceTensor[dtype]`, RAII sobre `DeviceBuffer[dtype]`):
  `alloc_device_tensor`, `copy_to_device`, `copy_from_device`,
  `map_f32_device` y `reduce_f32_device` (en `facade`) encadenan kernels sobre
  tensores residentes sin cruzar el bus host-dispositivo.
- `scale_f32(src, dst, n, factor)` mantiene la ruta autocontenida para
  compatibilidad y benchmarks; devuelve `Bool` para degradación.
- `kernels/arch/{nvidia,amd,apple}.mojo` define el `BLOCK_SIZE` y el perfil
  activo (NVIDIA/AMD 256, Apple 128).

`generic_map_kernel[dtype, op]` recibe una operación escalar por parámetro de
compilación; la reducción usa warp shuffles + memoria compartida y una segunda
fase fija de partición, por lo que es determinista sin atomics. La ruta CPU es
la referencia y el fallback bit-idéntico (`cpu_simd.sum_f32`).

`GpuState.fused_linear` precompila `fused_linear_kernel`
(`dst = src * scale + bias`) en `GpuSession.create()`; `fuse_linear_on_state` y
`fusion.fuse_scale_bias_gpu` lo ejecutan como un único kernel (degradando a
CPU con `False`).

### Zero-copy en GPU

`DmaBufAllocator` (Linux) y `UnifiedAppleAllocator` (Apple Silicon, alineación
16 KiB) ofrecen memoria compartida RAII; `to_buffer` devuelve vistas
`Buffer[dtype, MemorySpace.dmabuf|managed]`. `scale_f32_zero_copy(gpu.state_or_raise(),
src, dst, n, factor)` (re-exportado por `facade`) envuelve esos punteros con
`DeviceContext.wrap_host_memory` y ejecuta el kernel directamente sobre la
memoria compartida, sin staging host↔device; si el dispositivo no admite el
envolvimiento (o la alineación no es de página) devuelve `False` y se usa la
ruta de staging persistente. El fd DMA-BUF se conserva para consumidores
externos (V4L2/RKMPP/plugins); MAX 26.8 no expone importación de fd en su API
Mojo de host.

Rendimiento medido en el host de desarrollo (1M Float32, `bench_gpu_persistent`):
cadena de 8 mapas sobre buffers de dispositivo ~0,77 ms/op frente a ~3,3 ms/op
con staging host (~4,4×); `reduce` GPU ~1,6 ms frente a ~1,1 ms CPU (el staging
sigue dominando en el mapa aislado). La suma GPU es determinista y puede diferir
levemente del acumulador secuencial Float32 (~0,7 % a 1M) por asociatividad.

## 3. Ruta de inferencia

`src/tux_framework_gpu/inference/engine.mojo` (re-exportado por `facade`) envuelve la
API C de MAX 26.8 (`libmax.so`) con RAII (`MaxModel`) y errores tipados:

- `load_model(path, allow_accelerator=True)` carga un artefacto AOT MEF/`.m`.
  Si hay acelerador, el contexto incluye GPU/NPU; si falla la compilación, se
  reintenta solo con CPU. `model.accelerator_attached` indica si el acelerador
  quedó activo y `model.quantization` expone la cuantización detectada (`none`,
  `nvfp4`, `mxfp4`, `mxfp8`).
- `infer(model, inputs)` / `model.infer(inputs)` ejecuta el grafo y devuelve
  `List[Tensor]`. En un modelo con acelerador se intenta primero CPU y se
  degrada a acelerador si el artefacto lo exige; las salidas de dispositivo se
  copian a la arena host del modelo.
- Las vistas `Tensor` devueltas viven en la arena de `MaxModel`: mantenga el
  modelo vivo mientras las lea.
- `inference_available()` refleja si el motor es cargable y `engine_status()`
  describe el estado (`max.engine: ...`).
- En modo combinado, `hal.discover_with_gpu(gpu)` habilita el slot `OpId.infer`
  en `Tier.accelerator` cuando el proveedor está disponible.
- Ejemplos AOT con `mojo build` (el JIT `mojo run` es incompatible con
  `libmax`): `tests/fixtures/model_add_cpu.mef`, `model_add_gpu.mef` y
  `model_fp8_ident.mef` se usan en `tests/integration/test_phase3_engine.mojo`.

## 4. Modelo de coste y umbral

`CostModel` (`src/tux_framework/dispatch/cost.mojo`) calcula:

```
T_cpu(n)   = n * bytes_per_elem / B_cpu
T_accel(n) = 2 * n * bytes_per_elem / B_link + n * bytes_per_elem / B_accel
             + L_launch + L_sync
```

Si el enlace de staging no deja ventaja neta, se devuelve el umbral conservador
`16384` elementos. El resultante se almacena en el `DispatchSlot.threshold`.

Calibración empírica (F5): `hal.calibrate(rt)` (o `CostModel.measure_empirical[P: GpuCalibrator](mut provider)`)
mide en < 2 ms `B_cpu` con `scale_f32_dispatch` (2×128 KiB en arena) y, si el
proveedor aporta `GpuMeasure` (`available=True`), `L_sync`, `L_launch`, `B_link`
y `B_accel` con un kernel `map_mul` y copias sobre 64 KiB.
`hal.discover(calibrate=True)` reconstruye la tabla con el umbral medido (en
modo combinado, `hal.discover_with_gpu(gpu, calibrate=True)` usa el
`GpuSession`); sin GPU o si MAX falla se conservan las constantes analíticas.

Telemetría (F2): compilando con `-Dtux_framework_TELEMETRY=true` (sin flag ocupa 0
bytes y no emite código), `hal.stats(rt)` muestra llamadas por
`(OpId, Tier, BackendId)`, degradaciones GPU→CPU, ciclos y bytes;
`hal.telemetry_enabled(rt)` consulta el estado y `rt.telemetry.reset()` lo
reinicia. Las operaciones de fachada (`scale_f32`, `map_f32`, `reduce_f32`,
`crc`, `crc32c`) requieren `mut rt: Runtime`.

## 5. Clases de acelerador y guía de integración

| Clase | Detección típica | Backend | Integración |
|---|---|---|---|
| GPU | `/dev/nvidia0`, `/dev/kfd`, `/dev/dri/renderD128`, `has_accelerator()` | `cuda`, `rocm`, `level_zero`, `metal` | Adaptador `backend/` o plugin |
| NPU | `/dev/davinci0`, `/dev/bm-tpu0`, `/dev/accel/accel0` | `cann`, `sophon`, `opencl` | Plugin con driver C |
| FPGA | `/sys/class/fpga*` | `opencl`, `xrt` | Plugin `xrt` |
| DSP | `/dev/fastrpc-cdsp`, `/dev/fastrpc-sdsp` | `unknown`/plugin | Plugin |
| Vectorial | `CapabilitySet.AVX*/NEON/SVE*/RVV/LSX` | `cpu_simd` | KSC en `specialization.mojo` |

Para integrar un acelerador nuevo:

1. Crea `plugins/<nombre>/` con `targets.mojo`, `hooks.mojo`, `plugin.toml` y
   `csrc/driver_shim.c` (ver `docs/guides/plugins.md`).
2. Registra un `DispatchSlot` para la operación en `_build_table()` cuando se
   detecte el dispositivo.
3. La ejecución del backend debe ser tipada y degradable: devuelve `False` o
   lanza `HalError` y deja que la escalera de fallback elija el siguiente tier.
4. Añade una prueba KAT que compare la salida del acelerador con la referencia
   CPU (`tests/integration/test_cross_backend.mojo`).

## 6. Escalera de fallback

```
acelerador -> cpu_simd -> software -> error tipado (HalError)
```

`DispatchTable.resolve()` selecciona el mejor tier cuyo umbral se cumple; si
ninguno lo cumple, toma el menor tier habilitado; si la operación no tiene
slots, devuelve el fallback software universal.

`CommandGraph` (Fase IV-B) graba hasta 32 nodos y resuelve los slots con
`prepare(rt)` una sola vez; `replay(rt)` los reproduce en orden FIFO sin
revalidar capacidades (map/reduce/crc, con fallback CPU si la operación GPU
devuelve `False`). `Stream.enqueue_graph`/`submit_graph` lo integran con
`Event`/`Task`.

## 7. Aceleración CRC por extensión de CPU

tux-framework acelera CRC-32C con la instrucción CRC32 y **cualquier** variante del
catálogo (anchos 1..64, polinomio impar) con folding CLMUL. Todo se detecta una
vez en `Runtime.discover()`:

| Capacidad | x86_64 | ARM64 |
|---|---|---|
| `CRC32_HW` (bit 13) | `crc32` de SSE4.2 (`llvm.x86.sse42.crc32.*`), token `sse4_2` | `crc32` (`llvm.aarch64.crc32x/b`), token `crc32`/Apple |
| `PCLMUL` (bit 14) | `pclmulqdq` (`llvm.x86.pclmulqdq`), token `pclmulqdq` | — |
| `PMULL` (bit 15) | — | `pmull` (`llvm.aarch64.neon.pmull64`), token `pmull`/Apple |

`CrcPlan.from_caps(caps)` congela la ruta: `CrcPath.hardware` si hay
`CRC32_HW` (CRC-32C usa la instrucción y el resto de variantes CLMUL),
`CrcPath.clmul` si solo hay `PCLMUL`/`PMULL`, o `CrcPath.slicing8` en su
defecto. `crc_compute_plan`, `crc_compute_alg_plan` (`hal.crc`) y `hal.crc32c`
aplican el plan. El folding CLMUL procesa 16 B/iter con 4 cadenas
independientes (64 B/grupo) y constantes precomputadas por variante
(`crc_clmul_constants`, `crc_k64`, `crc_winit`), con reducción `K64`; las
entradas muy cortas (`< 16` B, `< 32` B en anchos > 32, `< 1024` B en
CRC-32/32C) usan la ruta software óptima. Para tiempo constante estricto están
`CrcPlan.constant_time()` (bitwise sin ramas), hardware y CLMUL; el respaldo
slicing-by-16 usa tablas precomputadas en `.rodata` (16 KiB por polinomio).

La ruta CRC-32C usa dual-stream (≥512 B) y 4 flujos (≥1024 B) combinados con
matrices GF(2) en chunks de 2 bits (16 KiB). Las mediciones de throughput y
ciclos se documentan en `docs/MANUAL-FUNCIONALIDADES-tux-framework.md`
§22.58–§22.64 y se reproducen con `pixi run bench`
(`tests/benchmark/bench_crc.mojo`).

## 8. Aceleración criptográfica por extensión de CPU (AES/VAES/SHA/DRBG)

`CryptoPlan.from_caps(caps)` y `ShaPlan.from_caps(caps)` congelan las rutas en
`Runtime.crypto` y `Runtime.sha`. La detección extendida vive en
`sys/hwcaps.mojo` (predicados `has_vaes()`, `has_vpclmulqdq()`, `has_sha_ni()` y
parsers multiplataforma):

| Capacidad | x86_64 | ARM64 / Apple | RISC-V 64 |
|---|---|---|---|
| `AES_HW` (bit 20) | AES-NI (`llvm.x86.aesni.*`), token `aes`, compuerta SSE4+AVX | ARMv8 Crypto (`aese/aesd/aesmc/aesimc`), token `aes`/Apple | Zkne+Zknd (`aes64es/esm/ds/im`) si la ISA los declara |
| `VAES` (bit 21) | VAES 256 (`aesenc.256/...`, 8 bloques en 4 cadenas), token `vaes`; doble compuerta `-Dvaes=true` + `--target-features=+vaes` | — | — |
| `SHA_HW` (bit 22) | SHA-NI (`sha256rnds2/msg1/msg2`), token `sha_ni`; doble compuerta `-Dsha_ni=true` + `--target-features=+sha` | Token `sha2`/Apple | `zknh` en la ISA |
| `VPCLMUL` (bit 23) | Token `vpclmulqdq` (detectado y expuesto; GHASH usa CLMUL 128) | — | — |
| `SHA512_HW` (bit 28) | Token `sha512` | `sha512` / `FEAT_SHA512` | — |
| GHASH | `PCLMULQDQ` (`PCLMUL`) | `PMULL` | software |
| CSPRNG | CTR_DRBG AES-256 sobre el plan AES activo | igual | igual |

En macOS x86 la detección usa `sysctlbyname` (`machdep.cpu.features`,
`machdep.cpu.leaf7_features`); en Apple Silicon combina las extensiones del SoC
con `hw.optional.arm.FEAT_SHA512`.

Si la CPU no declara la capacidad o el binario se compiló sin ella
(`--target-features=+aes` en ARM, `+zkne,+zknd` en RISC-V, `-Dvaes=true`/
`-Dsha_ni=true` en x86), se ejecuta la ruta software de tiempo constante. La
guía de integración y el informe comparativo están en
[docs/guides/crypto.md](crypto.md) y
[docs/CRYPTO-PERFORMANCE-REPORT.md](../CRYPTO-PERFORMANCE-REPORT.md).
