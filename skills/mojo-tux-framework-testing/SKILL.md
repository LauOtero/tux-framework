---
name: mojo-tux-framework-testing
description: Pruebas de tux-framework con TestSuite, suites unit, kat, integration, constant_time, conformance, arch y performance, modos, fixtures y compuertas CI. Usala al escribir tests, KAT o ejecutar validaciones.
---

# Pruebas y validación de tux-framework

## Estructura actual (54 suites + 3 modos + 7 benchmarks)

| Carpeta | Objetivo | Archivos |
|---|---|---|
| `tests/unit/` (25) | Unidades por módulo | `test_tux-framework`, `test_domain`, `test_capabilities`, `test_memory`, `test_dispatch_table`, `test_async`, `test_corert`, `test_crc_engine`, `test_crypto_engine`, `test_hwcaps`, `test_phase1_control`, `test_csprng_stats`, `test_common`, `test_concurrency`, `test_executor`, `test_gpu_native`, `test_ipc_shm`, `test_power_probe`, `test_power_tuning`, `test_raw_l2`, `test_rt_clock`, `test_rt_policy`, `test_storage_resilience`, `test_tdma`, `test_wire_codec` |
| `tests/kat/` (6) | Known Answer Tests | `test_crc_kat`, `test_crc_catalog_kat`, `test_dispatch_kat`, `test_aes_kat`, `test_sha_kat`, `test_drbg_kat` |
| `tests/integration/` (12) | Integración de capas/fachada | `test_fallback`, `test_cache_and_infer`, `test_cross_backend`, `test_phase3_gpu`, `test_phase3_engine`, `test_zerocopy`, `test_telemetry`, `test_crypto_api`, `test_crypto_ext_api`, `test_command_graph`, `test_fusion_pool`, `test_tux_framework_gpu_standalone` |
| `tests/constant_time/` (4) | Independencia de tiempo | `test_constant_time`, `test_crc_engine_ct`, `test_crypto_ct`, `test_executor_jitter` |
| `tests/conformance/` (1) | Conformidad de plugins | `test_plugin_conformance` |
| `tests/arch/` (5) | Sondas por arquitectura/topología | `test_x86`, `test_arm`, `test_riscv`, `test_apple`, `test_topology` |
| `tests/performance/` (1) | Aislamiento modular (sin MAX) | `test_modular_overhead` |
| `tests/modes/` (3) | Modos de uso del framework | `test_mojo_only`, `test_max_only`, `test_combined` |
| `tests/benchmark/` (7) | Rendimiento (no fallan por cifras) | `bench_dispatch`, `bench_simd`, `bench_offload`, `bench_crc`, `bench_crypto`, `bench_gpu_persistent`, `bench_async` |
| `tests/fixtures/` | Datos de entrada | cpuinfo/compatible (`apple`, `rk3588`, `riscv`, `loongarch`, `x86_sse42`, `x86_aes`), manifiestos de plugin inválidos, modelos `.mef` |

Notas:

- `tests/integration/test_phase3_engine.mojo` se compila y ejecuta **AOT**
  (`mojo build`) porque `libmax` es incompatible con el JIT;
  `tests/integration/test_telemetry.mojo` se ejecuta con
  `-Dtux_framework_TELEMETRY=true`; `scripts/run-tests.sh` aplica ambos tratamientos.
- `test_tux-framework` verifica que sin flag `Telemetry` ocupa 0 bytes; `test_zerocopy`
  cubre DMA-BUF/UMA; `test_command_graph` el replay FIFO; `test_topology` las
  sondas nativas; `test_fusion_pool` fusión/pool; `test_executor` el motor
  asíncrono (reactor, anillo, bitsets, watchdog, cuarentena, `constant_time`,
  replay, `coro_ops`).
- **Módulos nuevos:**
  `test_raw_l2` cubre `RawL2Backend` (`none`/`af_packet`/`bpf`), fallos de
  `open` con `HalError`, layout `bpf_next_record` (word-align Darwin) e
  `interface_mac`/`link_bps`/`raw_l2_available`;
  `test_tdma` cubre `TokenBucket` (recarga `UInt128`, `try_consume`,
  `occupancy_percent`, `reset`) y `TdmaCycle` (fase por ventana sin división,
  `window_at`/`window_remaining_ns`, ventanas inválidas);
  `test_storage_resilience` cubre `record_crc` (CRC-32C de `seq_le8||payload`),
  `WalWriter` (append, `fsync` por lotes, replay tras truncado) y golden image
  (`golden_save`/`golden_load`/`golden_crc`, `tmp`+`fsync`+`rename`, detección
  de corrupción).

