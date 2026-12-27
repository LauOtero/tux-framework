---
name: mojo-tux-framework-api
description: Disena y usa la API publica de tux-framework (Tier 0 hal.mojo, Tier 1 tipos, Tier 2 traits), errores HalError y degradacion. Usala al crear o modificar funciones publicas, configuracion o manejo de errores.
---

# API pública, errores y degradación en tux-framework

## Niveles de API

| Tier | Nivel | Módulos |
|---|---|---|
| 0 | Transparente para el usuario | `src/tux_framework/api/hal.mojo` (componente `tux-framework`); `src/tux_framework_gpu/facade/__init__.mojo` (API MAX) |
| 1 | Tipos y plan explícitos | `contracts/*`, `tux_framework/{core,sys,memory,exec,dispatch,plugin,backend,crc,crypto,ipc,net,storage,wire,rt,gpu}/*`, `tux_framework_gpu/{runtime,kernels,operators,inference}/*` |
| 2 | Contratos internos | traits `Allocator` (`memory/arena.mojo`), `PluginHooks` (`plugin/hooks.mojo`), `GpuProvider`/`GpuBackend`/`GpuCalibrator` (`contracts/gpu_iface.mojo`), `Executor` (`exec/executor.mojo`) |

- Los contratos compartidos viven en `tux_framework_common` (`-I src/tux_framework_common`):
  `from contracts.errors import ...`, `from contracts.config import ...`,
  `from contracts.domain import ...`.
- `src/tux_framework/__init__.mojo` y `src/tux_framework_gpu/__init__.mojo` solo
  re-exportan; las capas internas se importan por ruta
  (`from tux_framework.exec.executor import HalExecutor`).
- `api/hal.mojo` **no** expone tipos de MAX; el offload se inyecta con
  `GpuSession` (ver skill `mojo-tux-framework-gpu-max`).

## Firmas Tier 0 verificadas

```mojo
import tux_framework.api.hal as hal

def main() raises:
    var rt = hal.discover()                     # Runtime (tabla congelada)
    print(hal.diagnose(rt))                     # String determinista
    print(hal.device_count(rt), hal.has_gpu(rt))
    var src: List[Float32] = [1.0, 2.0, 3.0, 4.0]
    var dst = List[Float32](length=len(src), fill=0.0)
    hal.scale_f32(rt, src.unsafe_ptr(), dst.unsafe_ptr(), len(src), 2.0)
    print(hal.reduce_f32(rt, src.unsafe_ptr(), len(src)))   # 10.0
    var data: List[UInt8] = [49, 50, 51, 52, 53, 54, 55, 56, 57]
    print(hal.crc32c(rt, data.unsafe_ptr(), len(data)))     # 0xE3069283
```

Grupos de la fachada (`src/tux_framework/api/hal.mojo`):

- **Ciclo de vida:** `discover(calibrate=False)`, `diagnose`, `device_count`,
  `has_gpu`, `calibrate(mut rt) -> CostModel`, `stats`,
  `telemetry_enabled(rt)`.
- **Offload inyectado:** `discover_with_gpu[G: GpuProvider](gpu, calibrate)`,
  `scale_f32_gpu[G: GpuBackend]`, `reduce_f32_gpu[G: GpuBackend]`.
- **Operadores CPU:** `scale_f32`, `map_f32`, `reduce_f32` (aceptan
  `cfg: Config = Config.auto()`; `n < 0` → `invalid_argument`; `n == 0` no-op).
- **CRC:** `crc`, `crc32c`, `crc_backend`, `has_crc_hw` (112 variantes en
  `tux_framework.crc`; delegan en la ruta HW/CLMUL/slicing8 con fallback).
- **Cripto:** `crypto_backend`, `has_aes_hw`, `has_vaes`, `has_vpclmulqdq`,
  `has_sha_hw`, `sha_backend`, `crypto_self_test`, `aes_key`,
  `aes_encrypt_block`/`aes_decrypt_block`, `aes_ecb_encrypt`/`decrypt`,
  `aes_ctr`, `aes_cbc_encrypt`/`decrypt`, `aes_gcm_encrypt`/`decrypt`,
  `sha256`/`sha384`/`sha512`, `hmac_sha256`/`hmac_sha512`, `random_bytes`,
  `Csprng`.

Ejemplo criptográfico mínimo (orden y firmas verificados en
`tests/integration/test_crypto_api.mojo`):

