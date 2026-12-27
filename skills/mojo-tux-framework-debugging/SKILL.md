---
name: mojo-tux-framework-debugging
description: Diagnostico y depuracion de fallos en tux-framework y Mojo 1.3 con diagnose, errores frecuentes, run_checks, mojo debug y aislamiento de backend. Usala cuando algo no compila o falla.
---

# Diagnóstico y depuración en tux-framework

## Flujo de diagnóstico

1. **Reproduce** con la suite o ejemplo mínimo usando los include paths
   completos:

   ```bash
   pixi run mojo run -I src/tux_framework_common -I src/tux_framework_gpu -I src -I . tests/<categoria>/test_x.mojo
   ```

   o vía MCP `run_tests`/`mojo_run` (el MCP usa los cuatro include paths del
   perfil tux-framework por defecto; `includes` permite sobrescribirlos).
2. **Ejecuta compuertas**: `pixi run check` o MCP `run_checks` (malloc, ABI,
   trazabilidad 160 rutas + frontera async, C23). Ejecuta `pixi run test-modes`
   si sospechas de un import cruzado entre componentes.
3. **Inspecciona el runtime**:

   ```mojo
   import tux_framework.api.hal as hal

   def main() raises:
       var rt = hal.discover()
       print(hal.diagnose(rt))
       print("devices:", hal.device_count(rt), "gpu:", hal.has_gpu(rt))
       print("crc hw:", hal.has_crc_hw(rt), "aes hw:", hal.has_aes_hw(rt),
             "vaes:", hal.has_vaes(rt), "sha hw:", hal.has_sha_hw(rt))
   ```

   Revisa `os`, `kind`, `backend`, `simd_bytes`, `cache_line` y `caps`. Si falta
   un acelerador, comprueba las sondas de `_probe_accelerators()` y
   `_discover_cpu()` en `core/runtime.mojo` (`/dev/nvidia0`,
   `/proc/driver/nvidia/version`, `/dev/kfd`, `/dev/dri/renderD128`,
   `/dev/davinci0`, `/dev/bm-tpu0`, `/dev/accel/accel0`, `/sys/class/fpga*`,
   `/dev/fastrpc-*`), y los parsers de `sys/hwcaps.mojo`, `sys/topology.mojo`,
   `sys/power.mojo` con sus fixtures.
4. **Aísla el backend**:
   - En modo combinado, `create_session().available()`/`gpu_available()` indican
     si la GPU MAX es utilizable; llama a `hal.scale_f32`/`hal.reduce_f32`
     (CPU) o `hal.scale_f32_gpu(rt, gpu, ...)` (GPU) y compara con
     `tests/integration/test_cross_backend.mojo`.
   - `has_gpu(rt)` puede ser `True` sin GPU ejecutable (host MAX sin
     dispositivo); el fallo real aparece en `DeviceTensor`/`GpuSession`.
   - `rt.table.resolve_with_config(...)` muestra el tier elegido; los slots con
     `enabled=False` son cuarentenados.
5. **Comprueba errores tipados**: captura `HalError` y mira `kind`/`detail`;
   en `exec` mira `TaskState`/`TaskResult` (`state_of`, `result_code_of`).
6. **Si es tiempo real/latencia**: revisa `rt/policy` (`detect_kernel_rt`,
   `effective_mode`, `bind_rt` degradado), `LatencyHistogram` (p50/p99/wcet) y
   `HalExecutor.realtime_cpu_hint()`/`numa_node_hint()`; en macOS `pin_to_cpu`/
   `pin_to_cpus` lanzan `not_supported` y `mlock_all` devuelve `-1` (comportamiento esperado).

## Errores frecuentes del compilador (Mojo 1.3)

