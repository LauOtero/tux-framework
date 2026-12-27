---
name: mojo-tux-framework-gpu-max
description: Integracion de GPU e inferencia con MAX 26.8 en el componente tux_framework_gpu y ruta nativa sin MAX en tux_framework/gpu. Usala al escribir kernels GPU, lanzar operaciones, inyectar GpuSession o depurar degradacion.
---

# GPU e inferencia con MAX 26.8 (`tux_framework_gpu`) y GPU nativa

El soporte MAX vive en `src/tux_framework_gpu/` (`-I src/tux_framework_gpu`), depende de
`max.*` y de `tux_framework_common` (`-I src/tux_framework_common`) y **nunca** importa
`tux-framework`. La ruta GPU nativa sin MAX vive en `src/tux_framework/gpu/` (`-I src`).

## Mapa del componente MAX

| Ruta | Contenido |
|---|---|
| `runtime/state.mojo` | `GpuState` (contexto persistente + kernels precompilados), `BLOCK_SIZE`, `gpu_profile_name` |
| `runtime/session.mojo` | `GpuSession` (`GpuProvider`/`GpuBackend`/`GpuCalibrator` de `contracts.gpu_iface`): `create`, `available`, `state_or_raise`, `drop`, `gpu_available`, `offload_scale_f32`, `offload_reduce_f32`, `offload_fuse_linear_f32`, `measure_gpu` |
| `runtime/calibrate.mojo` | `measure_gpu_empirical` (calibración del `CostModel`) |
| `kernels/generic.mojo` | `generic_map_kernel`, `fused_linear_kernel`, `reduce_partial_kernel`, `reduce_final_kernel`, `op_mul` |
| `kernels/arch/{nvidia,amd,apple}.mojo` | `active_vendor`, `active_profile`, `active_block_size` (geometría por fabricante) |
| `operators/general.mojo` | `scale_f32`, `scale_on_state`, `scale_f32_zero_copy`, `reduce_f32`, `reduce_on_state`, `fuse_linear_f32`, `fuse_linear_on_state`, `gpu_available`, `make_device_tensor`, `map_buffer`, `reduce_buffer`, `synchronize` |
| `operators/plan.mojo` | `LaunchPlan`, `plan_map(n)`, `plan_reduce(n)` |
| `operators/buffer.mojo` | `DeviceTensor[dtype]` (tensor persistente con RAII) |
| `inference/engine.mojo` | `MaxModel` (RAII), `load_model`, `inference_available`, `engine_status`, `detect_quantization` |
| `facade/api.mojo`, `facade/__init__.mojo` | API pública: `create_session`, `gpu_available`, `gpu_profile`, `alloc_device_tensor`, `copy_to_device`/`copy_from_device`, `map_f32_device`, `reduce_f32_device`, `synchronize_device`, `load_model`, `infer` |

`GpuState.create()` compila una sola vez los kernels con
`DeviceContext[default_accelerator()]`; las operaciones usan el `GpuState`
persistente de la `GpuSession` (sin recompilar por operación).

## Modo MAX-only (sin `tux-framework`)

Include: `-I src/tux_framework_common -I src/tux_framework_gpu`. Patrón verificado en
`tests/modes/test_max_only.mojo`:

```mojo
from facade import create_session, fuse_linear_f32, gpu_available, reduce_f32, scale_f32

def ejemplo() raises:
    var gpu = create_session()
    print(gpu.available(), gpu_available())
    var src = List[Float32](length=256, fill=1.5)
    var dst = List[Float32](length=256, fill=0.0)
    var ran = scale_f32(src.unsafe_ptr(), dst.unsafe_ptr(), 256, 3.0)  # Bool
    _ = fuse_linear_f32(src.unsafe_ptr(), dst.unsafe_ptr(), 256, 2.0, 1.0)
    var total = reduce_f32(src.unsafe_ptr(), 256)                      # Optional[Float32]
```

## Modo combinado (`tux-framework` + `tux_framework_gpu`)

Include: `-I src/tux_framework_common -I src/tux_framework_gpu -I src`. La `GpuSession` se
inyecta en la fachada HAL (`GpuProvider`/`GpuBackend`), sin que el núcleo
conozca MAX:

