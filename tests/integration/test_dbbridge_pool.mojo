"""Pruebas de integración del pool portable T-205.

Cubre ``Lease`` RAII, agotamiento con y sin plazo, descarte y reconexión de
conexiones muertas, cierre, métricas de adquisición y uso concurrente desde
varios hilos con ``PoolRef`` y ``parallel_for``.
"""

from std.memory import Pointer
from std.testing import TestSuite, assert_equal, assert_true

from tux_framework.threads import atomic_fetch_add, i64_ptr, parallel_for
from tux_framework_db import (
    DbErrorKind,
    EngineConfig,
    Lease,
    Pool,
    PoolConfig,
    PoolRef,
)


@fieldwise_init
struct _PoolCtx(Copyable, Movable):
    """Contexto compartido de los hilos: pool y contador de fallos."""

    var pool: PoolRef
    var fails: Int64


def _pool_worker(i: Int, mut ctx: _PoolCtx) -> None:
    """Adquiere un préstamo, ejecuta ``SELECT 1`` y lo devuelve."""
    try:
        with ctx.pool.lease() as lease:
            var res = lease.connection().query("SELECT 1")
            if res.row_count() != 1:
                _ = atomic_fetch_add(
                    i64_ptr(Int(Pointer(to=ctx.fails))), Int64(1)
                )
    except:
        _ = atomic_fetch_add(
            i64_ptr(Int(Pointer(to=ctx.fails))), Int64(1)
        )


def test_lease_returns_connection() raises:
    var cfg = EngineConfig.for_sqlite(":memory:")
    var pool = Pool(cfg, PoolConfig(max_size=1))
    with pool.lease() as lease:
        var res = lease.connection().query("SELECT 1")
        assert_equal(res.row_count(), 1)
        assert_equal(pool.created_count(), 1)
    assert_equal(pool.idle_count(), 1)
    var st = pool.stats()
    assert_equal(st.total_acquires, Int64(1))
    assert_equal(st.total_releases, Int64(1))
    assert_equal(st.total_created, Int64(1))
    assert_equal(st.total_discarded, Int64(0))
    pool.close()
    assert_equal(pool.idle_count(), 0)


def test_exhaustion_immediate_and_with_timeout() raises:
    var cfg = EngineConfig.for_sqlite(":memory:")
    var pool = Pool(cfg, PoolConfig(max_size=1))
    var c1 = pool.acquire()
    # Sin plazo: fallo inmediato por agotamiento.
    var immediate = False
    try:
        var _ = pool.acquire()
    except e:
        immediate = True
        assert_equal(e.kind, DbErrorKind.timeout)
    assert_true(immediate)

    # Con plazo: espera y falla con timeout al vencer.
    var timed_pool = Pool(cfg, PoolConfig(max_size=1, acquire_timeout_ms=25))
    var held = timed_pool.acquire()
    var timed_out = False
    try:
        var _ = timed_pool.acquire()
    except e:
        timed_out = True
        assert_equal(e.kind, DbErrorKind.timeout)
    assert_true(timed_out)
    timed_pool.release(held^)
    timed_pool.close()
    pool.release(c1^)
    pool.close()


def test_dead_connection_discarded_and_reconnected() raises:
    var cfg = EngineConfig.for_sqlite(":memory:")
    var pool = Pool(cfg, PoolConfig(max_size=1))
    var c = pool.acquire()
    c.close()
    pool.release(c^)
    var st = pool.stats()
    assert_equal(st.total_discarded, Int64(1))
    assert_equal(st.created, 0)
    assert_equal(pool.idle_count(), 0)
    # La siguiente adquisición reconecta (failover) y funciona.
    var c2 = pool.acquire()
    assert_true(c2.ping())
    pool.release(c2^)
    st = pool.stats()
    assert_equal(st.created, 1)
    assert_equal(st.total_created, Int64(2))
    pool.close()


def test_closed_pool_rejects_leases() raises:
    var cfg = EngineConfig.for_sqlite(":memory:")
    var pool = Pool(cfg, PoolConfig(max_size=1))
    with pool.lease() as lease:
        var _ = lease.connection().ping()
    pool.close()
    var rejected = False
    try:
        with pool.lease() as lease:
            var _ = lease.connection().ping()
    except e:
        rejected = True
        assert_equal(e.kind, DbErrorKind.connection)
    assert_true(rejected)


def test_acquire_metrics_recorded() raises:
    var cfg = EngineConfig.for_sqlite(":memory:")
    var pool = Pool(cfg, PoolConfig(max_size=1))
    for _ in range(32):
        with pool.lease() as lease:
            var _ = lease.connection().ping()
    var m = pool.acquire_metrics()
    assert_equal(m.count, UInt64(32))
    assert_true(m.p50_ns() <= m.p99_ns())
    # El percentil se interpola sobre el límite del bucket: puede exceder al
    # máximo observado (cota inferior de WCET) en un ancho de bucket.
    assert_true(m.wcet_ns() >= m.p50_ns())
    assert_true(m.wcet_ns() >= UInt64(1))
    pool.close()


def test_concurrent_leases_with_pool_ref() raises:
    var cfg = EngineConfig.for_sqlite(":memory:")
    var pool = Pool(cfg, PoolConfig(max_size=2, acquire_timeout_ms=2000))
    var ctx = _PoolCtx(pool.ref(), 0)
    var n = 200
    parallel_for[_pool_worker](n, ctx, num_workers=8)
    assert_equal(ctx.fails, 0)
    var st = pool.stats()
    assert_equal(st.total_acquires, Int64(n))
    assert_equal(st.total_releases, Int64(n))
    assert_true(st.created <= 2)
    assert_true(st.total_created <= 2)
    assert_equal(pool.idle_count(), 2)
    pool.close()


def _lease_from_temporary_pool(cfg: EngineConfig) raises -> Lease:
    """Crea un pool local y devuelve un préstamo sin devolver el pool."""
    var pool = Pool(cfg, PoolConfig(max_size=1))
    return pool.lease()


def test_lease_escapes_pool_scope() raises:
    """Un ``Lease`` sobrevive a la destrucción del valor ``Pool``."""
    var lease = _lease_from_temporary_pool(
        EngineConfig.for_sqlite(":memory:")
    )
    var res = lease.connection().query("SELECT 1")
    assert_equal(res.row_count(), 1)
    _ = lease^


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
