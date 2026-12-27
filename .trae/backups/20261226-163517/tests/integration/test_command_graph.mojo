"""Pruebas de CommandGraph ejecutable sin malloc (Fase IV-B)."""

from std.memory import unsafe_stack_allocation
from std.testing import TestSuite, assert_equal, assert_false, assert_true

from contracts.errors import HalError, HalErrorKind
from tux_framework.core.runtime import Runtime
from tux_framework.dispatch.table import OpId
from tux_framework.exec.graph import CommandGraph, CommandNode, MAX_GRAPH_NODES
from tux_framework.exec.stream import Stream


def test_graph_fifo_replay_and_prepare() raises:
    var rt = Runtime.discover()
    var a = unsafe_stack_allocation[8, Float32]()
    var b = unsafe_stack_allocation[8, Float32]()
    var c = unsafe_stack_allocation[8, Float32]()
    var out = unsafe_stack_allocation[1, Float32]()
    for i in range(8):
        a.unsafe_store(i, Float32(Float64(i + 1)))
    var graph = CommandGraph(0)
    graph.record(
        CommandNode(
            OpId.map_f32, UInt64(Int(a)), UInt64(Int(b)), 8, 2.0
        )
    )
    graph.record(
        CommandNode(
            OpId.map_f32, UInt64(Int(b)), UInt64(Int(c)), 8, 3.0
        )
    )
    graph.record(
        CommandNode(
            OpId.reduce_f32, UInt64(Int(c)), UInt64(Int(out)), 8, 0.0
        )
    )
    assert_equal(graph.count(), 3)
    assert_false(graph.is_prepared())
    var executed = graph.replay(rt)
    assert_equal(executed, 3)
    assert_true(graph.is_prepared())
    for i in range(8):
        assert_equal(c.unsafe_load(i), Float32(Float64((i + 1) * 6)))
    assert_equal(out.unsafe_load(0), Float32(216.0))

    for i in range(8):
        a.unsafe_store(i, Float32(2.0))
    assert_equal(graph.replay(rt), 3)
    assert_true(graph.is_prepared())
    for i in range(8):
        assert_equal(c.unsafe_load(i), Float32(12.0))
    assert_equal(out.unsafe_load(0), Float32(96.0))


def test_graph_repeat_five_times() raises:
    var rt = Runtime.discover()
    var src = unsafe_stack_allocation[4, Float32]()
    var dst = unsafe_stack_allocation[4, Float32]()
    var sum = unsafe_stack_allocation[1, Float32]()
    for i in range(4):
        src.unsafe_store(i, Float32(Float64(i + 1)))
    var graph = CommandGraph(0)
    graph.record(
        CommandNode(
            OpId.generic, UInt64(Int(src)), UInt64(Int(dst)), 4, 2.0
        )
    )
    graph.record(
        CommandNode(
            OpId.reduce_f32, UInt64(Int(dst)), UInt64(Int(sum)), 4, 0.0
        )
    )
    for _ in range(5):
        assert_equal(graph.replay(rt), 2)
        for i in range(4):
            assert_equal(dst.unsafe_load(i), Float32(Float64((i + 1) * 2)))
        assert_equal(sum.unsafe_load(0), Float32(20.0))


def test_graph_capacity_cancel_and_reuse() raises:
    var rt = Runtime.discover()
    var graph = CommandGraph(7)
    for _ in range(MAX_GRAPH_NODES):
        graph.record(CommandNode(OpId.map_f32, 0, 0, 0, 0.0))
    assert_equal(graph.count(), MAX_GRAPH_NODES)
    var full = False
    var full_kind = HalErrorKind.invalid_argument
    try:
        graph.record(CommandNode(OpId.map_f32, 0, 0, 0, 0.0))
    except HalError as err:
        full = True
        full_kind = err.kind
    assert_true(full)
    assert_true(full_kind == HalErrorKind.out_of_memory)

    assert_true(graph.cancel())
    assert_equal(graph.count(), 0)
    assert_false(graph.cancel())
    assert_equal(graph.replay(rt), 0)

    var src = unsafe_stack_allocation[2, Float32]()
    var dst = unsafe_stack_allocation[2, Float32]()
    src.unsafe_store(0, Float32(5.0))
    src.unsafe_store(1, Float32(6.0))
    graph.record(
        CommandNode(
            OpId.map_f32, UInt64(Int(src)), UInt64(Int(dst)), 2, 2.0
        )
    )
    assert_equal(graph.replay(rt), 1)
    assert_equal(dst.unsafe_load(1), Float32(12.0))


