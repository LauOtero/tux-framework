#!/usr/bin/env bash
# Ejecuta todas las suites Mojo de tux-framework (unit, kat, integration, constant_time,
# conformance, arch). Requiere el toolchain de Mojo 1.3 disponible en el entorno
# o mediante `pixi run`.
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

# Compila el driver C23 del plugin de ejemplo antes de las suites para que la
# carga dinámica (PluginBackend) disponga de la biblioteca en build/lib/.
CC_BIN="${CC:-cc}"
if command -v "${CC_BIN}" >/dev/null 2>&1; then
    mkdir -p build/lib
    if [ "$(uname -s)" = "Darwin" ]; then
        "${CC_BIN}" -std=c23 -O3 -fPIC -dynamiclib \
            -Wall -Wextra -Werror -Wpedantic -I sdk/include \
            plugins/example/csrc/driver_shim.c \
            -o build/lib/libtux_framework_example_driver.dylib
    else
        "${CC_BIN}" -std=c23 -O3 -fPIC -shared \
            -Wall -Wextra -Werror -Wpedantic -I sdk/include \
            plugins/example/csrc/driver_shim.c \
            -o build/lib/libtux_framework_example_driver.so
    fi
fi

SUITES=()
for dir in unit kat integration constant_time conformance arch performance; do
    if [ -d "tests/$dir" ]; then
        while IFS= read -r file; do
            SUITES+=("$file")
        done < <(find "tests/$dir" -maxdepth 1 -name 'test_*.mojo' | sort)
    fi
done

if [ "${#SUITES[@]}" -eq 0 ]; then
    echo "No se encontraron suites en tests/" >&2
    exit 1
fi

FAILURES=0
SKIPPED=0
AOT_SUITE="tests/integration/test_phase3_engine.mojo"
TELEMETRY_SUITE="tests/integration/test_telemetry.mojo"
for suite in "${SUITES[@]}"; do
    echo "=== ${suite} ==="
    # Suites de integración con servidor externo (PostgreSQL/MariaDB): no
    # deben tumbar la compuerta por defecto si no hay servidor. Se ejecutan
    # con `pixi run test-db-mysql` / `test-db-postgres` o con
    # TUX_FRAMEWORK_DB_LIVE=1 en un entorno con ambos motores levantados.
    if [ "${TUX_FRAMEWORK_DB_LIVE:-0}" != "1" ]; then
        case "${suite}" in
            tests/integration/test_dbbridge_postgres.mojo|tests/integration/test_dbbridge_mariadb.mojo)
                echo "OMITIDA (requiere servidor externo; use pixi run test-db-* o TUX_FRAMEWORK_DB_LIVE=1): ${suite}"
                SKIPPED=$((SKIPPED + 1))
                continue
                ;;
        esac
    fi
    if [ "${suite}" = "${AOT_SUITE}" ]; then
        # La API C de MAX (libmax) no convive con el JIT de Mojo: esta suite se
        # compila AOT con `mojo build` y se ejecuta como binario.
        mkdir -p build/tests
        aot_bin="build/tests/$(basename "${suite}" .mojo)"
        if ! run_mojo build -O3 -I src/tux_framework_common -I src/tux_framework_gpu -I src -I . -o "${aot_bin}" "${suite}"; then
            FAILURES=$((FAILURES + 1))
        elif ! "${aot_bin}"; then
            FAILURES=$((FAILURES + 1))
        fi
    elif [ "${suite}" = "${TELEMETRY_SUITE}" ]; then
        # Los contadores de telemetría (F2) solo existen con este flag.
        if ! run_mojo run -O3 -I src/tux_framework_common -I src/tux_framework_gpu -I src -I . -Dtux_framework_TELEMETRY=true "${suite}"; then
            FAILURES=$((FAILURES + 1))
        fi
    else
        if ! run_mojo run -O3 -I src/tux_framework_common -I src/tux_framework_gpu -I src -I . "${suite}"; then
            FAILURES=$((FAILURES + 1))
        fi
    fi
done

if [ "${FAILURES}" -ne 0 ]; then
    echo "FALLO: ${FAILURES} suite(s) con errores de ${#SUITES[@]}" >&2
    exit 1
fi
echo "OK: $(( ${#SUITES[@]} - SKIPPED )) suites superadas (${SKIPPED} live DB omitidas por falta de TUX_FRAMEWORK_DB_LIVE=1; use pixi run test-db-*)"
