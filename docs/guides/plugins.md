# Guía de plugins y ABI C

Un plugin de tux-framework es un directorio autocontenido bajo `plugins/<nombre>/` que
describe un acelerador y expone una vtable C compatible con la versión
`tux_framework_ABI_VERSION`.

## 1. Las cuatro piezas

| Pieza | Archivo | Contenido |
|---|---|---|
| Manifiesto | `plugin.toml` | `name`, `abi_version`, `kind`, `backend`, `wcet_ns`, `library`, `entry_symbol` |
| Targets | `targets.mojo` | Constantes de destino (`TARGET_KIND`, `TARGET_BACKEND`, ...) |
| Hooks | `hooks.mojo` | Struct que implementa `PluginHooks` |
| Driver C | `csrc/driver_shim.c` | Implementación de `tux-frameworkDriverVTable` |

La cabecera canónica de la ABI vive en `sdk/include/tux_framework/tux_framework_abi.h` y se distribuye con el SDK.

El plugin de ejemplo declara `library=tux_framework_example_driver` (sin prefijo ni
extensión) y `entry_symbol=tux_framework_example_vtable`.

## 2. Manifiesto y validación

`src/tux_framework/plugin/loader.mojo` lee `plugin.toml` y:

- exige `abi_version == tux_framework_ABI_VERSION` (si no, lanza
  `HalErrorKind.plugin_load_failed`);
- convierte `kind` y `backend` en tipos de dominio cerrados;
- parsea `library` y `entry_symbol` (necesarios para la carga dinámica);
- convierte cualquier error de E/S o de parseo en `HalError` tipado.

`resolve_library_path(library)` resuelve el nombre a una ruta cargable según
`CompilationTarget`: `lib<name>.so` en Linux y `lib<name>.dylib` en macOS,
buscando en `build/lib/` y `sdk/lib/`. Si `library` contiene `/` se trata como
ruta explícita y se completa la extensión si falta.

`PluginBridge.open(path)` valida el manifiesto y expone `is_ready()`.

## 2.1. Carga dinámica (PluginBackend)

`PluginBackend.load(manifest_path)` (`src/tux_framework/backend/plugin_bridge.mojo`):

1. Carga y valida el manifiesto y resuelve la biblioteca.
2. Abre la biblioteca con `OwnedDLHandle` (RAII: `dlclose` al destruirse).
3. Resuelve `entry_symbol` y lee la `tux-frameworkDriverVTable` (entradas nulas se
   rechazan como no saludables).
4. Invoca `probe()`: si no hay dispositivo (`rc != 0` o puntero nulo), el
   backend queda con `healthy=False` y el runtime sigue en CPU (fallback).
5. Ejecuta un KAT inicial sobre contexto, cola, memoria, copia y eventos. Si
   falla, invoca `destroy()` y deja el backend no saludable.
6. En `__deinit__` invoca `destroy()` y libera el handle dinámico.

Los fallos estructurales (`dlopen`, símbolo inexistente, vtable nula o
manifiesto sin `entry_symbol`) lanzan `HalErrorKind.plugin_load_failed`.

```mojo
from tux_framework.backend.plugin_bridge import PluginBackend

def main() raises:
    var backend = PluginBackend.load("plugins/example/plugin.toml")
    print(backend.is_loaded(), backend.is_healthy(), backend.device_count)
    print(backend.self_test())
```

## 3. Hooks de compilación

`PluginHooks` (`src/tux_framework/plugin/hooks.mojo`) declara:

```mojo
def device_kind(self) -> DeviceKind: ...
def backend(self) -> BackendId: ...
def hooks_version(self) -> Int: ...
```

El plugin de ejemplo implementa `ExampleHooks` en `plugins/example/hooks.mojo`;
el núcleo ofrece `GenericHooks` y `default_generic_hooks()` como implementación
neutra.

## 4. Driver C23

`plugins/example/csrc/driver_shim.c` incluye:

```c
#include "tux_framework/tux_framework_abi.h"
```

y define las funciones de la vtable (`probe`, `context_create`, `queue_create`,
`mem_alloc`, `mem_free`, `mem_copy`, `kernel_launch`, eventos, `destroy`), más
un getter exportado (`tux_framework_example_vtable`). El driver de ejemplo es
funcional: `probe()` registra un dispositivo lógico, `mem_alloc` reparte
bloques alineados a 64 B desde una arena estática de 64 KiB (sin `malloc`) y
`kernel_launch` reenvía la llamada a un callback del host. Reglas:

- compilar con `-std=c23 -Wall -Wextra -Werror -Wpedantic`;
- prohibido `malloc`/`free` en las operaciones de la vtable;
- las funciones devuelven códigos de error sin abortar el proceso.

Construcción con CMake:

```bash
cmake -S plugins/example -B build/example -DCMAKE_BUILD_TYPE=Release
cmake --build build/example
```

## 5. Lista de conformidad

- [ ] `plugin.toml` con `abi_version=1`, backend reconocido, `library` y
  `entry_symbol`.
- [ ] `targets.mojo` coherente con el manifiesto.
- [ ] `hooks.mojo` implementa los tres métodos de `PluginHooks`.
- [ ] Driver C compila limpio con C23 y banderas estrictas.
- [ ] `PluginBackend.load` obtiene `healthy=True` y `self_test()` pasa.
- [ ] Pruebas de conformidad verdes:
  `pixi run mojo run -I src -I . tests/conformance/test_plugin_conformance.mojo`.
- [ ] Expuesto el getter de vtable con símbolo `extern "C"` unívoco.

El contrato completo se valida en
`tests/conformance/test_plugin_conformance.mojo` y mediante
`tools/ci/check_abi_versions.py`.
