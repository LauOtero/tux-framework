---
name: mojo-tux-framework-tooling
description: Toolchain de tux-framework con tareas Pixi, scripts de build, test y SDK, herramientas MCP, migracion de tokens async y trazabilidad documental. Usala para ejecutar comandos, empaquetar el SDK o crear ejemplos.
---

# Toolchain, scripts, MCP y SDK

## Entorno

Todo se ejecuta con el entorno Pixi del workspace; no dependas de un `mojo`
global.

```bash
pixi run mojo --version      # Mojo 1.3.0
pixi run max --version       # MAX 26.8.0
pixi run mojo run -I src/tux_framework_common -I src/tux_framework_gpu -I src -I . archivo.mojo
```

Tareas declaradas en `pixi.toml`:

| Tarea | Comando real | Uso |
|---|---|---|
| `pixi run test` | `./scripts/run-tests.sh` | 54 suites TestSuite (`tests/**/test_*.mojo`) |
| `pixi run test-modes` | `./scripts/run-modes.sh` | 3 modos de uso + aislamiento estático |
| `pixi run check` | `check_no_malloc.py` + `check_abi_versions.py` + `check_traceability.py` + `check_selective_compile.py` | Compuertas de calidad (160 rutas + compilación selectiva `-O3`) |
| `pixi run build` | `./scripts/build-release.sh` | `mojo build -O3` de `examples/` + `.so`/`.dylib` C23 del plugin |
| `pixi run sdk` | `./scripts/package-sdk.sh` | Empaqueta `sdk/` (requiere build previo) |
| `pixi run bench` | `python3 tools/bench/run_matrix.py` | Matriz de benchmarks (7 archivos) |
| `pixi run format` | `mojo format src/tux_framework src/tux_framework_common src/tux_framework_gpu examples tests plugins/example` | Formateo |

Comandos de Mojo 1.3 relevantes: `mojo run`, `mojo build`, `mojo format`,
`mojo doc`, `mojo debug`, `mojo demangle`, `mojo precompile`. **No existen**
`mojo test`, `mojo check` ni `mojo fmt`.

## Include paths (obligatorio)

| Componente/uso | `-I` |
|---|---|
| Común (`contracts`, `memory`, `integrity`) | `-I src/tux_framework_common` |
| HAL Mojo nativo (`tux-framework.*`) | `-I src` (+ `src/tux_framework_common`) |
| MAX (`facade`, `runtime`, `operators`, `kernels`, `inference`) | `-I src/tux_framework_gpu` (+ `src/tux_framework_common`) |
| Plugins en tests/ejemplos (`plugins.*`) | `-I .` |
| Suites/benchmarks completos | `-I src/tux_framework_common -I src/tux_framework_gpu -I src -I .` |

Un proyecto consumidor sin inferencia solo necesita `src/tux_framework_common` y
`src`; uno con inferencia añade `src/tux_framework_gpu`.

## Scripts

- `scripts/run-tests.sh`: compila el driver C23 del plugin a `build/lib/`
  (`.so` en Linux, `.dylib` en macOS), detecta suites en
  `tests/{unit,kat,integration,constant_time,conformance,arch,performance}` y
  ejecuta con los cuatro include paths. `test_phase3_engine` se compila AOT
  (`mojo build` + binario) y `test_telemetry` se ejecuta con
  `-Dtux_framework_TELEMETRY=true`. Descubre automáticamente las suites de las nuevas
  capacidades (`test_raw_l2`, `test_tdma`, `test_storage_resilience`).
- `scripts/run-modes.sh`: valida dependencias (sin `max.*` en
  `tux-framework`/`tux_framework_common`, sin `tux-framework` en `tux_framework_common`/`tux_framework_gpu`) y los
  tres modos (`tests/modes/test_{mojo_only,max_only,combined}.mojo`).
- `scripts/build-release.sh`: crea `build/bin/<ejemplo>` (con los cuatro
  includes) y `build/lib/libtux_framework_example_driver.{so,dylib}` (C23 estricto).
- `scripts/package-sdk.sh`: lee versión de `src/tux_framework/__init__.mojo` y ABI de
  `src/tux_framework/plugin/driver_abi.mojo`, copia `build/lib/*` a `sdk/lib/`,
  escribe `sdk/package.json`, `sdk/share/cmake/tux-frameworkConfig.cmake` y
  `sdk/README.md`; rechaza fuentes `.mojo`/`.c` bajo `sdk/`.

## Servidor MCP local

`.trae/mcp/mojo_server.py` (perfil tux-framework autodetectado) expone:

| Herramienta | Uso |
|---|---|
| `workspace_info` | Raíz, `pixi.toml`, tareas, git, toolchain y perfil tux-framework (versión, ABI, tests, docs) |
| `env_check` | SO/CPU/memoria, binarios y versiones (Mojo, MAX, Pixi, Python) |
| `mojo_version` | Versión de Mojo |
| `pixi_tasks`, `run_task` | Listar/ejecutar tareas Pixi |
| `run_command` | Comando shell dentro del workspace |
| `mojo_run` | Ejecuta `.mojo`; includes por defecto los cuatro roots del perfil (`src/tux_framework_common`, `src/tux_framework_gpu`, `src`, `.`) |
| `mojo_build` | Compila `.mojo` (`--Werror`, `-I`, `-o`) con los cuatro roots por defecto |
| `mojo_fmt` | Formatea rutas tux-framework por defecto |
| `run_tests` | Suites por categoría (`unit`/`kat`/`integration`/`constant_time`/`conformance`/`arch`/`performance`) o `file`; `-O3`, cuatro roots por defecto, `includes` opcional, AOT para `test_phase3_engine` y telemetría para `test_telemetry` (54 suites) |
| `run_checks` | Compuertas CI + compilación C23 del driver |
| `read_file`, `write_file`, `list_dir`, `search_text` | Utilidades de archivos |

