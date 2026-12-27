#!/usr/bin/env bash
# Ejecuta las suites de tux_framework_db por motor (sqlite | mysql | postgres | all).
# Incluye: -I src/tux_framework_common -I src -I . y -O3 explícito.
# MariaDB/PostgreSQL exigen servidor real (o DSN explícito); fallan si no hay
# entorno, nunca omiten en silencio.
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

MODE="${1:-sqlite}"
INCLUDES=(-I src/tux_framework_common -I src -I .)
UNIT_SUITES=(
    tests/unit/test_dbbridge_core.mojo
    tests/unit/test_dbbridge_detection.mojo
    tests/unit/test_dbbridge_memory.mojo
    tests/unit/test_dbbridge_simd.mojo
    tests/unit/test_dbbridge_rt.mojo
    tests/unit/test_dbbridge_resilience.mojo
)
SQLITE_SUITES=(
    tests/integration/test_dbbridge_sqlite.mojo
    tests/integration/test_dbbridge_metrics.mojo
    tests/integration/test_dbbridge_pool.mojo
    tests/constant_time/test_db_jitter.mojo
)
case "${MODE}" in
    sqlite)
        SUITES=("${UNIT_SUITES[@]}" "${SQLITE_SUITES[@]}")
        ;;
    mysql)
        SUITES=(tests/integration/test_dbbridge_mariadb.mojo)
        ;;
    postgres)
        SUITES=(tests/integration/test_dbbridge_postgres.mojo)
        ;;
    all)
        SUITES=(
            "${UNIT_SUITES[@]}"
            "${SQLITE_SUITES[@]}"
            tests/integration/test_dbbridge_mariadb.mojo
            tests/integration/test_dbbridge_postgres.mojo
        )
        ;;
    *)
        echo "Uso: $0 {sqlite|mysql|postgres|all}" >&2
        exit 2
        ;;
esac

FAILURES=0
for suite in "${SUITES[@]}"; do
    if [ ! -f "${suite}" ]; then
        echo "FAIL: suite DB ausente: ${suite}" >&2
        exit 1
    fi
    echo "=== ${suite} ==="
    if ! run_mojo run -O3 "${INCLUDES[@]}" "${suite}"; then
        FAILURES=$((FAILURES + 1))
    fi
done

if [ "${FAILURES}" -ne 0 ]; then
    echo "FALLO: ${FAILURES} suite(s) DB con errores de ${#SUITES[@]}" >&2
    exit 1
fi
echo "OK: ${#SUITES[@]} suites DB (${MODE}) superadas"
