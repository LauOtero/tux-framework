#!/usr/bin/env bash
# Ejecuta las suites de estrés de DBBridge (T-303).
#
# Uso:
#   ./scripts/run-stress.sh            # ejecución normal (JIT)
#   ./scripts/run-stress.sh address    # AOT con sanitizer de direcciones
#   ./scripts/run-stress.sh thread     # AOT con sanitizer de hilos
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

SAN="${1:-}"
SUITES=("tests/stress/test_dbbridge_stress.mojo")

run_mojo() {
    if command -v mojo >/dev/null 2>&1; then
        mojo "$@"
    else
        pixi run mojo "$@"
    fi
}

if [ -n "${SAN}" ]; then
    mkdir -p build/tests
fi

for suite in "${SUITES[@]}"; do
    echo "=== ${suite} ${SAN:+[sanitize=${SAN}]} ==="
    if [ -n "${SAN}" ]; then
        bin="build/tests/$(basename "${suite}" .mojo)_${SAN}"
        run_mojo build -O3 --sanitize "${SAN}" \
            -I src/tux_framework_common -I src -I . \
            -o "${bin}" "${suite}"
        "${bin}"
    else
        run_mojo run -O3 -I src/tux_framework_common -I src -I . "${suite}"
    fi
done

echo "OK: estrés completado${SAN:+ (sanitize=${SAN})}"