| Error | Causa | Solución |
|---|---|---|
| `module 'contracts' / 'memory' / 'integrity' not found` | Falta `-I src/tux_framework_common` | Añadir include del componente común |
| `module 'tux-framework' not found` | Falta `-I src` | Añadir `-I src` (+ `src/tux_framework_common`) |
| `module 'facade' / 'runtime' / 'operators' not found` | Falta `-I src/tux_framework_gpu` | Añadir `-I src/tux_framework_gpu` (+ `src/tux_framework_common`) |
| `value of type 'X' cannot be implicitly copied, it does not conform to 'ImplicitlyCopyable'` | Struct con `String`/`Array`/`AesKey` | Transferir con `^` o `.copy()`; no añadir `ImplicitlyCopyable` con `Array`/`String` |
| `cannot materialize comptime value of type 'Array[...]' to runtime` | Iterar `comptime DT_RULES` en runtime | `comptime for rule in DT_RULES` |
| `register passible value 'dst' can not be captured by 'mut'` | Closure capturando puntero | Capturar como `imm` (`{imm dst, imm src, factor}`) |
| `unqualified access to struct parameter 'T'` | Campo/firma de struct parametrizado | Usar `Self.T` |
| `trait method with a return type must not use 'pass'` | Método requerido de trait | Cuerpo `...` |
| `cannot call function that may raise in a context that cannot raise` | `Int(String)`, `assert_*`, `Path.read_text` | Marcar `raises` o envolver en `try/except` |
| `constraint failed: Int and UInt do not conform to DevicePassable` | Escalar de kernel GPU | Usar `Int32`/`Uint32`/`Float32` |
| `"List[Int]" value has no attribute "sort"` | API ausente | `Array` fijo u ordenación manual |
| `unexpected token in expression` en `var ref = ...` | `ref` es palabra reservada | Renombrar variable |
| `use of unknown declaration 'size_of'` | Falta import | `from std.sys import size_of` |
| `use of unknown declaration 'false'` | Bool mal escrito en Mojo 1.3 | Usar `False`/`True` |
| `cannot implicitly convert 'Int' value to 'Int32'` | Parámetro/tipo estrecho | Cast explícito `Int32(...)` o cambiar tipo local a `Int` |
| `invalid use of mutating method on rvalue of type 'Event'` | `Event.from_atomic_addr(addr).signal()` | Guardar en variable local y llamar `.signal()` |
| `unable to locate module 'std'` al lanzar `.pixi/.../bin/mojo` | Falta `MODULAR_HOME` | Usar `pixi run mojo ...` o MCP |
| `unreachable; previous cases cover every value` | `case _` en `match` exhaustivo de enum | Eliminar el caso `_` |
| `existing function with conflicting signature` en `external_call["open"/"read"/"write"]` (p. ej. `arm64-apple-macos14`) | Dos módulos declaran la misma función FFI con firma distinta (p. ej. `open` de 2 vs 3 args o `num_fixed_args` distinto) | Unificar aridad/tipos en todo el programa o usar símbolo alternativo (`openat` para `/dev/bpf*` en `raw_l2`) |
| `poll(2)` no detecta un socket/archivo legible con `-O3` | El compilador elimina escrituras a `pfd` si no se lee tras `external_call` (DSE) | Leer `pfd[1]`/`revents` después de `poll` (patrón de `raw_l2` y `daemon/control`) antes de devolver el resultado |

### Errores específicos del motor asíncrono (corrutinas)

| Error | Causa | Solución |
|---|---|---|
| `cannot implicitly convert 'Error' value to 'HalError'` | `__await` aplana el error de la corrutina a `Error` | Corrutinas internas `__async` sin `raises` y retorno `Int` codificado; decodificar en runner/fachada |
| `LLVM Translation failed for operation: builtin.unrealized_conversion_cast` con `!kgen.scalar<index/ui64/si32/bool>` | Función `__async`/llamador coloreado con structs, `Array`, `Event`, `Int32`/`UInt64` en firma o estado mutable a través de la suspensión | Limitar firma/locales a `Int`/`Bool`; helpers `@inline(.never)`; `event_word`/`event_words`; cast `UInt64(...)` dentro del cuerpo |
| `LLVM Translation failed ... index/bool` con bucle de dos fases o `break` | Estado de corrutina bifurcado | Bucle único `while` con `if is_realtime or elapsed < SPIN_BUDGET_CYCLES: cpu_relax() else: __await ...` |
| `value of type 'Array[Int, N]' cannot be implicitly copied` | Devolver tabla escalar | `return words^` |
| `'Pointer[Event, ...]' value has no attribute 'flag_addr'` | Falta `[]` sobre puntero | `p.unsafe_offset(i)[]` o usar helpers escalares |
| `Event` local dentro de `__async` rompe LLVM | Construcción de struct en frame suspendido | Helpers `_flag_ready`/`_word_ready`/`Atomic.load` |

## Fallos de runtime típicos

- `DispatchTable no congelada: llame a Runtime.discover()`: se llamó
  `resolve()` antes de `freeze()`; usar `Runtime` de `discover()`.
- `HalErrorKind.plugin_load_failed`: manifiesto ausente, ABI distinta o parseo
  inválido; revisar `plugin.toml`, la extensión `.so`/`.dylib` y los tres
  sitios de `tux_framework_ABI_VERSION`.
