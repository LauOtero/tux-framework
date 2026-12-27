"""Pruebas del reloj Q32.32, histograma WCET y aislamiento (`tux_framework.rt`)."""

from std.collections import Array
from std.testing import TestSuite, assert_equal, assert_false, assert_true

from contracts.errors import HalError, HalErrorKind
from tux_framework.rt.fastclock import (
    BUCKET_NS,
    HEARTBEAT_TIMEOUT_NS,
    HIST_BUCKETS,
    SPIKE_THRESHOLD_NS,
    LatencyHistogram,
    TscClock,
    Watchdog,
    affinity_cpu_mask,
    affinity_mask_for_cpus,
    heartbeat_expired,
    mlock_all,
    pin_to_cpu,
    pin_to_cpus,
    read_tsc,
)


def test_tsc_clock_q32_conversion() raises:
    var clk = TscClock.from_freq(3_000_000_000)
    # 3000 ciclos a 3 GHz = 1000 ns exactos (con redondeo).
    assert_equal(clk.cycles_to_ns(3000), UInt64(1000))
    assert_equal(clk.delta_ns(100, 3100), UInt64(1000))
    assert_equal(clk.delta_ns(3100, 100), UInt64(0))

    var g1 = TscClock.from_freq(1_000_000_000)
    assert_equal(g1.cycles_to_ns(1234), UInt64(1234))
    assert_equal(g1.cycles_to_ns(0), UInt64(0))

    # Frecuencia desconocida: identidad (sin escala).
    var unknown = TscClock.from_freq(0)
    assert_equal(unknown.mult_q32, UInt64(0))
    assert_equal(unknown.cycles_to_ns(777), UInt64(777))

    # Lectura real del contador no aborta y es no negativa.
    var t = read_tsc()
    assert_true(t >= UInt64(0))

    # Calibración acotada contra perf_counter_ns (ventana 200 µs).
    var cal = TscClock.calibrate(200_000)
    assert_true(cal.tsc_freq_hz >= UInt64(1_000_000))
    assert_true(cal.cycles_to_ns(UInt64(1000)) >= UInt64(1))


def test_heartbeat_expiry() raises:
    assert_false(heartbeat_expired(0, HEARTBEAT_TIMEOUT_NS))
    assert_true(heartbeat_expired(0, HEARTBEAT_TIMEOUT_NS + 1))
    assert_false(heartbeat_expired(1000, 500))
    assert_true(heartbeat_expired(1000, 1000 + 2_000_001))


def test_latency_histogram_percentiles() raises:
    assert_equal(BUCKET_NS, UInt64(25))
    assert_equal(HIST_BUCKETS, 4096)
    var hist = LatencyHistogram()
    assert_equal(hist.samples, UInt32(0))
    assert_equal(hist.p50_ns(), UInt64(0))
    assert_equal(hist.p999_ns(), UInt64(0))

    for i in range(100):
        hist.record(UInt64(i * 100))
    assert_equal(hist.samples, UInt32(100))
    assert_equal(hist.wcet_ns(), UInt64(9900))
    assert_equal(hist.p50_ns(), UInt64(4925))
    assert_equal(hist.p99_ns(), UInt64(9825))
    assert_equal(hist.p999_ns(), UInt64(9925))

    # Muestras por encima del rango: cubeta final + overflow; wcet exacto.
    hist.record(UInt64(200_000))
    assert_equal(hist.overflow, UInt32(1))
    assert_equal(hist.wcet_ns(), UInt64(200_000))
    assert_equal(hist.percentile_permille(1000), UInt64(HIST_BUCKETS) * UInt64(BUCKET_NS))


def test_affinity_mask_and_validation() raises:
    var m = affinity_cpu_mask(3)
    assert_equal(len(m), 128)
    assert_equal(m[0], UInt8(8))
    assert_equal(m[1], UInt8(0))
    var m_hi = affinity_cpu_mask(42)
    assert_equal(m_hi[5], UInt8(4))
    var m_oob = affinity_cpu_mask(5000)
    for i in range(128):
        assert_equal(m_oob[i], UInt8(0))

    var raised = False
    var kind = HalErrorKind.device_fault
    try:
        pin_to_cpu(-1)
    except HalError as err:
        raised = True
        kind = err.kind
    assert_true(raised)
    assert_true(kind == HalErrorKind.invalid_argument)
    raised = False
    try:
        pin_to_cpu(2000)
    except HalError as err:
        raised = True
        kind = err.kind
    assert_true(raised)
    assert_true(kind == HalErrorKind.invalid_argument)

    # Máscara y validación de conjuntos de CPUs (p. ej. hermanos SMT).
    var cpus = Array[UInt32, 3]()
    cpus[0] = UInt32(1)
    cpus[1] = UInt32(3)
    cpus[2] = UInt32(42)
    var mset = affinity_mask_for_cpus(cpus.unsafe_ptr().as_imm(), 3)
    assert_equal(mset[0], UInt8(10))
    assert_equal(mset[5], UInt8(4))
    raised = False
    try:
        pin_to_cpus(cpus.unsafe_ptr().as_imm(), 0)
    except HalError as err:
        raised = True
        kind = err.kind
    assert_true(raised)
    assert_true(kind == HalErrorKind.invalid_argument)
    var bad_cpus = Array[UInt32, 1]()
    bad_cpus[0] = UInt32(2000)
    raised = False
    try:
        pin_to_cpus(bad_cpus.unsafe_ptr().as_imm(), 1)
    except HalError as err:
        raised = True
        kind = err.kind
    assert_true(raised)
    assert_true(kind == HalErrorKind.invalid_argument)

    # Wrapper FFI: no aborta; 0 en éxito o código negativo de error.
    assert_true(mlock_all(0) <= 0)


def test_histogram_stats_spikes_and_watchdog() raises:
    assert_equal(SPIKE_THRESHOLD_NS, UInt64(10_000))
    var hist = LatencyHistogram()
    assert_equal(hist.min_ns_observed(), UInt64(0))
    assert_equal(hist.mean_ns(), UInt64(0))
    assert_equal(hist.stddev_ns(), UInt64(0))
    assert_equal(hist.spike_count(), UInt32(0))
    for i in range(1, 11):
        hist.record(UInt64(i * 100))
    assert_equal(hist.min_ns_observed(), UInt64(100))
    assert_equal(hist.mean_ns(), UInt64(550))
    assert_equal(hist.stddev_ns(), UInt64(287))
    assert_equal(hist.spike_count(), UInt32(0))
    hist.record(UInt64(10_001))
    assert_equal(hist.spike_count(), UInt32(1))
    hist.record(UInt64(10_000))
    assert_equal(hist.spike_count(), UInt32(1))

    var wd = Watchdog.create(1_000)
    assert_false(wd.expired(5_000))
    wd.kick(5_000)
    assert_equal(wd.elapsed_ns(5_600), UInt64(600))
    assert_false(wd.expired(6_000))
    assert_true(wd.expired(6_001))


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
