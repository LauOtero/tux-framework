---
name: mojo-tux-framework-plugins
description: Plugins de tux-framework con manifiesto plugin.toml, targets, hooks, loader, PluginBridge y conformidad ABI. Usala al crear, validar o integrar un plugin de acelerador.
---

# Plugins de tux-framework

Un plugin es un directorio autocontenido bajo `plugins/<nombre>/`; añadir un
acelerador no debe modificar el núcleo salvo la detección/registro del plan
(`core/runtime.mojo`). Los plugins pertenecen al componente nativo `tux-framework`
(`-I src/tux_framework_common -I src -I .`); el soporte MAX vive en `tux_framework_gpu` y no
se toca para añadir hardware plugin.

## Anatomía (cuatro piezas)

| Pieza | Archivo | Contenido |
|---|---|---|
| Manifiesto | `plugin.toml` | `name`, `abi_version`, `kind`, `backend`, `wcet_ns`, `library`, `entry_symbol` |
| Targets | `targets.mojo` | constantes de destino (`TARGET_NAME`, `TARGET_KIND`, `TARGET_BACKEND`, ...) |
| Hooks | `hooks.mojo` | struct que implementa `PluginHooks` |
| Driver C | `csrc/*.c` + `CMakeLists.txt` | implementa `tux-frameworkDriverVTable` (C23 estricto) |

Ejemplo de manifiesto (`plugins/example/plugin.toml`):

```toml
name=example-accelerator
abi_version=1
kind=accelerator
backend=opencl
wcet_ns=50000
library=tux_framework_example_driver
entry_symbol=tux_framework_example_vtable
```

## Manifiesto y carga (`src/tux_framework/plugin/loader.mojo`)

- `load_manifest(path: String) raises HalError -> PluginManifest`.
- Parsea `name=`, `abi_version=`, `kind=`, `backend=`, `wcet_ns=`, `library=`,
  `entry_symbol=`.
- Exige `abi_version == tux_framework_ABI_VERSION` (`driver_abi.mojo`); si no, lanza
  `HalErrorKind.plugin_load_failed`.
- `resolve_library_path(library)` resuelve `lib<name>.so` (Linux) o
  `lib<name>.dylib` (macOS) según `CompilationTarget`, buscando en `build/lib/`
  y `sdk/lib/`; una ruta con `/` se usa explícitamente completando extensión.
- Convierte cualquier error de E/S o parseo (`Path.read_text`, `Int(String)`) en
  `HalErrorKind.plugin_load_failed`.
- `_parse_backend(name)` reconoce `cuda`, `rocm`, `level_zero`, `metal`, `vaapi`,
  `rkmpp`, `v4l2_stateless`, `cedrus`, `nvdec`, `cann`, `sophon`, `opencl`,
  `xrt`, `cpu_simd`; el resto → `BackendId.unknown`.

```mojo
from tux_framework.plugin.loader import load_manifest

def main() raises:
    var manifest = load_manifest("plugins/example/plugin.toml")
    print(manifest.name, manifest.abi_version, manifest.kind, manifest.backend, manifest.wcet_ns)
```

## Hooks y puente

`src/tux_framework/plugin/hooks.mojo` define:

```mojo
trait PluginHooks:
    def device_kind(self) -> DeviceKind: ...
    def backend(self) -> BackendId: ...
    def hooks_version(self) -> Int: ...
```

- Implementaciones: `GenericHooks`, `default_generic_hooks()` en el núcleo;
  `ExampleHooks`, `make_hooks()` en `plugins/example/hooks.mojo`.
- `src/tux_framework/backend/plugin_bridge.mojo`:
  - `PluginBridge.open(manifest_path) raises HalError -> PluginBridge` carga el
    manifiesto, valida ABI y expone `is_ready()` y `manifest`.
  - `PluginBackend.load(manifest_path) raises HalError -> PluginBackend` carga
    la biblioteca con `OwnedDLHandle` (RAII), obtiene la vtable y ejecuta
    `probe()` + KAT inicial. Expone `is_loaded()`, `is_healthy()`,
    `device_count`, `manifest` y `self_test()`. Fallos estructurales lanzan
    `HalErrorKind.plugin_load_failed`; `probe()` sin hardware o KAT fallido dejan
    `healthy=False` (fallback a CPU).