- `HalErrorKind.out_of_memory`: arena/pool agotados o anillo lleno
  (`MAX_INFLIGHT_TASKS=64`); revisar `allocate`, `BufferPool.acquire` o `reap`.
- `HalErrorKind.timeout`: `Task.pending(...).wait()`, `await_event` sobre evento
  pendiente, `wait_slot` en modo normal, o `test_phase3_engine` ejecutado en
  JIT; usar `Task.completed`, señalar el evento o compilar AOT.
- `HalErrorKind.wcet_exceeded`: watchdog realtime (`HalExecutor`) o
  `cfg.budget_ns` superado; revisar presupuesto/`wcet_ns` del slot.
- `HalErrorKind.not_supported`: `pin_to_cpu`/`pin_to_cpus` en macOS, `mlock_all` (devuelve
  -1), `MaxApi.open()` en JIT, o buffer de dispositivo con `cfg.realtime` /
  backend CPU; es degradación esperada, no un bug.
- `HalErrorKind.device_fault`: `GpuSession.state_or_raise` sin contexto (tras
  `drop()` o cuarentena) o fallo al encolar en GPU; degradar a CPU o recrear
  sesión.
- `HalErrorKind.invalid_argument`: `n < 0` en la fachada, `await_join`/`await_race`
  con `N <= 0`, `BufferPool` con `slot_bytes <= 0`, claves AES de longitud
  inválida; validar argumentos.
- `HalErrorKind.not_found`/`device_fault`/`not_supported` en L2 crudo
  (`net/raw_l2`): interfaz inexistente, falta `CAP_NET_RAW` (Linux) o permisos
  `/dev/bpf*` (macOS); comprobar `raw_l2_available()` y el `detail` del error.
  En `storage/resilience`, errores de `open`/`fsync`/`rename` o CRC de WAL/golden
  inválido indican corrupción o permisos; usar `golden_crc`/`wal_replay_count`
  para diagnosticar.
- **CI de corrutinas:** `check_traceability.py` falla si hay un token
  `__async`/`__await`/`Coroutine`/`async def`/`await` fuera de
  `exec/{executor,coro_ops}.mojo`, falta la marca `[FRONTERA DE MIGRACIÓN]` en
  `coro_ops.mojo`, hay sintaxis mixta o aparece un token en código de
  `executor.mojo`. Corrige código; para migración usa
  `python3 tools/ci/migrate_async_tokens.py --to-stable` (o `--to-unstable`) y
  valida con `--check`.
- Tiempo constante ruidoso: ejecutar en entorno aislado con `taskset -c 0`;
  en host compartido comparar mínimo/mediana de contenidos
  (`test_constant_time`, `test_executor_jitter`).
- Bucle de benchmark con 0 ns: el compilador eliminó el cálculo; usar semilla
  runtime y checksum como en `tests/benchmark/bench_dispatch.mojo`.

## Herramientas de depuración

```bash
# Pila de error de Mojo
MODULAR_DEBUG=stack-trace-on-error pixi run mojo run -I src/tux_framework_common -I src -I . tests/unit/test_tux-framework.mojo

# Sesión interactiva
pixi run mojo debug -I src/tux_framework_common -I src examples/map_cpu.mojo

# Símbolos mangleados
pixi run mojo demangle _ZN...

# Compilación / diagnóstico
pixi run mojo build --help
pixi run mojo build -I src/tux_framework_common -I src examples/map_cpu.mojo

# Emisión de IR cruzado (sin enlazador cruzado)
pixi run mojo build --emit llvm --target-triple aarch64-unknown-linux-gnu probe.mojo

# Estado de la frontera async
python3 tools/ci/migrate_async_tokens.py --check --to-unstable
```

Vía MCP: `run_tests`, `run_checks`, `run_command` y `env_check` (SO, CPU,
memoria, versiones). El MCP usa los cuatro include paths del perfil, `-O3`, el
flag de telemetría y el build AOT de `test_phase3_engine`.

## Reglas

- No ocultes diagnóstico ni simules hardware; si una sonda no puede leer una
  fuente real, degrada explícitamente.
- No desactives ni debilites tests para hacer pasar el cambio; corrige el
  contrato o el código y añade regresión.
- Mantén el determinismo: no introduzcas ramas por arquitectura ni consultas al
  sistema en rutas calientes.
- Si el arreglo afecta a determinismo, alineación o WCET, indícalo en la
  descripción del cambio; no toques síntomas sin corregir la causa y conserva
  el checklist de máximo aprovechamiento (`arquitectura-tux-framework.md` §3).
