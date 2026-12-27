"""Pruebas del motor asíncrono determinista (`tux_framework.exec`).

Cubre el reactor nativo (Linux/macOS), los intrínsecos ISA, la huella del
anillo de 64 ranuras, las máscaras O(1), el watchdog WCET, la cuarentena,
el modo `constant_time`, la reproducción de grafos y las primitivas
corrutina (`coro_ops`).
"""

from std.collections import Array
from std.memory import MutPointer, unsafe_stack_allocation
from std.origin import MutUnsafeUntrackedOrigin
from std.sys import size_of
from std.sys.info import CompilationTarget
from std.testing import TestSuite, assert_equal, assert_false, assert_true

from contracts.capabilities import CapabilitySet
from contracts.errors import HalError, HalErrorKind
from tux_framework.core.runtime import Runtime
from tux_framework.dispatch.table import OpId
from tux_framework.exec.coro_ops import (
    event_word,
    event_words,
    run_await_event,
    run_await_join,
    run_await_race,
    await_event,
    await_join,
    await_race,
)
from tux_framework.exec.event import Event
from tux_framework.exec.executor import (
    MAX_INFLIGHT_TASKS,
    SLOT_ALIGN,
    TASK_RING_BYTES,
    HalExecutor,
    TaskResult,
    TaskRingBuffer,
    TaskSlot,
    TaskState,
    first_set_bit,
    popcount64,
    replay_graph_exec,
)
from tux_framework.exec.graph import CommandGraph, CommandNode
from tux_framework.exec.reactor import (
    PARK_SLICE_NS,
    SPIN_BUDGET_CYCLES,
    Reactor,
    ReactorKind,
    cpu_relax,
    read_hw_cycles,
)
from tux_framework.rt.fastclock import TscClock


def test_reactor_intrinsics() raises:
    var a = read_hw_cycles()
    cpu_relax()
    var b = read_hw_cycles()
    assert_true(b >= a)
    assert_true(SPIN_BUDGET_CYCLES == 4000)
    assert_true(PARK_SLICE_NS == 50_000)

    var r_busy = Reactor.create(CapabilitySet(0), allow_io_uring=False)
    assert_true(r_busy.kind == ReactorKind.epoll or r_busy.kind == ReactorKind.busy)
    r_busy.park_ns(1000)
    r_busy.notify()

    var r_full = Reactor.create(CapabilitySet(0), allow_io_uring=True)
    assert_true(
        r_full.kind == ReactorKind.io_uring
        or r_full.kind == ReactorKind.epoll
        or r_full.kind == ReactorKind.busy
    )
    r_full.park_ns(1000)
    var desc = r_full.describe()
    assert_true(desc.byte_length() > 0)


def test_reactor_wait_flag() raises:
    var r = Reactor.create(CapabilitySet(0), allow_io_uring=False)
    var clk = TscClock.from_freq(UInt64(1_000_000_000))
    var flag = unsafe_stack_allocation[1, UInt32]()
    flag.unsafe_store(0, UInt32(0))
    var addr = Int(flag)
    var w1 = r.wait_flag(addr, UInt64(10_000), clk)
    assert_false(w1)
    var ev_sig = Event.from_atomic_addr(addr)
    ev_sig.signal()
    var w2 = r.wait_flag(addr, UInt64(10_000), clk)
    var w3 = r.wait_flag(addr, UInt64(0), clk, allow_park=False)
    assert_true(w2)
    assert_true(w3)


def test_layout_and_bitsets() raises:
    assert_equal(SLOT_ALIGN, 128 if CompilationTarget.is_macos() else 64)
    assert_equal(MAX_INFLIGHT_TASKS, 64)
    assert_equal(TASK_RING_BYTES, 64 * SLOT_ALIGN)
    assert_equal(size_of[TaskSlot](), SLOT_ALIGN)
    assert_equal(size_of[TaskRingBuffer](), TASK_RING_BYTES)
    assert_equal(first_set_bit(UInt64(1)), 0)
    assert_equal(first_set_bit(UInt64(1) << UInt64(17)), 17)
    assert_equal(first_set_bit(UInt64(1) << UInt64(63)), 63)
    assert_equal(popcount64(UInt64(0)), 0)
    assert_equal(popcount64(UInt64(0b101101)), 4)
    assert_equal(popcount64(~UInt64(0)), 64)


