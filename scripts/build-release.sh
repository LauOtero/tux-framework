#!/usr/bin/env bash
# Compila los ejemplos con `mojo build` (optimizado) y el driver C23 del plugin
# de ejemplo con banderas estrictas de advertencia.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

run_mojo() {
    if command -v mojo >/dev/null 2>&1; then
        mojo "$@"
    else
        pixi run mojo "$@"
    fi
}

mkdir -p build/bin build/lib

for example in examples/*.mojo; do
    name="$(basename "${example}" .mojo)"
    echo "[build] ${name}"
    run_mojo build -O3 -I src/tux_framework_common -I src/tux_framework_gpu -I src -I . -o "build/bin/${name}" "${example}"
done

CC_BIN="${CC:-cc}"
if [ "$(uname -s)" = "Darwin" ]; then
    DRIVER_EXT="dylib"
    DRIVER_FLAGS="-dynamiclib"
else
    DRIVER_EXT="so"
    DRIVER_FLAGS="-shared"
fi
echo "[build] libtux_framework_example_driver.${DRIVER_EXT}"
"${CC_BIN}" -std=c23 -O3 -fPIC ${DRIVER_FLAGS} \
    -Wall -Wextra -Werror -Wpedantic \
    -I sdk/include \
    plugins/example/csrc/driver_shim.c \
    -o "build/lib/libtux_framework_example_driver.${DRIVER_EXT}"

echo "[ok] artefactos en build/bin y build/lib"