El servidor inyecta `MODULAR_HOME` y `PATH` del entorno Pixi para que
`.pixi/envs/<env>/bin/mojo` funcione fuera de la activación de Pixi. Si un
comando falla con `unable to locate module 'std'`, es que se invocó `mojo` sin
ese entorno; usa `pixi run mojo ...` o el MCP.

## SDK

`scripts/package-sdk.sh` genera:

```text
sdk/
├── include/tux_framework/tux_framework_abi.h   # cabecera C canónica (fuente versionada)
├── lib/*.so | *.dylib            # drivers compilados (desde build/lib)
├── share/cmake/tux-frameworkConfig.cmake
├── package.json
└── README.md
```

Reglas:

- `sdk/` solo contiene artefactos y cabeceras; nunca `.mojo`, `.c` ni tests.
- `package.json` y `README.md` se actualizan desde la versión del paquete.
- Ejecuta `pixi run build` antes de `pixi run sdk`.

## Herramientas CI y trazabilidad

- `tools/ci/check_no_malloc.py`: 0 `malloc`/`free` en `src/`, `plugins/`,
  `sdk/include/`.
- `tools/ci/check_abi_versions.py`: ABI coherente entre `driver_abi.mojo`,
  `tux_framework_abi.h` y `plugins/*/plugin.toml`.
- `tools/ci/check_traceability.py`: 160 rutas requeridas, imports resueltos,
  modularidad, sintaxis Mojo 1.3 y frontera de corrutinas preparada para
  Structured Async.
- `tools/ci/check_selective_compile.py`: compila `examples/map_cpu.mojo` con
  `--emit llvm -O3` y verifica que el IR solo contiene lo usado (Mojo elabora
  en programa completo; sin símbolos de cripto, CRC, IPC, wire, executor, GPU
  nativa, política RT, FEC, plugins ni UDS). Todos los scripts y el runner de
  benchmarks compilan con `-O3` explícito (nivel 3).
- `tools/ci/migrate_async_tokens.py`: migración `--to-stable`/`--to-unstable`,
  `--check`, `--dry-run`, `--root`.
- `tools/bench/run_matrix.py`: orquesta la matriz de benchmarks.
- `tools/wcet/` y `tools/crcgen/` son heredados: si los tocas, conserva su
  funcionamiento y su validación.

## Documentación y trazabilidad

- Especificación: `docs/ESPECIFICACION-FRAMEWORK-TUX-HETEROGENEO.md`.
- Manual de programación: `docs/MANUAL-DESARROLLO-tux-framework.md`.
- Catálogo funcional: `docs/MANUAL-FUNCIONALIDADES-tux-framework.md`.
- Modularización: `docs/MODULARIZACION-tux-framework.md`.
- Rendimiento criptográfico: `docs/CRYPTO-PERFORMANCE-REPORT.md`.
- Guías: `docs/guides/{multiarch,accelerators,plugins,crypto}.md`.
- Skills: resumen en `docs/skills.md`; fuentes en `skills/mojo-tux-framework-*/SKILL.md`.
- Reglas: `.trae/rules/{arquitectura-tux-framework,project,karpathy-guidelines,reestructuracion-segura}.md`.
- Diagramas fuente: `docs/diagrams/*.mmd`.
- `tools/ci/check_traceability.py` valida rutas requeridas, imports resueltos,
  modularidad y sintaxis. Si añades una ruta obligatoria nueva, actualízalo en
  el mismo cambio.

Toda API pública, comando o flujo nuevo se documenta en el mismo cambio en el
manual, el catálogo funcional, la especificación y `arquitectura-tux-framework.md`.

## Flujos frecuentes

```bash
# Ejecutar un ejemplo (solo necesita los componentes que importa)
pixi run mojo run -I src/tux_framework_common -I src examples/map_cpu.mojo

# Suite concreta (totales por defecto en pixi run test)
pixi run mojo run -I src/tux_framework_common -I src -I . tests/conformance/test_plugin_conformance.mojo

# Ciclo completo antes de integrar
pixi run check && pixi run test && pixi run test-modes
pixi run build && pixi run sdk

# Emisión de IR cruzado (sin enlazador cruzado)
pixi run mojo build --emit llvm --target-triple aarch64-unknown-linux-gnu probe.mojo

# Migración async (comprobación del estado actual)
python3 tools/ci/migrate_async_tokens.py --check --to-unstable

# Formatear solo lo tocado
pixi run mojo format src/tux_framework/exec/executor.mojo
```

## Pitfalls

- Sin `-I src/tux_framework_common` los imports `contracts.*`/`memory.*`/`integrity.*`
  fallan; sin `-I src/tux_framework_gpu` fallan `facade.*`/`runtime.*`.
- Sin `-I .`, los tests que importan `plugins.example.*` fallan.
- El MCP usa por defecto los cuatro include paths del perfil, `-O3`, el build AOT de
  `test_phase3_engine` y `-Dtux_framework_TELEMETRY=true` en `test_telemetry`.
- Si `pixi run` falla con «the environment directory has moved» (`.pixi` es un
  symlink a un entorno compartido), usa las herramientas directas del MCP
  (`run_tests`, `run_checks`, `mojo_run`, `mojo_build`) o `run_command` con los
  scripts; `run_task` invoca `pixi run` y hereda ese límite.
- Los imports del paquete siempre son `from tux-framework...`, `from contracts...`,
  `from memory...`, `from integrity...` o `from facade...`; nunca rutas
  absolutas de máquina.
- No versiones `build/`, `dist/`, `.pixi/`.
- No añadas scripts que dupliquen lógica del framework; los scripts son
  automatización.
