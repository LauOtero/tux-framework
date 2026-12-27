"""Pruebas de rendimiento: la separación modular no introduce sobrecarga.

Umbrales holgados para host compartido; imprimen las métricas medidas para
comparar contra el presupuesto del proyecto (`resolve` ≤ 5 µs/op, sin
asignaciones dinámicas, telemetría de coste cero por defecto).
"""

from std.sys.info import size_of
from std.testing import TestSuite, assert_equal, assert_true
from std.time import perf_counter_ns

import tux_framework.api.hal as hal
from integrity.fec.gf256 import gf8_mul
from tux_framework.backend.cpu_simd import crc32c
from memory.arena import ArenaAllocator
from tux_framework.core.telemetry import Telemetry
from tux_framework.dispatch.table import OpId


def test_dispatch_resolve_under_budget() raises:
    var rt = hal.discover()
    for _ in range(256):
        var warm = rt.table.resolve(OpId.map_f32, 4096)
        _ = warm.threshold

    var iters = 20000
    var enabled = 0
    var t0 = Int(perf_counter_ns())
    for i in range(iters):
        var slot = rt.table.resolve(OpId.map_f32, 1024 + (i & 1023))
        if slot.enabled:
            enabled += 1
    var elapsed = Int(perf_counter_ns()) - t0
    var ns_per_op = elapsed // iters
    print("resolve: {} ns/op ({} ops, {} habilitados)".format(ns_per_op, iters, enabled))
    assert_equal(enabled, iters)
    assert_true(ns_per_op < 5000)


def test_cpu_simd_throughput() raises:
    var rt = hal.discover()
    comptime N = 1 << 20
    comptime REPS = 8
    var arena = ArenaAllocator(capacity=N * 8, alignment=64)
    var src = arena.allocate_unchecked(N * 4, 64).unsafe_bitcast[Float32]()
    var dst = arena.allocate_unchecked(N * 4, 64).unsafe_bitcast[Float32]()
    for i in range(N):
        src.unsafe_store(i, Float32(i & 63) * 0.25)
    hal.scale_f32(rt, src, dst, N, 2.0)

    var t0 = Int(perf_counter_ns())
    for _ in range(REPS):
        hal.scale_f32(rt, src, dst, N, 2.0)
    var elapsed = Int(perf_counter_ns()) - t0
    if elapsed < 1:
        elapsed = 1
    var traffic = UInt64(REPS) * UInt64(N) * UInt64(8)
    var mb_s = Int((traffic * UInt64(1000)) // UInt64(elapsed))
    print("scale_f32: {} MB/s ({} B en {} ns)".format(mb_s, traffic, elapsed))
    assert_true(mb_s > 1000)
    _ = arena.capacity_bytes()


def test_shared_gf256_and_crc_overhead() raises:
    var iters = 200_000
    var acc = UInt8(1)
    var t0 = Int(perf_counter_ns())
    for i in range(iters):
        acc = gf8_mul(acc, UInt8((i & 3) + 2))
    var elapsed = Int(perf_counter_ns()) - t0
    print("gf8_mul: {} ops en {} ns (acc={})".format(iters, elapsed, acc))
    assert_true(elapsed < iters * 50)

    comptime CRC_BYTES = 65536
    comptime CRC_REPS = 16
    var payload = List[UInt8](length=CRC_BYTES, fill=0x5A)
    var c = crc32c(payload.unsafe_ptr(), CRC_BYTES)
    var t1 = Int(perf_counter_ns())
    for _ in range(CRC_REPS):
        c = crc32c(payload.unsafe_ptr(), CRC_BYTES)
    var crc_elapsed = Int(perf_counter_ns()) - t1
    if crc_elapsed < 1:
        crc_elapsed = 1
    var crc_mb_s = Int(
        (UInt64(CRC_REPS) * UInt64(CRC_BYTES) * UInt64(1000))
        // UInt64(crc_elapsed)
    )
    print("crc32c: {} MB/s (c={})".format(crc_mb_s, c))
    assert_true(c != UInt32(0))
    assert_true(crc_mb_s > 20)


def test_zero_cost_telemetry_preserved() raises:
    # La separación no debe introducir estado global ni sobrecoste por defecto.
    assert_equal(size_of[Telemetry](), 0)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
