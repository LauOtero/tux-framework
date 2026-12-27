---
name: mojo-tux-framework-dispatch
description: Dispatch determinista de tux-framework con tabla congelada, OpId, Tier, CostModel, fusion y KSC con comptime match. Usala al anadir operaciones, kernels, umbrales o resolver el plan de ejecucion.
---

# Dispatch determinista, CostModel, fusión y KSC

Todo vive en `src/tux_framework/dispatch/` del componente `tux-framework` (`-I src` +
`-I src/tux_framework_common` para `contracts.*`).

## Piezas

| Archivo | Tipo | Función |
|---|---|---|
| `src/tux_framework/dispatch/table.mojo` | `OpId`, `Tier`, `DispatchSlot`, `DispatchTable` | plan congelado y cuarentena |
| `src/tux_framework/dispatch/cost.mojo` | `CostModel` | umbral de rentabilidad |
| `src/tux_framework/dispatch/specialization.mojo` | `scale_impl`, `scale_f32_dispatch` | Kernel Specialization Cache |
| `src/tux_framework/dispatch/fusion.mojo` | `fuse_map2`, `fuse_scale_bias`, `fuse_scale_bias_gpu`, `op_scale_f32`, `op_bias_f32` | fusión de operadores |
| `src/tux_framework/dispatch/registry.mojo` | `KernelRegistry`, `KernelSpec` | metadatos de WCET/capacidades |

`OpId`: `map_f32`, `reduce_f32`, `crc32c`, `crc`, `infer`, `generic`.
`Tier`: `software` (rank 0), `cpu_simd` (rank 1), `accelerator` (rank 2).
`MAX_SLOTS = 16`.

## Tabla congelada

```mojo
from contracts.domain import BackendId
from tux_framework.dispatch.table import DispatchSlot, DispatchTable, OpId, Tier

def plan():
    var table = DispatchTable()
    table.add(DispatchSlot(OpId.map_f32, Tier.software, BackendId.software, 0, 0, True))
    table.add(DispatchSlot(OpId.map_f32, Tier.cpu_simd, BackendId.cpu_simd, 0, 0, True))
    table.add(DispatchSlot(OpId.map_f32, Tier.accelerator, BackendId.cuda, 16384, 0, True))
    table.freeze()
    print(table.resolve(OpId.map_f32, 1024).tier == Tier.cpu_simd)      # True
    print(table.resolve(OpId.map_f32, 65536).tier == Tier.accelerator)  # True
```

`resolve(op, elems)` (marcado `@inline(.always)`, sin asignaciones):

1. Elige el slot habilitado con **mayor tier** cuyo `threshold <= elems`.
2. Si ninguno cumple umbral, elige el **menor tier** habilitado para la op
   (excluye `accelerator`).
3. Si no hay slots, devuelve el fallback universal `software`.
4. Si la tabla no está congelada, `abort` con mensaje explícito.

`resolve_with_config(op, elems, cfg)`:

- Respeta `cfg.prefer` (backend concreto si está habilitado y cumple umbral) y
  `cfg.realtime` (excluye `Tier.accelerator` por no ser determinista).
- Los slots cuarentenados (`enabled=False`) nunca se seleccionan.

Cuarentena y consulta: `quarantine_backend(backend)`, `quarantine_tier(tier)`,
`enabled_count(op)`, `is_frozen()`, `len()`.

Reglas:

- Solo `_build_table()` en `core/runtime.mojo` añade slots; la tabla se congela
  antes de devolver el `Runtime`.
- `resolve` no consulta capacidades ni sistema de archivos; nunca asigna memoria.
- `DispatchSlot` campos: `op`, `tier`, `backend`, `threshold`, `wcet_ns`, `enabled`.
- `Runtime.quarantine_device(dev_id)` desactiva los slots del backend afectado
  (vía `DispatchTable.quarantine_backend`) para degradar sin `abort`.

## Modelo de coste

`CostModel.calibrated()` (`cpu_bw_mb_s=20000`, `accel_bw_mb_s=300000`,
`link_mb_s=12000`, `launch_us=10`, `sync_us=5`).

`break_even_elements(bytes_per_elem=4)` aplica:

