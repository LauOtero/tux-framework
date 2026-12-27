"""Pruebas unitarias del modelo asíncrono: eventos, tareas, streams y grafos."""

from std.testing import TestSuite, assert_equal, assert_false, assert_true

from contracts.errors import HalError, HalErrorKind
from tux_framework.dispatch.table import OpId
from tux_framework.exec.event import Event
from tux_framework.exec.graph import CommandGraph, CommandNode
from tux_framework.exec.stream import Stream
from tux_framework.exec.task import Task


def test_event_lifecycle() raises:
    var ev = Event.completed()
    assert_true(ev.query())
    ev.wait()

    var pending = Event.pending()
    assert_false(pending.query())
    pending.record()
    assert_true(pending.query())
    pending.signal()
    assert_true(pending.query())


def test_task_completed_and_pending() raises:
    var done = Task.completed(42)
    assert_true(done.ready())
    assert_equal(done.wait(), 42)

    var pending = Task.pending(7)
    assert_false(pending.ready())
    assert_true(pending.cancel())
    assert_true(pending.ready())
    assert_false(pending.cancel())

    var blocked = Task.pending(9)
    var raised = False
    try:
        _ = blocked.wait()
    except HalError as error:
        raised = error.kind == HalErrorKind.timeout
    assert_true(raised)


def test_stream_and_graph() raises:
    var stream = Stream(device_id=2)
    var ev = stream.enqueue_event()
    assert_true(ev.query())
    assert_equal(stream.pending, 1)
    stream.wait(ev)
    stream.synchronize()
    assert_equal(stream.pending, 0)

    var graph = stream.capture()
    assert_equal(graph.device_id, Int32(2))
    assert_equal(graph.count(), 0)
    graph.record(CommandNode(OpId.map_f32, 0, 0, 0, 2.0))
    graph.record(CommandNode(OpId.reduce_f32, 0, 0, 0, 0.0))
    assert_equal(graph.count(), 2)
    assert_true(graph.cancel())
    assert_equal(graph.count(), 0)
    assert_false(graph.cancel())


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