```mojo
from tux_framework.backend.plugin_bridge import PluginBackend, PluginBridge

def main() raises:
    var bridge = PluginBridge.open("plugins/example/plugin.toml")
    print(bridge.is_ready(), bridge.manifest.backend)

    var backend = PluginBackend.load("plugins/example/plugin.toml")
    print(backend.is_healthy(), backend.device_count, backend.self_test())
```

## Conformidad

Suite: `tests/conformance/test_plugin_conformance.mojo` (requiere `-I .`
porque importa `plugins.example.*`). Verifica:

- Contrato del manifiesto y versión ABI (incluidos `library` y `entry_symbol`).
- `PluginBridge` listo y `resolve_library_path` por SO.
- Rechazo de manifiestos con `abi_version` inválida
  (`tests/fixtures/plugin_bad_abi.toml`).
- Rechazo de archivo inexistente → `plugin_load_failed`; manifiestos inválidos
  `plugin_missing_lib.toml`, `plugin_bad_symbol.toml`, `plugin_no_entry.toml`.
- Carga dinámica real del driver de ejemplo (`healthy=True`, `self_test()`).
- Contrato de `PluginHooks` (`GenericHooks` y `ExampleHooks`).

```bash
pixi run mojo run -I src/tux_framework_common -I src -I . tests/conformance/test_plugin_conformance.mojo
```

`scripts/run-tests.sh` compila antes el driver C23 de ejemplo a `build/lib/`
(`.so` en Linux, `.dylib` en macOS) para que la carga dinámica lo encuentre.

## Crear un plugin nuevo

1. Copia `plugins/example/` a `plugins/<nombre>/`.
2. Ajusta `plugin.toml` (`name`, `kind`, `backend`, `wcet_ns`, `library`,
   `entry_symbol`); mantén `abi_version=1` salvo bump coordinado (skill
   `mojo-tux-framework-c23-abi`).
3. Actualiza `targets.mojo` y `hooks.mojo` (métodos de `PluginHooks`).
4. Implementa la vtable en `csrc/driver_shim.c` incluyendo
   `"tux_framework/tux_framework_abi.h"` (C23 estricto, sin `malloc`/`free`).
5. Compila el driver con CMake o las órdenes de `mojo-tux-framework-c23-abi` en Linux
   y macOS.
6. Si el backend debe entrar en el dispatch: añade detección en
   `_probe_accelerators()` (`core/runtime.mojo`), el slot en `_build_table()` y
   registra el WCET en `KernelRegistry`/`DispatchSlot`.
7. Añade o adapta pruebas de conformidad y ejecuta `pixi run check` y
   `pixi run test`.
8. Documenta en `docs/guides/plugins.md`, `MANUAL-*`, especificación y
   `.trae/rules/arquitectura-tux-framework.md`.

## Reglas

- Un plugin no modifica el núcleo para añadir hardware; solo manifiesto, hooks,
  driver y, si procede, una entrada de detección/registro.
- El driver no usa `malloc`/`free` ni bloquea; devuelve códigos `int`; compila
  limpio con `-std=c23 -Wall -Wextra -Werror -Wpedantic` en Linux y macOS.
- `tux_framework_ABI_VERSION` debe coincidir en `driver_abi.mojo`, `tux_framework_abi.h` y cada
  `plugin.toml`; `tools/ci/check_abi_versions.py` lo verifica.
- `sdk/` solo recibe artefactos; nunca copies fuentes del plugin al SDK.
- Framework universal: nombres neutros, sin acoplamiento a consumidores.
- Si añades una ruta obligatoria, actualiza `tools/ci/check_traceability.py`.