```mojo
import tux_framework.api.hal as hal
from facade import create_session
from tux_framework.dispatch.fusion import fuse_scale_bias_gpu

def ejemplo() raises:
    var gpu = create_session()
    var rt = hal.discover_with_gpu(gpu, calibrate=True)   # tabla congelada + calibración
    var n = 20000
    var src = List[Float32](length=n, fill=1.0)
    var out = List[Float32](length=n, fill=0.0)
    hal.scale_f32_gpu(rt, gpu, src.unsafe_ptr(), out.unsafe_ptr(), n, 1.5)
    var r_gpu = hal.reduce_f32_gpu(rt, gpu, src.unsafe_ptr(), n)
    var fused = List[Float32](length=n, fill=0.0)
    var ok = fuse_scale_bias_gpu(gpu, src.unsafe_ptr(), fused.unsafe_ptr(), n, 2.0, 1.0)
```

- `discover_with_gpu(gpu, calibrate)` usa `gpu.measure_gpu` para ajustar el
  `CostModel` y marca los slots de acelerador con el umbral resultante.
- `scale_f32_gpu`/`reduce_f32_gpu` degradan a CPU si la sesión no tiene GPU
  (`gpu.available() == False`) o si falla la operación; `cfg.realtime = True`
  excluye el offload.
- `fuse_scale_bias_gpu` es la ruta de fusión GPU de `dispatch/fusion.mojo`.

## Buffers residentes en dispositivo

```mojo
import tux_framework.api.hal as hal
from facade import (
    alloc_device_tensor,
    copy_from_device,
    copy_to_device,
    create_session,
    map_f32_device,
    reduce_f32_device,
    synchronize_device,
)

def buffers() raises:
    var session = create_session()
    var a = alloc_device_tensor[DType.float32](session, 1024)
    var b = alloc_device_tensor[DType.float32](session, 1024)
    copy_to_device[DType.float32](session, a, host_src)
    map_f32_device(session, a, b, 2.0)              # sin cruzar el bus host
    synchronize_device(session)
    var total = reduce_f32_device(session, b)       # Float32
    copy_from_device[DType.float32](session, b, host_dst)
```

- `map_f32_device` no sincroniza: permite cadenas de operaciones en VRAM/UMA.
- `reduce_f32_device` es determinista (warp shuffles + shared + fase fija de
  parciales, sin atomics).
- `cfg.realtime = True` o `cfg.prefer = BackendId.cpu_simd/software` → la
  operación de dispositivo lanza `not_supported`.

## Kernel GPU: reglas verificadas

Ejemplo real (`kernels/generic.mojo`):

```mojo
from std.memory import MutPointer
from std.origin import MutUntrackedOrigin
from max.gpu import block_dim, block_idx, thread_idx

def fused_linear_kernel(
    src: MutPointer[Float32, MutUntrackedOrigin],
    dst: MutPointer[Float32, MutUntrackedOrigin],
    n: Int32,
    scale: Float32,
    bias: Float32,
):
    var i = Int32(block_idx.x * block_dim.x + thread_idx.x)
    guard i < n else:
        return
    dst.unsafe_store(Int(i), src.unsafe_load(Int(i)) * scale + bias)
```

- Punteros `MutPointer`/`ImmPointer`; escalares `DevicePassable`: `Int32`,
  `Uint32`, `Float32` (`Int`/`UInt` fallan con `DevicePassable`).
- Índice global con `thread_idx.x`, `block_idx.x`, `block_dim.x`; `guard i < n`.
- `tux_framework_gpu` no importa `tux-framework`; los kernels no usan `CompilationTarget`
  fuera de `kernels/arch` y `runtime/state`.
- Para wrappers host: `try/except` → `Bool`/`Optional`/`HalError` tipado; nunca
  dejes escapar excepciones de MAX.

## Inferencia (`inference/engine.mojo`)

```mojo
import tux_framework.api.hal as hal   # o el facade de tux_framework_gpu en modo MAX-only

def inferencia() raises:
    var model = hal.load_model("model.mef")      # MaxModel RAII, degrada a CPU
    print(model.quantization, model.accelerator_attached)
    # var out = hal.infer(model, inputs)         # List[Tensor]
```

- `MaxModel.load(path, allow_accelerator=True)` compila en acelerador y, si
  falla, repite en CPU (`accelerator_attached` indica el resultado).