## Patrón `TestSuite`

```mojo
from std.testing import TestSuite, assert_equal, assert_true

def test_ejemplo() raises:
    assert_equal(2 + 2, 4)
    assert_true(true)

def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
```

- Marca `raises` en cada `test_*`: `assert_equal`/`assert_true` pueden lanzar.
- Para comprobar un error lanzado sin `assert_raises`:

```mojo
var raised = false
try:
    _ = funcion_que_falla()
except HalError as error:
    raised = error.kind == HalErrorKind.invalid_argument
assert_true(raised)
```

- No uses `List[T].sort()` (no existe); ordena manualmente si lo necesitas.
- Evita nombres reservados como `ref`; usa `expected`, `resultado`.
- Para pruebas de espera/atómicos usa `unsafe_stack_allocation` y variables
  locales capturadas (evita aliasing sobre `Array` local).

## Ejecutar

```bash
pixi run test        # ./scripts/run-tests.sh (54 suites; compila el driver C23 antes)
pixi run test-modes  # ./scripts/run-modes.sh (3 modos + aislamiento estático)

# Suite individual (incluye completos; run-tests usa los mismos):
pixi run mojo run -I src/tux_framework_common -I src/tux_framework_gpu -I src -I . tests/unit/test_executor.mojo

# Suite AOT (libmax) y telemetría:
pixi run mojo build -I src/tux_framework_common -I src/tux_framework_gpu -I src -I . \
  -o build/tests/test_phase3_engine tests/integration/test_phase3_engine.mojo
build/tests/test_phase3_engine
pixi run mojo run -I src/tux_framework_common -I src/tux_framework_gpu -I src -I . \
  -Dtux_framework_TELEMETRY=true tests/integration/test_telemetry.mojo
```

Vía servidor MCP (`mojo_server.py`): `run_tests` admite `category`
(`unit`, `kat`, `integration`, `constant_time`, `conformance`, `arch`,
`performance`) o `file`; usa los cuatro include paths del perfil, `-O3`, el
build AOT de `test_phase3_engine` y `-Dtux_framework_TELEMETRY=true` en
`test_telemetry`; `includes` permite sobrescribirlos.

## KAT obligatorios

- Toda operación o backend nuevo requiere KAT con vectores verificados.
- CRC-32C: `"123456789"` → `0xE3069283` (`3808858755`), `""` → `0`,
  `"The quick brown fox jumps over the lazy dog"` → `0x22620404`,
  `init=0xFFFFFFFF, xorout=0` → `0x1CF96D7C` para `"123456789"`.
- Catálogo CRC: `tests/kat/test_crc_catalog_kat.mojo` (117 pruebas) verifica las
  112 variantes de `tools/crcgen/crc_catalog.csv` contra su `check` oficial;
  `catalog.mojo` y la suite se regeneran con `tools/crcgen/generate_mojo_crc.py`.
- Cripto: `test_aes_kat`, `test_sha_kat`, `test_drbg_kat` (NIST/RFC) y
  `hal.crypto_self_test(rt)`; `test_crypto_engine` y `test_crc_engine` validan
  slicing/plan/HW condicional y equivalencia CLMUL/AVX2 para todas las
  variantes; en host sin HW solo se ejercita el fallback.
- KSC: `scale_f32_dispatch` coincide con `scale_f32_scalar` para longitudes
  0..39 y una grande (`test_dispatch_kat.mojo`); `CostModel` se prueba en
  `test_cost_model_kat`.
- Si añades un acelerador o capability, añade prueba cruzada condicional en
  `tests/integration/test_cross_backend.mojo` (compara con `cpu_simd`/referencia).
- Sondas ARM/RISC-V/LoongArch/Apple y parsers de `hwcaps`/`topology`/`power`
  se prueban con fixtures; no dependas de hardware real. `test_x86` guardado con
  `comptime if CompilationTarget.is_x86()`.