def test_graph_validation_errors() raises:
    var rt = Runtime.discover()
    var graph = CommandGraph(3)
    var raised = False
    var kind = HalErrorKind.invalid_argument
    try:
        graph.record(CommandNode(OpId.map_f32, 0, 0, -1, 1.0))
    except HalError as err:
        raised = True
        kind = err.kind
    assert_true(raised)
    assert_true(kind == HalErrorKind.invalid_argument)

    graph.record(CommandNode(OpId.map_f32, 0, 0, 4, 2.0))
    raised = False
    try:
        _ = graph.replay(rt)
    except HalError as err:
        raised = err.kind == HalErrorKind.invalid_argument
    assert_true(raised)

    _ = graph.cancel()
    graph.record(CommandNode(OpId.infer, 0, 0, 1, 0.0))
    raised = False
    try:
        _ = graph.replay(rt)
    except HalError as err:
        raised = err.kind == HalErrorKind.not_supported
    assert_true(raised)

    _ = graph.cancel()
    graph.record(CommandNode(OpId.crc32c, 0, 0, 1, 0.0))
    raised = False
    try:
        _ = graph.replay(rt)
    except HalError as err:
        raised = err.kind == HalErrorKind.invalid_argument
    assert_true(raised)


def test_graph_crc_and_node_accessor() raises:
    var rt = Runtime.discover()
    var data = unsafe_stack_allocation[9, UInt8]()
    var text = "123456789"
    var bytes = text.as_bytes()
    for i in range(9):
        data.unsafe_store(i, bytes[i])
    var crc_out = unsafe_stack_allocation[1, UInt32]()
    var graph = CommandGraph(0)
    graph.record(
        CommandNode(
            OpId.crc32c, UInt64(Int(data)), UInt64(Int(crc_out)), 9, 0.0
        )
    )
    var n = graph.node(0)
    assert_true(n.op == OpId.crc32c)
    assert_equal(graph.replay(rt), 1)
    assert_equal(crc_out.unsafe_load(0), UInt32(0xE3069283))

    var out_of_range = False
    try:
        _ = graph.node(5)
    except HalError as err:
        out_of_range = err.kind == HalErrorKind.invalid_argument
    assert_true(out_of_range)


def test_stream_graph_integration() raises:
    var rt = Runtime.discover()
    var src = unsafe_stack_allocation[4, Float32]()
    var dst = unsafe_stack_allocation[4, Float32]()
    for i in range(4):
        src.unsafe_store(i, Float32(1.5))
    var stream = Stream(device_id=4)
    var graph = stream.capture()
    assert_equal(graph.device_id, Int32(4))
    graph.record(
        CommandNode(
            OpId.map_f32, UInt64(Int(src)), UInt64(Int(dst)), 4, 2.0
        )
    )
    var ev = stream.enqueue_graph(graph, rt)
    assert_true(ev.query())
    assert_equal(stream.pending, 1)
    assert_equal(dst.unsafe_load(0), Float32(3.0))

    var task = stream.submit_graph(graph, rt)
    assert_true(task.ready())
    assert_equal(task.wait(), 1)
    assert_equal(stream.pending, 2)
    assert_true(stream.cancel())
    assert_equal(stream.pending, 0)
    assert_false(stream.cancel())


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
