---
name: mojo-tux-framework-performance
description: Rendimiento y WCET de tux-framework con benchmarks, matriz de medicion, presupuestos de dispatch, KSC, motor asincrono, tiempo real y calibracion del CostModel. Usala al optimizar, medir tiempos o validar peor caso.
---

# Rendimiento, WCET y medición

## Presupuestos y mediciones de referencia

| Operación | Presupuesto / medición |
|---|---|
| `DispatchTable.resolve` | presupuesto ≤ 5 µs/op; medido ~8 ns/op sin asignaciones |
| `scale_f32` KSC vs escalar | ~63 GB/s vs ~16–22 GB/s (speedup 2,9–4×) |
| `scale_f32` GPU vía staging | ~5,4 ms vs ~0,6 ms CPU para 1M Float32 |
| `discover()` | presupuesto de especificación ≤ 50 ms; sin consultas al sistema en caliente |
| Tiempo constante CRC/cripto | objetivo `p99 - p50 < 1 %` en entorno aislado |
| Jitter del planificador | `p99 - p50 < 1 %` realtime; medido 0 % en `constant_time` (host compartido ~25 %) |
| Submit asíncrono (`HalExecutor`) | objetivo ≤ 15 ns/op; medido ~13 ns/op (lotes de 64) |
| Huella del anillo | 64 ranuras → 4 KiB (64 B) / 8 KiB (128 B Apple Silicon) |
| CRC-32C hardware vs software | HW ~7–23 GB/s; slicing-by-16 ~2,05–2,09 GB/s; bitwise ~0,06 GB/s |
| Familias CRC CLMUL vs software | 3,7–127× software; umbrales 16 B / 32 B (ancho > 32) / 1024 B (slicing-by-16) |
| Cripto (AES-GCM/CTR, SHA-2, HMAC) | cifras y metodología en `docs/CRYPTO-PERFORMANCE-REPORT.md` |
| `net/raw_l2` (`RawL2Socket`) | 64 B por socket en Linux (32 KiB de `bpf_buf` solo se asignan al abrir `/dev/bpf*` en macOS); `send_at` usa `SO_TXTIME` con `SCM_TXTIME` y degrada a envío inmediato sin bloqueo; `recv` acotado por `poll(2)` |
| `rt/tdma` | `TokenBucket.refill` con aritmética `UInt128` (sin overflow ni FPU) y `TdmaCycle.phase_ns` sin división; coste constante O(1) portable |
| `storage/resilience` | CRC-32C sobre `tux_framework/crc`; WAL con `fsync` por lotes (no por registro); golden image con `tmp`+`fsync`+`rename` |

Los valores son orientativos y dependen del host; lo importante es no degradar
los contratos de la especificación (§13, §15) sin justificarlo con mediciones.

## Matriz de benchmarks (`tests/benchmark/`, 7 archivos)

```bash
pixi run bench    # tools/bench/run_matrix.py
# Ejecución individual (incluye completos para componentes comunes/GPU):
pixi run mojo run -I src/tux_framework_common -I src/tux_framework_gpu -I src -I . tests/benchmark/bench_dispatch.mojo
pixi run mojo run -I src/tux_framework_common -I src -I . tests/benchmark/bench_simd.mojo
pixi run mojo run -I src/tux_framework_common -I src/tux_framework_gpu -I src -I . tests/benchmark/bench_offload.mojo
pixi run mojo run -I src/tux_framework_common -I src -I . tests/benchmark/bench_crc.mojo
pixi run mojo run -I src/tux_framework_common -I src -I . tests/benchmark/bench_crypto.mojo
pixi run mojo run -I src/tux_framework_common -I src/tux_framework_gpu -I src -I . tests/benchmark/bench_gpu_persistent.mojo
pixi run mojo run -I src/tux_framework_common -I src -I . tests/benchmark/bench_async.mojo
```

Todas las compilaciones (scripts, `run_matrix.py` y CI) fijan `-O3` explícito
(nivel 3, máximo de Mojo 1.3). Mojo elabora en programa completo y solo emite
el código alcanzable desde `main`; `tools/ci/check_selective_compile.py` lo
verifica en `pixi run check`.

Qué mide cada uno:

- `bench_dispatch`: 1M resoluciones con entrada dependiente del reloj para
  evitar plegado del bucle; imprime ns/op y verifica el presupuesto de 5 µs.
- `bench_simd`: KSC (`scale_f32_dispatch`) frente a `scale_f32_scalar` con
  calentamiento y `checksum` para mantener vivo el cálculo.
- `bench_offload`: GPU MAX frente a CPU y ruta transparente; informa si el
  offload es rentable.
- `bench_crc`: hardware (SSE4.2/ARM CRC32 dual/multistream), slicing-by-16,
  tabla y bitwise en 64 B–1 MiB, más familias de protocolo con plan detectado
  (`hardware`/CLMUL 4 cadenas) vs software; `keep()` + `llvm.readcyclecounter`
  para ns/op, ciclos TSC/op, GB/s y B/ciclo (mediana/p99).