## Tiempo constante

`tests/constant_time/`:

- Objetivo de la especificación: `p99 - p50 < 1 %` para CRC/cripto/executor.
- `test_constant_time.mojo`, `test_crc_engine_ct.mojo`, `test_crypto_ct.mojo`:
  en host compartido el wall-clock tiene ruido; la prueba operativa compara
  **mínimo y mediana** de lotes sobre dos contenidos (ceros y pseudoaleatorio) y
  exige coincidencia < 1 %; además imprime `p99`.
- `test_executor_jitter.mojo`: mide `wait_slot` con `LatencyHistogram` en modo
  `constant_time` (2048 muestras) y comprueba `p99 >= p50`, `wcet >= p99` y
  `p99 <= p50*8 + 2000`; medido jitter 0 % en aislado (~25 % en host
  compartido).
- Gate estricto en entorno aislado:

```bash
taskset -c 0 pixi run mojo run -I src/tux_framework_common -I src -I . \
  tests/constant_time/test_constant_time.mojo
```

  (idealmente con prioridad en tiempo real vía `rt/policy`).
- Nunca debilites la prueba ni propagues datos que eviten la inequidad; si un
  algoritmo introduce ramas dependientes de datos, corrígelo.

## Modos de uso (`pixi run test-modes`)

`scripts/run-modes.sh` comprueba estáticamente que `tux-framework`/`tux_framework_common` no
importan `max.*` ni `tux_framework_common`/`tux_framework_gpu` importan `tux-framework`, y ejecuta:

- Mojo-only: `-I src/tux_framework_common -I src tests/modes/test_mojo_only.mojo`
- MAX-only: `-I src/tux_framework_common -I src/tux_framework_gpu tests/modes/test_max_only.mojo`
- Combinado: `-I src/tux_framework_common -I src/tux_framework_gpu -I src tests/modes/test_combined.mojo`

## Compuertas CI

```bash
pixi run check
```

Ejecuta:

1. `tools/ci/check_no_malloc.py`: prohíbe
   `malloc/calloc/realloc/free/aligned_alloc/posix_memalign` en `src/`,
   `plugins/` y `sdk/include/`.
2. `tools/ci/check_abi_versions.py`: versión ABI coherente entre
   `driver_abi.mojo`, `tux_framework_abi.h` y `plugins/*/plugin.toml`.
3. `tools/ci/check_traceability.py` (**160 rutas**): rutas requeridas (incluye
   `tools/ci/migrate_async_tokens.py`), imports resueltos, aislamiento modular
   entre componentes, ausencia de sintaxis obsoleta (`fn`, `UnsafePointer`,
   `@always_inline`, `@noinline`, `@parameter`, `__del__`, `InlineArray`) y
   **frontera de corrutinas** (solo código real: `__async`/`__await`/`Coroutine`
   y futuros `async def`/`await` confinados a `exec/{executor,coro_ops}.mojo`,
   marca `[FRONTERA DE MIGRACIÓN]` obligatoria en `coro_ops.mojo`, sin tokens en
   `executor.mojo` ni sintaxis mixta).
4. `tools/ci/check_selective_compile.py`: compila `examples/map_cpu.mojo` con
   `--emit llvm -O3` y exige los símbolos usados (`discover`, `diagnose`,
   `scale_f32`, `reduce_f32`) y la ausencia de subsistemas no referenciados
   (cripto, CRC, IPC, wire, executor, GPU nativa, política RT, FEC, plugins,
   UDS).

Vía MCP: `run_checks` ejecuta las tres compuertas y además compila
`plugins/example/csrc/driver_shim.c` con C23 estricto.

## Antes de cerrar un cambio

1. `pixi run check`.
2. `pixi run test` (54 suites) y `pixi run test-modes` (o categorías afectadas +
   una pasada completa si tocas núcleo).
3. `pixi run build && pixi run sdk` si tocas C, ABI o ejemplos.
4. Benchmarks si tocas rendimiento (`establece cifras antes/después`).
5. Actualiza fixtures/tests, `docs/`, `.trae/rules/arquitectura-tux-framework.md` y
   aplica el checklist de máximo aprovechamiento (`arquitectura-tux-framework.md` §3).