```
T_cpu(n)   = n*bpe / B_cpu
T_accel(n) = 2*n*bpe / B_link + n*bpe / B_accel + L_launch + L_sync
```

Si `1/B_cpu - 1/B_accel - 2/B_link <= 0` (staging no compensa), devuelve el
**default conservador 16384**. Si hay ventaja, calcula el cruce con enteros y
lo limita a `[1024, 1048576]`. `measure_empirical`/`hal.calibrate(rt)` ajustan
los parámetros con medición real (`discover(calibrate=True)`). Los umbrales se
almacenan por slot en `DispatchSlot.threshold`; no uses constantes fijas
dispersas en la fachada.

## KSC (Kernel Specialization Cache)

`specialization.mojo` es el punto único de selección por ancho SIMD:

```mojo
from std.algorithm.functional import vectorize
from std.builtin.inline_level import InlineLevel
from std.memory import ImmPointer, MutPointer
from std.sys.info import simd_width_of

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

def scale_f32_dispatch(
    src: ImmPointer[Float32, _], dst: MutPointer[Float32, _],
    n: Int, factor: Float32,
):
    comptime width = simd_width_of[DType.float32]()
    comptime match width:
        case 16: scale_impl[.always, 16, 2](src, dst, n, factor)
        case 8:  scale_impl[.always, 8, 4](src, dst, n, factor)
        case 4:  scale_impl[.always, 4, 4](src, dst, n, factor)
        case _:  scale_impl[.always, 1, 1](src, dst, n, factor)
```

Detalles Mojo 1.3 obligatorios:

- Los punteros son register-passable: captúralos como `imm` en el closure
  (`{mut dst}` falla en compilación).
- `vectorize` gestiona el resto con iteraciones de ancho decreciente.
- `@inline(.always)`/`.never` con `InlineLevel`; nunca `@always_inline`.
- No ramifiques por ancho en runtime: usa `comptime match`.
- Si añades un brazo nuevo, añade KAT (`test_dispatch_kat.mojo`) y comparativa
  en `bench_simd.mojo`.

## Fusión de operadores (`fusion.mojo`)

- `fuse_map2` (dos operadores sobre `src` en una pasada),
  `fuse_scale_bias` y `fuse_scale_bias_gpu[G: GpuBackend]` (escala + sesgo en
  una sola pasada, vía CPU SIMD o backend GPU inyectado), con kernels
  `op_scale_f32[w]`/`op_bias_f32[w]`.
- Usa la fusión para reducir tráfico de memoria y lanzamientos; mide con
  benchmark antes de generalizar.

## Registro de kernels

```mojo
from contracts.capabilities import CapabilitySet
from tux_framework.dispatch.registry import KernelRegistry, KernelSpec
from tux_framework.dispatch.table import OpId

var registry = KernelRegistry()
registry.register(KernelSpec(OpId.map_f32, CapabilitySet(CapabilitySet.AVX2), 1200))
var spec = registry.find(OpId.map_f32)
print(spec.required_caps.has(CapabilitySet.AVX2), spec.wcet_ns)
```

## Recetario: añadir operación

1. Añade el caso a `OpId` (`dispatch/table.mojo`).
2. Implementa referencia escalar y SIMD en `backend/cpu_simd.mojo` (con
   fallback portable y sin ramas de ISA en caliente).
3. Añade brazo KSC en `dispatch/specialization.mojo` si hay ancho variable.
4. Añade slot CPU en `_build_table()` (`core/runtime.mojo`).
5. Si hay acelerador, añade slot con `threshold = cost.break_even_elements(bpe)`
   (considera `cfg.realtime` y la cuarentena).
6. Expón la función en `api/hal.mojo` (y re-exporta si procede).
7. Añade KAT en `tests/kat/`, integración en `tests/integration/` y benchmark
   en `tests/benchmark/` si toca rendimiento.
8. Verifica: `pixi run check && pixi run test` y
   `pixi run mojo run -I src/tux_framework_common -I src -I . tests/benchmark/bench_dispatch.mojo`.
9. Actualiza `MANUAL-*`, especificación y `.trae/rules/arquitectura-tux-framework.md`.
