# tux-framework SDK 0.1.0

Distribución externa de tux-framework para Mojo 1.3 y MAX 26.8.

- Paquete Mojo: `tux_framework` (importe desde el árbol de fuentes o vía el paquete instalado).
- ABI C de plugins: versión `1` (`include/tux_framework/tux_framework_abi.h`).
- Drivers construidos: `lib/`.
- Integración CMake: `share/cmake/tux_frameworkConfig.cmake`.

El directorio `sdk/` solo contiene artefactos de distribución; cualquier
fuente de desarrollo debe permanecer bajo `src/`, `plugins/` o `tests/`.
