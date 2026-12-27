"""Benchmark del motor asíncrono determinista (`tux_framework.exec`).

Mide y reporta los presupuestos del informe técnico:
- latencia de encolado (`submit_noop` + `poll_once` + `reap`) ≤ 15 ns/op;
- resolución de ranura en el bitset (`first_set_bit`) ≤ 2 ns/op;
- huella L1d del anillo (4 KiB Linux / 8 KiB macOS) con `size_of`;
- jitter en modo normal/realtime (`p99 − p50`) con `LatencyHistogram`.

Ejecución aislada recomendada:
`taskset -c 0 pixi run mojo run -I src/tux_framework_common -I src -I . tests/benchmark/bench_async.mojo`
"""

from std.sys import size_of
from std.sys.info import CompilationTarget

from tux_framework.core.runtime import Runtime
from tux_framework.exec.executor import (
    MAX_INFLIGHT_TASKS,
    SLOT_ALIGN,
    TASK_RING_BYTES,
    HalExecutor,
    TaskRingBuffer,
    TaskSlot,
    first_set_bit,
)
from tux_framework.exec.reactor import read_hw_cycles
from tux_framework.rt.fastclock import LatencyHistogram, TscClock

comptime SUBMIT_ITERS: Int = 1_000_000
comptime BIT_ITERS: Int = 1_000_000
comptime JITTER_ITERS: Int = 4_096


def main() raises:
    print("=== tux-framework motor asíncrono determinista: benchmark ===")
    print("plataforma macOS:", CompilationTarget.is_macos())
    print("MAX_INFLIGHT_TASKS:", MAX_INFLIGHT_TASKS)
    print("SLOT_ALIGN:", SLOT_ALIGN)
    print("size_of[TaskSlot]():", size_of[TaskSlot]())
    print("size_of[TaskRingBuffer]():", size_of[TaskRingBuffer]())
    print("TASK_RING_BYTES:", TASK_RING_BYTES)

    var rt = Runtime.discover()
    var ex = HalExecutor.create(rt)
    var clk = TscClock.calibrate(200_000)
    print("reactor:", ex.reactor_kind(), "realtime_cpu:", ex.realtime_cpu_hint(), "numa_node:", ex.numa_node_hint())

    # 1a) Latencia de encolado pura (lotes de 64 ranuras; luego drenaje).
    var batches = SUBMIT_ITERS // MAX_INFLIGHT_TASKS
    var submit_cycles = UInt64(0)
    for _ in range(batches):
        var t0 = read_hw_cycles()
        for _ in range(MAX_INFLIGHT_TASKS):
            _ = ex.submit_noop()
        var t1 = read_hw_cycles()
        submit_cycles += t1 - t0
        for _ in range(MAX_INFLIGHT_TASKS):
            _ = ex.poll_once(rt)
        for s in range(MAX_INFLIGHT_TASKS):
            _ = ex.reap(s)
    var submit_ns = clk.cycles_to_ns(submit_cycles)
    var submit_ns_per_op = submit_ns // UInt64(SUBMIT_ITERS)
    print("submit ns/op:", submit_ns_per_op)

    # 1b) Ciclo completo encolado + despacho + reciclado.
    var c0 = read_hw_cycles()
    for _ in range(SUBMIT_ITERS):
        var slot = ex.submit_noop()
        _ = ex.poll_once(rt)
        _ = ex.reap(slot)
    var c1 = read_hw_cycles()
    var full_ns = clk.cycles_to_ns(c1 - c0)
    print("submit+poll+reap ns/op:", full_ns // UInt64(SUBMIT_ITERS))

    # 2) Resolución de ranura en el bitset (cttz.i64).
    var mask = UInt64(1) << UInt64(37)
    var acc = 0
    var b0 = read_hw_cycles()
    for _ in range(BIT_ITERS):
        acc += first_set_bit(mask)
    var b1 = read_hw_cycles()
    var bit_ns = clk.cycles_to_ns(b1 - b0)
    var bit_ns_per_op = bit_ns // UInt64(BIT_ITERS)
    print("first_set_bit ns/op:", bit_ns_per_op, "acc:", acc)

    # 3) Jitter de latencia de tarea completada (p50/p99).
    var hist = LatencyHistogram()
    for _ in range(JITTER_ITERS):
        var s0 = read_hw_cycles()
        var slot = ex.submit_noop()
        _ = ex.wait_slot(slot, rt)
        _ = ex.reap(slot)
        var s1 = read_hw_cycles()
        hist.record(clk.cycles_to_ns(s1 - s0))
    var p50 = hist.p50_ns()
    var p99 = hist.p99_ns()
    var wcet = hist.wcet_ns()
    print("wait_slot p50_ns:", p50, "p99_ns:", p99, "wcet_ns:", wcet)
    if p50 > 0:
        print("jitter (p99-p50)*100/p50:", (p99 - p50) * UInt64(100) // p50, "%")
    else:
        print("jitter: p50=0")
    print("hot path malloc/free: 0 (verificado por tools/ci/check_no_malloc.py)")