```mojo
import tux_framework.api.hal as hal
from tux_framework.crypto.params import CipherAlg

def ejemplo(rt, key_bytes: List[UInt8]) raises:
    print(hal.crypto_backend(rt), hal.crypto_self_test(rt))
    var k = hal.aes_key(CipherAlg.aes_128, key_bytes.unsafe_ptr(), 16)
    var iv = List[UInt8](length=16, fill=1)
    var pt = List[UInt8](length=64, fill=7)
    var ct = List[UInt8](length=64, fill=0)
    var back = List[UInt8](length=64, fill=0)
    hal.aes_ctr(rt, k, iv.unsafe_ptr(), pt.unsafe_ptr(), ct.unsafe_ptr(), 64)
    hal.aes_ctr(rt, k, iv.unsafe_ptr(), ct.unsafe_ptr(), back.unsafe_ptr(), 64)
```

## Configuración

```mojo
from contracts.config import Config
from contracts.placement import PlacementPolicy

var cfg = Config.auto()                # policy=auto, realtime=False, budget_ns=0
var timed = cfg.with_budget_ns(5000)   # devuelve copia
var rt_cfg = cfg.as_realtime()         # realtime=True, policy=staging
var staged = cfg.with_policy(PlacementPolicy.staging)
```

`Config` es inmutable por valor: cada `with_*`/`as_*` devuelve una copia.
`cfg.realtime = True` excluye el tier acelerador (offload no determinista) y
`cfg.budget_ns` activa la compuerta `wcet_exceeded` por slot resuelto.

## Errores tipados

`src/tux_framework_common/contracts/errors.mojo`:

```mojo
from contracts.errors import HalError, HalErrorKind

def ejemplo() raises:
    try:
        ...
    except HalError as error:
        if error.kind == HalErrorKind.invalid_argument:
            print("entrada invalida:", error)
        else:
            raise error^        # transferencia; HalError no es ImplicitlyCopyable
```

`HalErrorKind`: `not_found`, `not_supported`, `out_of_memory`,
`invalid_argument`, `device_fault`, `kat_failed`, `wcet_exceeded`, `timeout`,
`plugin_load_failed`. `HalError` es `Copyable, Writable` con campos
`kind`, `detail: String`, `device: Int32`.

Reglas:

- Valida argumentos en la frontera pública y lanza `HalError`, nunca `abort`
  (salvo invariante rota, p. ej. `DispatchTable.resolve` sin `freeze()`).
- Un adaptador de backend degrada devolviendo `False`/`Optional` o lanzando
  `HalError`; `api/hal.mojo` decide el siguiente tier.
- No dejes escapar errores no tipados (`Path.read_text`, `Int(String)`):
  conviértelos en `HalError` como hace `plugin/loader.mojo`.
- Al re-lanzar un error capturado usa `raise error^` o `.copy()`.
- En `exec`, las tareas devuelven `TaskResult` tipado y el watchdog mapea
  `timeout`/`wcet_exceeded`; `runtime.quarantine_device` degrada el backend.

## Diseñar o modificar API pública

1. Mantén el mínimo conjunto de firmas; no añadas parámetros opcionales sin uso
   real. Usa `enum` para dominios cerrados y `Optional`/`match`/`guard`.
2. Elige bien el componente (`tux_framework_common`, `tux-framework` o `tux_framework_gpu`) y no
   rompas el grafo acíclico ni la frontera de corrutinas
   (`mojo-tux-framework-async`).
3. Documenta la excepción con `raises HalError` y su `HalErrorKind` en docstring.
4. Actualiza en el mismo cambio:
   - `BUILD.toml` del componente y `__init__.mojo` si es re-export;
   - `tests/unit` o `tests/integration` cubriendo camino feliz y error;
   - `docs/MANUAL-DESARROLLO-tux-framework.md`, `docs/MANUAL-FUNCIONALIDADES-tux-framework.md`,
     la sección de la especificación y `.trae/rules/arquitectura-tux-framework.md`;
   - `tools/ci/check_traceability.py` si añades una ruta requerida nueva.
5. Nombres (Anexo B): tipos `PascalCase`, enums `snake_case`, funciones
   `snake_case`, constantes `MAYÚSCULAS`, traits `PascalCase` sin prefijo.
6. **Verificación post-cambio:** tras completar cualquier alta/actualización, ejecutar:
   - `pixi run check` (4 compuertas verdes)
   - `pixi run test-modes` (3 modos validados)
   - Revisar que las nuevas rutas estén en `check_traceability.py`