def test_executor_lifecycle_and_modes() raises:
    var rt = Runtime.discover()
    var ex = HalExecutor.create(rt)
    assert_true(ex.realtime_cpu_hint() >= -1)
    assert_true(ex.numa_node_hint() >= 0)
    assert_true(ex.device_numa_node(rt, Int32(-1)) >= 0)

    var s0 = ex.submit_noop()
    assert_true(s0 >= 0)
    var s1 = ex.submit_noop()
    assert_true(s1 > s0)
    assert_equal(ex.active_count(), 2)
    assert_equal(ex.ready_count(), 2)
    assert_true(ex.state_of(s0) == TaskState.ready)
    var ran = ex.poll_once(rt)
    assert_equal(ran, s0)
    assert_true(ex.state_of(s0) == TaskState.completed)
    assert_equal(ex.result_of(s0), Int64(0))
    assert_true(ex.is_ready(s0))
    var n = ex.wait_slot(s1, rt)
    assert_equal(n, Int64(0))
    assert_true(ex.reap(s0))
    assert_true(ex.reap(s1))
    assert_equal(ex.active_count(), 0)
    assert_false(ex.reap(s0))

    # Prioridad realtime sobre normal y FIFO en modo constant_time.
    var a = ex.submit_noop(Int32(-1), UInt32(0))
    var b = ex.submit_event_wait(Event.completed(), Int32(-1), UInt32(0), True)
    var first = ex.poll_once(rt)
    assert_equal(first, b)
    assert_equal(ex.poll_once(rt), a)
    assert_true(ex.reap(a))
    assert_true(ex.reap(b))

    ex.set_constant_time(True)
    assert_true(ex.constant_time_enabled())
    var c = ex.submit_noop()
    var d = ex.submit_event_wait(Event.completed(), Int32(-1), UInt32(0), True)
    var first_ct = ex.poll_once(rt)
    assert_equal(first_ct, c)
    assert_equal(ex.poll_once(rt), d)
    assert_true(ex.reap(c))
    assert_true(ex.reap(d))
    ex.set_constant_time(False)

    # Cancelación cooperativa y drenaje de shutdown.
    var pend = ex.submit_event_wait(Event.pending(), Int32(-1), UInt32(0), False)
    assert_true(ex.cancel_slot(pend))
    var drained = ex.shutdown()
    assert_true(drained >= 0)
    var cancel_ran = ex.poll_once(rt)
    assert_equal(cancel_ran, pend)
    assert_equal(ex.state_of(pend), TaskState.cancelled)
    assert_true(ex.reap(pend))


def test_executor_event_wait_and_watchdog() raises:
    var rt = Runtime.discover()
    var ex = HalExecutor.create(rt)
    var flag = Array[UInt32, 1](fill=UInt32(0))
    var addr = Int(flag.unsafe_ptr())
    var ev = Event.from_atomic_addr(addr)
    var slot = ex.submit_event_wait(ev, Int32(-1), UInt32(0), False)
    assert_true(slot >= 0)
    assert_equal(ex.poll_once(rt), -1)
    assert_true(ex.state_of(slot) == TaskState.pending)
    var ev_sig2 = Event.from_atomic_addr(addr)
    ev_sig2.signal()
    var ran = ex.poll_once(rt)
    assert_equal(ran, slot)
    assert_true(ex.state_of(slot) == TaskState.completed)
    assert_equal(ex.result_of(slot), Int64(1))
    assert_true(ex.reap(slot))

    # Watchdog: presupuesto vencido -> timeout (normal) y wcet_exceeded (RT).
    var s_norm = ex.submit_event_wait(Event.pending(), Int32(-1), UInt32(5_000), False)
    var err_norm = False
    try:
        _ = ex.wait_slot(s_norm, rt)
    except HalError as e:
        err_norm = e.kind == HalErrorKind.timeout or e.kind == HalErrorKind.wcet_exceeded
    assert_true(err_norm)
    assert_true(ex.result_code_of(s_norm) == TaskResult.timeout)
    assert_true(ex.reap(s_norm))

    var s_rt = ex.submit_event_wait(Event.pending(), Int32(-1), UInt32(5_000), True)
    var err_rt = False
    try:
        _ = ex.wait_slot(s_rt, rt)
    except HalError as e:
        err_rt = e.kind == HalErrorKind.wcet_exceeded
    assert_true(err_rt)
    assert_true(ex.result_code_of(s_rt) == TaskResult.wcet_exceeded)
    assert_true(ex.faults >= UInt32(2))
    assert_true(ex.reap(s_rt))

    # Cuarentena automática al vencer una tarea asociada a un dispositivo real.
    var dev_id = rt.graph.get(0).id
    assert_true(rt.graph.get(0).healthy)
    var s_dev = ex.submit_event_wait(Event.pending(), Int32(dev_id), UInt32(5_000), False)
    var dev_failed = False
    try:
        _ = ex.wait_slot(s_dev, rt)
    except HalError as e:
        dev_failed = e.kind == HalErrorKind.timeout or e.kind == HalErrorKind.wcet_exceeded
    assert_true(dev_failed)
    assert_false(rt.graph.get(0).healthy)
    _ = ex.reap(s_dev)


