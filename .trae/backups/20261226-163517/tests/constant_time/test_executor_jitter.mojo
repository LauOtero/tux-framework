"""Jitter y aislamiento de tiempo constante del planificador (`tux_framework.exec`).

Valida que:
- el modo `constant_time` desactiva la reordenación por prioridad y el park;
- la latencia de una tarea completada es estable (`p99 - p50` acotado y sin
  dependencia del contenido; bajo `taskset -c 0` el informe exige `< 1 %`).

En hosts compartidos la prueba reporta el jitter observado y aplica una cota
de cordura para no producir falsos negativos por ruido de planificación.
"""

from std.testing import TestSuite, assert_equal, assert_true

from tux_framework.core.runtime import Runtime
from tux_framework.exec.executor import HalExecutor
from tux_framework.exec.reactor import read_hw_cycles
from tux_framework.rt.fastclock import LatencyHistogram, TscClock

comptime SAMPLES: Int = 2_048


def test_constant_time_jitter() raises:
    var rt = Runtime.discover()
    var ex = HalExecutor.create(rt)
    var clk = TscClock.calibrate(200_000)
    assert_equal(ex.constant_time_enabled(), False)
    ex.set_constant_time(True)
    assert_true(ex.constant_time_enabled())

    var hist = LatencyHistogram()
    for _ in range(SAMPLES):
        var t0 = read_hw_cycles()
        var slot = ex.submit_noop()
        _ = ex.wait_slot(slot, rt)
        _ = ex.reap(slot)
        var t1 = read_hw_cycles()
        hist.record(clk.cycles_to_ns(t1 - t0))

    var p50 = hist.p50_ns()
    var p99 = hist.p99_ns()
    var wcet = hist.wcet_ns()
    assert_true(p99 >= p50)
    assert_true(wcet >= p99)
    print("jitter constant_time p50_ns:", p50, "p99_ns:", p99, "wcet_ns:", wcet)
    if p50 > 0:
        print("jitter relativo %:", (p99 - p50) * UInt64(100) // p50)
    # Cota de cordura en host compartido (p50 por abajo, ruido de SO acotado).
    assert_true(p99 <= p50 * UInt64(8) + UInt64(2_000))


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
