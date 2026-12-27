"""Pruebas de métricas de latencia y observabilidad de DBBridge (T-206)."""

from std.testing import TestSuite, assert_equal, assert_true

from tux_framework_db import DbMetrics, EngineConfig, Params, connect


def test_metrics_disabled_by_default() raises:
    var db = connect(EngineConfig.for_sqlite(":memory:"))
    _ = db.execute("SELECT 1")
    assert_equal(db.metrics().count, 0)
    db.close()


def test_metrics_collect_and_reset() raises:
    var db = connect(EngineConfig.for_sqlite(":memory:"))
    db.enable_metrics(True)
    _ = db.execute("CREATE TABLE t (n INTEGER)")
    for i in range(16):
        _ = db.insert("INSERT INTO t (n) VALUES (?)", Params().int64(Int64(i)))
    var res = db.query("SELECT n FROM t ORDER BY n")
    assert_equal(res.row_count(), 16)
    var m = db.metrics()
    assert_true(m.count >= 18)
    assert_true(m.p50_ns() <= m.p99_ns())
    assert_true(m.p99_ns() <= m.wcet_ns())
    assert_true(m.wcet_ns() >= 1)
    db.reset_metrics()
    assert_equal(db.metrics().count, 0)
    db.enable_metrics(False)
    _ = db.query("SELECT 1")
    assert_equal(db.metrics().count, 0)
    db.close()


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
