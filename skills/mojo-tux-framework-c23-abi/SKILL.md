---
name: mojo-tux-framework-c23-abi
description: ABI C23 de drivers de plugin tux-framework con tux-frameworkDriverVTable, cabecera tux_framework_abi.h y banderas estrictas. Usala al crear o modificar C o H de plugins, CMake o versionado de la ABI.
---

# ABI C23 de plugins tux-framework

Cabecera canónica: `sdk/include/tux_framework/tux_framework_abi.h` (fuente versionada en el
repo). Componente: `tux-framework` nativo (`-I src/tux_framework_common -I src`).

```c
#define tux_framework_ABI_VERSION 1u

typedef struct tux-frameworkDriver tux-frameworkDriver;

typedef struct tux-frameworkDriverVTable {
    const char *name;
    uint32_t device_count;
    int (*probe)(tux-frameworkDriver **out);
    int (*context_create)(tux-frameworkDriver *d, uint32_t dev, void **ctx);
    int (*queue_create)(void *ctx, bool async, void **q);
    int (*mem_alloc)(void *ctx, size_t bytes, void **ptr);
    int (*mem_free)(void *ctx, void *ptr);
    int (*mem_copy)(void *q, void *dst, const void *src, size_t bytes);
    int (*kernel_launch)(void *q, const void *func, void **args, uint32_t nargs);
    int (*event_create)(void *q, void **ev);
    int (*event_sync)(void *ev);
    int (*event_query)(void *ev, bool *ready);
    void (*destroy)(tux-frameworkDriver *d);
} tux-frameworkDriverVTable;

typedef const tux-frameworkDriverVTable *(*tux-frameworkVTableGetter)(void);
```

## Driver de ejemplo

`plugins/example/csrc/driver_shim.c`:

- Incluye `#include "tux_framework/tux_framework_abi.h"` (no dupliques tipos ni constantes).
- Define funciones `static` para cada entrada de la vtable. El driver de
  ejemplo es funcional: `probe()` registra 1 dispositivo lógico, `mem_alloc`
  reparte bloques alineados a 64 B desde una arena estática de 64 KiB (sin
  `malloc`), `mem_copy` copia byte a byte y `kernel_launch` invoca un callback
  del host; los errores se devuelven como `int` negativo.
- `EXAMPLE_VTABLE` es `static const` y se expone mediante
  `const tux-frameworkDriverVTable *tux_framework_example_vtable(void)`; el manifiesto lo
  referencia con `entry_symbol=tux_framework_example_vtable` y
  `library=tux_framework_example_driver`.
- `CMakeLists.txt` del plugin usa C23 y banderas estrictas:
  `-Wall -Wextra -Werror -Wpedantic`, con include a `sdk/include`.

## Compilación obligatoria (sin warnings)

```bash
# Validación sintáctica
cc -std=c23 -Wall -Wextra -Werror -Wpedantic \
   -I sdk/include -fsyntax-only plugins/example/csrc/driver_shim.c

# Biblioteca compartida Linux (.so)
cc -std=c23 -O3 -fPIC -shared -Wall -Wextra -Werror -Wpedantic \
   -I sdk/include plugins/example/csrc/driver_shim.c \
   -o build/lib/libtux_framework_example_driver.so

# Biblioteca compartida macOS (.dylib)
cc -std=c23 -O3 -fPIC -dynamiclib -Wall -Wextra -Werror -Wpedantic \
   -I sdk/include plugins/example/csrc/driver_shim.c \
   -o build/lib/libtux_framework_example_driver.dylib

# CMake
cmake -S plugins/example -B build/example -DCMAKE_BUILD_TYPE=Release
cmake --build build/example
```

`scripts/run-tests.sh` y `pixi run build` construyen la biblioteca con la
extensión del SO; `PluginBackend` la localiza en `build/lib/` o `sdk/lib/`.
La compuerta MCP `run_checks` y `tools/ci/check_no_malloc.py` verifican el
driver y la ausencia de asignación dinámica en `src/`, `plugins/` y
`sdk/include/`.

## Reglas C23 del proyecto

- Usa `<stdbool.h>`, `<stddef.h>`, `<stdint.h>`; tipos de ancho fijo
  (`uint32_t`, `size_t`), `bool`, `NULL`.
- Prohibido `malloc`, `calloc`, `realloc`, `free`, `aligned_alloc`,
  `posix_memalign` en drivers, hooks y templates.
- Las operaciones devuelven `int` (0 éxito, negativo error); no abortar ni
  terminar el proceso; sin estado global mutable en la vtable.
- Parámetros no usados: `(void)param;` para satisfacer `-Wpedantic`.
- Funciones internas `static`; solo se exporta el getter de vtable.
- `#include` con rutas relativas al include root (`"tux_framework/tux_framework_abi.h"`).
- **Multiplataforma obligatorio:** el driver debe compilar limpio en Linux y
  macOS (y ser portable a `x86_64`/`ARM64`/`RISC-V 64`/`LoongArch64`); si algo
  depende del SO se aísla con macros/guardas y se ofrece fallback equivalente.
- Si existe `.trae/skills/c23-extreme-rt/SKILL.md`, cárgala antes de editar C/H;
  en su defecto aplica esta sección y `project.md`.

## Modificar la ABI

Cualquier cambio en la vtable o en el layout de tipos es un **cambio breaking**:

1. Incrementa `tux_framework_ABI_VERSION` en `sdk/include/tux_framework/tux_framework_abi.h`.
2. Actualiza `tux_framework_ABI_VERSION` en `src/tux_framework/plugin/driver_abi.mojo`.
3. Actualiza `abi_version=` en cada `plugins/*/plugin.toml`.
4. Actualiza el driver de ejemplo y el loader si cambia el formato del manifiesto.
5. Añade prueba en `tests/conformance/test_plugin_conformance.mojo`
   (incluida la validación de rechazo de versión inválida).
6. Actualiza `docs/guides/plugins.md`, manual (§14), especificación (§12) y
   `.trae/rules/arquitectura-tux-framework.md`.
7. Verifica: `pixi run check && pixi run test && pixi run build && pixi run sdk`
   (más `pixi run test-modes`).

## Diagnóstico rápido

- Error de include: revisa `-I sdk/include`.
- `-Wunused-parameter`: `(void)param;`.
- ABI mismatch en `load_manifest`: revisa los tres sitios de versión y
  `tools/ci/check_abi_versions.py`.
- CI rechaza fuente `.c`/`.mojo` bajo `sdk/`: mueve la fuente a `plugins/*/csrc/`
  o `src/`; `sdk/` solo contiene artefactos y cabeceras.
- En macOS la biblioteca no se encuentra: falta `-dynamiclib` o la extensión
  `.dylib` en `resolve_library_path`.