- **AOT obligatorio:** el JIT de Mojo colisiona con `libmax`; compila con
  `mojo build` y ejecuta el binario bajo `pixi run`. En JIT `MaxApi.open()`
  lanza `not_supported` (por eso `test_phase3_engine` se compila AOT en
  `scripts/run-tests.sh`).
- `MaxModel.__deinit__` llama a `KGEN_CompilerRT_DestroyGlobals` antes de
  liberar recursos MAX (evita SIGSEGV al salir).
- Las vistas `Tensor` de `infer` viven en la arena del modelo: mantén vivo el
  `MaxModel` hasta terminar de leerlas. `Tensor` es `ImplicitlyCopyable` y no
  filtra tipos MAX en la API pública (ADR-09).
- `engine_status()` devuelve `max.engine: ...`; `detect_quantization(path)`
  reconoce `QuantFormat.nvfp4`/`mxfp4`/`mxfp8`.

## Ruta GPU nativa sin MAX (`src/tux_framework/gpu/`)

- `hw.mojo`: `probe_native_gpu() -> NativeGpuCaps`, `native_gpu_descriptor(id)`
  (describe el acelerador detectado sin MAX; se integra en `Runtime.discover`).
- `init.mojo`: `GpuInitPlan`, `init_native_gpu()` (decide si el offload se
  delega a `tux_framework_gpu`).
- `driver.mojo`: `NativeGpuDriver.create()`, `caps()`, `accelerator_detected()`,
  `vector_elems()`, `scale_f32`, `fuse_linear_f32`, `reduce_f32`.
- `kernels.mojo`: `native_scale_f32`, `native_fuse_linear_f32`,
  `native_reduce_f32` (SIMD CPU determinista, fallback portable).
- Sin MAX, la ejecución en GPU se delega al componente `tux_framework_gpu`; el
  controlador nativo garantiza la ruta determinista y la degradación.

## Degradación, rendimiento y pruebas

- `api/hal.mojo`: si el slot resuelto es `Tier.accelerator`, intenta el offload
  por `GpuBackend`; si falla o devuelve `None`, ejecuta la ruta `cpu_simd`
  (siempre correcta). `cfg.realtime` prohíbe el offload.
- La reducción GPU es determinista (sin atomics); a `n` grande puede diferir
  del acumulador secuencial Float32 por asociatividad (~0,7 % a 1M): los tests
  usan tolerancia.
- `bench_gpu_persistent`: cadena de 8 mapas en 1M Float32 ~0,77 ms/op en
  dispositivo vs ~3,3 ms/op con staging (~4,4×); el staging aislado sigue
  dominado por copias. No prometas ganancia sin medir.
- Presupuesto: el offload host solo se elige si `elems >= slot.threshold`
  (`CostModel`); las operaciones sobre `DeviceTensor` no aplican umbral.
- Pruebas: `tests/integration/test_cross_backend.mojo`, `test_phase3_gpu.mojo`,
  `test_cache_and_infer.mojo`, `test_tux_framework_gpu_standalone.mojo`,
  `tests/modes/test_{max_only,combined}.mojo`, `tests/integration/test_phase3_engine.mojo`
  (AOT). Benchmarks: `bench_offload.mojo`, `bench_gpu_persistent.mojo`.

## Añadir un kernel GPU

1. Define el kernel con punteros y escalares `DevicePassable` en
   `kernels/generic.mojo` o `kernels/arch/<vendor>.mojo`.
2. Precompílalo en `GpuState` (alias `type_of(...compile_function[...]())`) o
   usa `enqueue_function[kernel](...)` si es ocasional.
3. Encapsula la llamada en `operators/general.mojo` con degradación segura.
4. Añade el `OpId` y slot en `_build_table()` (`core/runtime.mojo`) si procede.
5. Añade paridad con CPU en `tests/integration/test_cross_backend.mojo` o
   `test_phase3_gpu.mojo` y benchmark en `tests/benchmark/`.
6. Registra WCET en `KernelRegistry`/`DispatchSlot`.
7. Verifica: `pixi run check && pixi run test && pixi run test-modes` y
   `pixi run mojo run -I src/tux_framework_common -I src/tux_framework_gpu -I src -I . tests/benchmark/bench_gpu_persistent.mojo`.
8. Actualiza `docs/guides/accelerators.md`, `MANUAL-*`, especificación y
   `.trae/rules/arquitectura-tux-framework.md`.
