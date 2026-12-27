"""Jitter de latencia de DBBridge sobre SQLite (`T-204`/`T-212`).

Mide latencias con `LatencyHistogram`/`TscClock` (sin `usleep` ni sondeo por
contador en la ruta de timeout) y aplica una cota de cordura en host
compartido; en ejecución aislada (`taskset -c 0`) el informe exige
`p99 - p50 < 1 %`.
"""

from std.testing import TestSuite, assert_equal, assert_true

from tux_framework.rt.fastclock import LatencyHistogram, TscClock, read_tsc
from tux_framework_db import EngineConfig, connect

comptime SAMPLES: Int = 256


def test_query_latency_jitter() raises:
    var clock = TscClock.calibrate(200_000)
    var db = connect(EngineConfig.for_sqlite(":memory:"))
    var hist = LatencyHistogram()
    for _ in range(SAMPLES):
        var t0 = read_tsc()
        var res = db.query("SELECT 1")
        assert_equal(res.row(0).int64(0), Int64(1))
        var t1 = read_tsc()
        hist.record(clock.delta_ns(t0, t1))
    var p50 = hist.p50_ns()
    var p99 = hist.p99_ns()
    var wcet = hist.wcet_ns()
    assert_true(p99 >= p50)
    assert_true(wcet >= p99)
    print("db query jitter p50_ns:", p50, "p99_ns:", p99, "wcet_ns:", wcet)
    if p50 > 0:
        print("db query jitter relativo %:", (p99 - p50) * UInt64(100) // p50)
    assert_true(p99 <= p50 * UInt64(16) + UInt64(50_000))
    db.close()


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
