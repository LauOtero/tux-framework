#!/usr/bin/env bash
# Valida los tres modos de uso del framework separado por módulos:
#   1) Mojo-only   : -I src/tux_framework_common -I src        (sin MAX)
#   2) MAX-only    : -I src/tux_framework_common -I src/tux_framework_gpu (sin capa Mojo)
#   3) Combinado   : -I src/tux_framework_common -I src/tux_framework_gpu -I src
# Además comprueba estáticamente la dirección de dependencias.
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

FAIL=0

echo "== Aislamiento estático de dependencias =="
if grep -rnE '^[[:space:]]*(from|import)[[:space:]]+max(\.|[[:space:]])' \
        src/tux_framework src/tux_framework_common; then
    echo "FAIL: tux_framework o tux_framework_common importan max.*" >&2
    FAIL=1
else
    echo "OK: tux_framework y tux_framework_common no importan max.*"
fi
if grep -rnE '^[[:space:]]*(from|import)[[:space:]]+tux_framework(\.|[[:space:]])' \
        src/tux_framework_common src/tux_framework_gpu; then
    echo "FAIL: tux_framework_common o tux_framework_gpu importan tux_framework" >&2
    FAIL=1
else
    echo "OK: tux_framework_common y tux_framework_gpu no importan tux_framework"
fi

echo "== Modo Mojo-only (sin src/tux_framework_gpu en el include path) =="
if ! run_mojo run -O3 -I src/tux_framework_common -I src tests/modes/test_mojo_only.mojo; then
    FAIL=1
fi

echo "== Modo MAX-only (sin src en el include path) =="
if ! run_mojo run -O3 -I src/tux_framework_common -I src/tux_framework_gpu tests/modes/test_max_only.mojo; then
    FAIL=1
fi

echo "== Modo combinado =="
if ! run_mojo run -O3 -I src/tux_framework_common -I src/tux_framework_gpu -I src tests/modes/test_combined.mojo; then
    FAIL=1
fi

if [ "${FAIL}" -ne 0 ]; then
    echo "FALLO: modos de uso" >&2
    exit 1
fi
echo "OK: 3 modos de uso validados"
