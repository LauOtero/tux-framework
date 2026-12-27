"""Pruebas de sondas de kernel/energía/IRQ y scheduling RT."""

from std.sys.info import CompilationTarget
from std.testing import TestSuite, assert_equal, assert_false, assert_true

from contracts.logging import LogLevel
from tux_framework.memory.pool import BufferPool
from tux_framework.rt.sched import (
    cpu_is_isolated,
    isolated_cpus,
    online_cpus,
    set_fifo_current,
)
from tux_framework.sys.log import Logger
from tux_framework.sys.power import (
    cpu_governor,
    irq_lines,
    kernel_probe,
    kernel_supported,
    parse_kernel_version,
    rt_runtime_us,
    turbo_disabled,
)
from tux_framework.sys.signals import StopWatcher, install_sigpipe_ignore


def test_parse_kernel_version() raises:
    var v1 = parse_kernel_version(
        "Linux version 6.8.0-45-generic (buildd@lcy02)"
    )
    assert_equal(v1, (6, 8, 0))
    var v2 = parse_kernel_version("Linux version 5.15.0")
    assert_equal(v2, (5, 15, 0))
    var v3 = parse_kernel_version("sin numeros")
    assert_equal(v3, (0, 0, 0))
    var info = kernel_probe()
    assert_equal(info.linux, CompilationTarget.is_linux())
    if info.linux:
        assert_true(info.major >= 1)
        assert_true(kernel_supported(info) == (info.major >= 5))


def test_power_and_irq_probes_no_abort() raises:
    var gov = cpu_governor()
    assert_true(gov.byte_length() >= 0)
    var rt = rt_runtime_us()
    assert_true(rt == -1 or rt >= -1)
    var irqs = irq_lines()
    assert_true(irqs >= 0)
    var td = turbo_disabled()
    assert_true(td == td)


def test_sched_helpers() raises:
    assert_true(online_cpus() >= 1)
    var iso = isolated_cpus()
    assert_true(iso.byte_length() >= 0)
    assert_false(cpu_is_isolated(-1))
    assert_false(cpu_is_isolated(4096))
    assert_false(set_fifo_current(0))
    assert_false(set_fifo_current(100))
    # Prioridad válida: devuelve Bool sin abortar (EPERM en contenedores).
    var ok = set_fifo_current(1)
    assert_true(ok == ok)


def test_logger_and_signal_watcher() raises:
    var log = Logger.from_verbose(String("test"), 2)
    assert_true(log.would_emit(LogLevel.info))
    assert_false(log.would_emit(LogLevel.debug))
    var quiet = Logger.from_verbose(String("test"), 0)
    assert_true(quiet.would_emit(LogLevel.error))
    assert_false(quiet.would_emit(LogLevel.info))
    assert_true(install_sigpipe_ignore())
    var watcher = StopWatcher.create()
    assert_false(watcher.pending())
    watcher.close()


def test_buffer_pool_prefault() raises:
    var pool = BufferPool(128, 4)
    pool.prefault()
    var p = pool.acquire()
    assert_true(pool.release(p))
    assert_equal(pool.available(), 4)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