- `bench_crypto`: AES-GCM/CTR/CBC, SHA-256/384/512 y HMAC en rutas hardware y
  software (metodología y resultados en `docs/CRYPTO-PERFORMANCE-REPORT.md`).
- `bench_gpu_persistent`: cadena de mapas persistentes en VRAM/UMA frente a
  staging host (`DeviceTensor`/`GpuSession`).
- `bench_async`: submit del anillo (lotes de 64, objetivo ≤ 15 ns/op), poll +
  reap, resolución de bitset (`first_set_bit`/`popcount64`), huella
  `size_of[TaskRingBuffer]()` y `wait_slot` con `LatencyHistogram`
  (p50/p99/wcet/jitter).

## Medir sin mentir

- **Evita DCE**: el compilador puede eliminar bucles puros. Usa una semilla
  runtime (`perf_counter_ns()`), acumula un checksum e imprímelo.
- **Calienta** antes de medir (caché/instrucciones) y repite lotes; reporta
  mínimo/mediana/p99.
- **No midas `discover()` dentro del bucle**: es inicialización, no ruta caliente.
- **Determinismo**: usa `taskset -c 0` para medición de un núcleo; para tiempo
  constante combínalo con prioridad en tiempo real (`rt/policy`).
- **Métricas deterministas**: `perf stat`/`perf record`, `callgrind` (`Ir`) y
  `perf_counter_ns` según el caso; documenta método y host.
- **Cuidado con host compartido**: p99 de wall-clock puede reflejar
  planificación; para contenido usa mínimo/mediana como en `test_constant_time`.
- **Tiempo real**: mide con `rt/fastclock` (`TscClock`, `LatencyHistogram`
  p50/p99/wcet, `Watchdog`) y valida el jitter en
  `tests/constant_time/test_executor_jitter.mojo`.

## KSC y especialización

- La optimización SIMD se hace en `src/tux_framework/dispatch/specialization.mojo`
  con `comptime match width`, `vectorize` y `@inline(policy)`; nunca añadas
  ramas por ancho en runtime.
- El closure captura punteros como `imm`; la mutabilidad del pointee la da
  `MutPointer`.
- `vectorize` de `std.algorithm.functional` gestiona restos con iteraciones de
  ancho decreciente; `unroll_factor` es parámetro de compilación.
- Si añades un brazo nuevo, añade caso en `scale_f32_dispatch`, KAT en
  `tests/kat/test_dispatch_kat.mojo` y comparativa en `bench_simd.mojo`.
- Fusiona operadores (`dispatch/fusion.mojo`) para reducir pasadas de memoria;
  usa `BufferPool`/zero-copy para eliminar staging evitable.

## `CostModel` y umbral

`src/tux_framework/dispatch/cost.mojo`:

- `break_even_elements()` usa `T_cpu(n)` y `T_accel(n)` con
  `L_launch + L_sync`; si `1/B_cpu - 1/B_accel - 2/B_link <= 0`, devuelve el
  **default conservador 16384**.
- Si cambias las constantes de `calibrated()`, justifica con mediciones reales y
  actualiza `tests/kat/test_dispatch_kat.mojo` (`test_cost_model_kat`).
- Los umbrales se almacenan por slot en `DispatchSlot.threshold`; no uses
  constantes fijas dispersas en la fachada.

## WCET y tiempo real

- Registra presupuestos en `DispatchSlot.wcet_ns` y `KernelRegistry`/`KernelSpec`.
- `HalErrorKind.wcet_exceeded` y `TaskResult.wcet_exceeded` señalan presupuesto
  vencido; `HalExecutor` aplica watchdog (`deadline_cycles`) y distingue
  `timeout` (normal) de `wcet_exceeded` (realtime).
- `HalExecutor.create(rt)` reserva afinidad a P-Core si
  `CapabilitySet.HYBRID_CORES` (`realtime_cpu_hint`) y expone localidad NUMA
  (`numa_node_hint`, `device_numa_node`); en modo `constant_time` fuerza FIFO
  sin park.
- Herramientas del repo: `tools/wcet/wcet_check.py`,
  `tools/wcet/wcet_validator.py`; no las elimines sin sustituto.
- PGO/BOLT/Propeller: aplícalas solo si el toolchain del entorno las soporta,
  documenta flags y valida con benchmarks y KAT tras cada recompilación.

## Flujo de optimización

1. Mide con un benchmark reproducible; identifica tier y cuellos de botella.
2. Optimiza en el punto único correcto (sonda, KSC, backend, coste, reactor).
3. Verifica KAT y equivalencia con la referencia escalar/CPU.
4. Reejecuta benchmark y `tests/constant_time` si tocas CRC/cripto/exec.
5. Ejecuta `pixi run check && pixi run test && pixi run test-modes`;
   si toca C/ABI/ejemplos, `pixi run build && pixi run sdk`.
6. Documenta cifras, impacto en determinismo, alineación (64/128 B) y WCET, y
   actualiza `MANUAL-*`, `ESPECIFICACION`, `MODULARIZACION-tux-framework.md` y
   `.trae/rules/arquitectura-tux-framework.md`.