def test_executor_graph_replay() raises:
    var rt = Runtime.discover()
    var ex = HalExecutor.create(rt)
    var a = unsafe_stack_allocation[8, Float32]()
    var b = unsafe_stack_allocation[8, Float32]()
    var c = unsafe_stack_allocation[8, Float32]()
    var out = unsafe_stack_allocation[1, Float32]()
    for i in range(8):
        a.unsafe_store(i, Float32(Float64(i + 1)))
    var graph = CommandGraph(0)
    graph.record(CommandNode(OpId.map_f32, UInt64(Int(a)), UInt64(Int(b)), 8, 2.0))
    graph.record(CommandNode(OpId.map_f32, UInt64(Int(b)), UInt64(Int(c)), 8, 3.0))
    graph.record(CommandNode(OpId.reduce_f32, UInt64(Int(c)), UInt64(Int(out)), 8, 0.0))

    var nodes = replay_graph_exec(graph, rt, ex)
    assert_equal(nodes, 3)
    assert_equal(out.unsafe_load(0), Float32(216.0))
    assert_equal(ex.active_count(), 0)

    # El replay asíncrono directo en el anillo también completa.
    var graph2 = CommandGraph(0)
    graph2.record(CommandNode(OpId.generic, UInt64(Int(a)), UInt64(Int(b)), 8, 1.0))
    var ptr = MutPointer(to=graph2).unsafe_origin_cast[MutUnsafeUntrackedOrigin]()
    var slot = ex.submit_graph_replay(ptr, Event.completed(), Int32(-1), UInt32(0), False)
    assert_true(slot >= 0)
    var done = ex.wait_slot(slot, rt)
    assert_equal(done, Int64(1))
    assert_true(ex.reap(slot))


def test_coro_ops_sync_and_runners() raises:
    var r = Reactor.create(CapabilitySet(0), allow_io_uring=False)
    var rp = MutPointer(to=r).unsafe_origin_cast[MutUnsafeUntrackedOrigin]()
    var done = Event.completed()
    var pend = Event.pending()
    assert_true(await_event(done, Int32(-1), UInt64(0), False, rp))
    var evs = Array[Event, 2](fill=Event.completed())
    assert_true(await_join(evs, Int32(-1), UInt64(0), False, rp))
    assert_equal(await_race(evs, Int32(-1), UInt64(0), False, rp), 0)

    var timed_out = False
    try:
        _ = await_event(pend, Int32(-1), UInt64(5_000), False, rp)
    except HalError as e:
        timed_out = e.kind == HalErrorKind.timeout or e.kind == HalErrorKind.wcet_exceeded
    assert_true(timed_out)

    var empty = Array[Event, 0](fill=Event.completed())
    var invalid = False
    try:
        _ = await_join(empty, Int32(-1), UInt64(0), False, rp)
    except HalError as e:
        invalid = e.kind == HalErrorKind.invalid_argument
    assert_true(invalid)

    # Runners corrutina (tabla escalar).
    var out_ok = run_await_event(event_word(done), -1, 0, False, Int(rp))
    assert_true(out_ok.ok)
    assert_equal(out_ok.index, 0)
    var out_to = run_await_event(event_word(pend), -1, 5000, False, Int(rp))
    assert_false(out_to.ok)
    assert_true(out_to.code == TaskResult.timeout)
    var out_wcet = run_await_event(event_word(pend), -1, 5000, True, Int(rp))
    assert_false(out_wcet.ok)
    assert_true(out_wcet.code == TaskResult.wcet_exceeded)

    var words = event_words[2](evs)
    var j = run_await_join[2](Int(words.unsafe_ptr()), -1, 0, False, Int(rp))
    assert_true(j.ok)
    var rc = run_await_race[2](Int(words.unsafe_ptr()), -1, 0, False, Int(rp))
    assert_true(rc.ok)
    assert_equal(rc.index, 0)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
