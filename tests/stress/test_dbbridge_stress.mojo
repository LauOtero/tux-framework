"""Suite de estrés de DBBridge (T-303): concurrencia, pool y reconexión.

Ejercita el pool portable desde varios hilos con ``PoolRef`` y
``parallel_for``, y encadena cierres de conexión para forzar descarte y
reconexión (failover). Se ejecuta vía ``pixi run stress`` y también bajo
sanitizers (``pixi run stress-asan`` / ``pixi run stress-tsan``).
"""

from std.memory import Pointer
from std.testing import TestSuite, assert_equal, assert_true

from tux_framework.threads import atomic_fetch_add, i64_ptr, parallel_for
from tux_framework_db import (
    EngineConfig,
    Pool,
    PoolConfig,
    PoolRef,
)


@fieldwise_init
struct _StressCtx(Copyable, Movable):
    """Contexto compartido: pool y contador atómico de fallos."""

    var pool: PoolRef
    var fails: Int64
    var cycles: Int


def _stress_worker(i: Int, mut ctx: _StressCtx) -> None:
    """Ejecuta ``ctx.cycles`` ciclos de préstamo/consulta/devolución."""
    try:
        for _ in range(ctx.cycles):
            with ctx.pool.lease() as lease:
                var res = lease.connection().query("SELECT 1")
                if res.row_count() != 1:
                    raise Error("fila inesperada en SELECT 1")
    except:
        _ = atomic_fetch_add(
            i64_ptr(Int(Pointer(to=ctx.fails))), Int64(1)
        )


def test_stress_pool_lease_cycles() raises:
    """8 hilos × 400 tareas × 100 ciclos = 40 000 adquisiciones."""
    var cfg = EngineConfig.for_sqlite(":memory:")
    var pool = Pool(cfg, PoolConfig(max_size=4, acquire_timeout_ms=5000))
    var ctx = _StressCtx(pool.ref(), 0, 100)
    var tasks = 400
    parallel_for[_stress_worker](tasks, ctx, num_workers=8)
    assert_equal(ctx.fails, 0)
    var st = pool.stats()
    assert_equal(st.total_acquires, Int64(tasks * 100))
    assert_equal(st.total_releases, Int64(tasks * 100))
    assert_true(st.created <= 4)
    assert_true(st.created >= 1)
    assert_equal(pool.idle_count(), st.created)
    pool.close()
    assert_equal(pool.idle_count(), 0)


def test_stress_reconnect_churn() raises:
    """Cierre intermitente de conexiones: descarte y reconexión sin fugas."""
    var cfg = EngineConfig.for_sqlite(":memory:")
    var pool = Pool(cfg, PoolConfig(max_size=2))
    var cycles = 300
    var closed = 0
    for i in range(cycles):
        var c = pool.acquire()
        if i % 3 == 0:
            c.close()
            closed += 1
        else:
            assert_true(c.ping())
        pool.release(c^)
    var st = pool.stats()
    assert_true(st.total_discarded >= Int64(closed))
    assert_true(st.created >= 1)
    # Sigue operativo tras el churn.
    with pool.lease() as lease:
        assert_true(lease.connection().ping())
    pool.close()


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
