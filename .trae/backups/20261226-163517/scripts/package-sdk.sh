#!/usr/bin/env bash
# Empaqueta el SDK distribuible de tux-framework en sdk/. Solo copia artefactos:
# binarios construidos, cabeceras C, CMake, package.json y README.md.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

if [ ! -d build/lib ] || [ -z "$(ls -A build/lib 2>/dev/null)" ]; then
    echo "[sdk] no hay artefactos en build/lib; ejecute scripts/build-release.sh" >&2
    exit 1
fi

VERSION="$(python3 - <<'PY'
import re
text = open('src/tux_framework/__init__.mojo', encoding='utf-8').read()
match = re.search(r'VERSION\s*=\s*"([^"]+)"', text)
print(match.group(1) if match else "0.0.0")
PY
)"
ABI_VERSION="$(python3 - <<'PY'
import re
text = open('src/tux_framework/plugin/driver_abi.mojo', encoding='utf-8').read()
match = re.search(r'tux_framework_ABI_VERSION\s*=\s*(\d+)', text)
print(match.group(1) if match else "0")
PY
)"

mkdir -p sdk/lib sdk/share/cmake
for artifact in build/lib/*.so build/lib/*.dylib; do
    if [ -f "${artifact}" ]; then
        cp -f "${artifact}" sdk/lib/
    fi
done

cat > sdk/package.json <<EOF
{
  "name": "tux-framework",
  "version": "${VERSION}",
  "description": "tux-framework: capa de abstracción de hardware heterogéneo para Mojo 1.3 / MAX 26.8",
  "license": "Apache-2.0",
  "abi": {
    "tux_framework_abi": ${ABI_VERSION}
  },
  "entrypoints": {
    "mojo_package": "tux_framework",
    "c_header": "include/tux_framework/tux_framework_abi.h"
  }
}
EOF

cat > sdk/share/cmake/tux_frameworkConfig.cmake <<'EOF'
# Configuración CMake de consumo para tux_framework.
# Define el objetivo importado tux_framework::plugins apuntando a los drivers C.
set(_tux_framework_root "${CMAKE_CURRENT_LIST_DIR}/../../..")
if(NOT TARGET tux_framework::plugins)
    file(GLOB _tux_framework_drivers LIST_DIRECTORIES false "${_tux_framework_root}/lib/*.so" "${_tux_framework_root}/lib/*.dylib")
    add_library(tux_framework::plugins INTERFACE IMPORTED)
    set_target_properties(tux_framework::plugins PROPERTIES
        INTERFACE_INCLUDE_DIRECTORIES "${_tux_framework_root}/include"
        INTERFACE_LINK_LIBRARIES "${_tux_framework_drivers}"
    )
endif()
unset(_tux_framework_root)
unset(_tux_framework_drivers)
EOF

cat > sdk/README.md <<EOF
# tux-framework SDK ${VERSION}

Distribución externa de tux-framework para Mojo 1.3 y MAX 26.8.

- Paquete Mojo: \`tux_framework\` (importe desde el árbol de fuentes o vía el paquete instalado).
- ABI C de plugins: versión \`${ABI_VERSION}\` (\`include/tux_framework/tux_framework_abi.h\`).
- Drivers construidos: \`lib/\`.
- Integración CMake: \`share/cmake/tux_frameworkConfig.cmake\`.

El directorio \`sdk/\` solo contiene artefactos de distribución; cualquier
fuente de desarrollo debe permanecer bajo \`src/\`, \`plugins/\` o \`tests/\`.
EOF

BASE_SDK="$(realpath sdk)"
if find "${BASE_SDK}" -type f \( -name '*.mojo' -o -name '*.c' \) | grep -q .; then
    echo "[sdk] ERROR: sdk/ no debe contener fuentes .mojo/.c" >&2
    exit 1
fi

echo "[ok] SDK ${VERSION} (ABI ${ABI_VERSION}) empaquetado en sdk/"
