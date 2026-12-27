"""Pruebas de colas lock-free, seqlock, snapshot A/B y datapath SIMD."""

from std.testing import TestSuite, assert_equal, assert_false, assert_true

from contracts.errors import HalError, HalErrorKind
from memory.arena import ArenaAllocator
from tux_framework.exec.queue import (
    SNAPSHOT_HDR_BYTES,
    MpmcQueue,
    SeqLock,
    SnapshotAB,
)
from tux_framework.sys.datapath import simd_hash


def test_mpmc_queue_fifo_and_full() raises:
    var arena = ArenaAllocator(capacity=4096, alignment=64)
    var region = arena.allocate(8 * (2 + 4 * 2), 64)
    var q = MpmcQueue.init_memory(region.unsafe_bitcast[UInt64](), 4)
    for i in range(4):
        assert_true(q.push(UInt64(200 + i)))
    assert_false(q.push(UInt64(999)))
    for i in range(4):
        var v = q.pop()
        assert_true(Bool(v))
        assert_equal(v.value(), UInt64(200 + i))
    assert_false(Bool(q.pop()))
    # Reutilización tras envolver.
    for i in range(9):
        assert_true(q.push(UInt64(i * 3)))
        var v = q.pop()
        assert_true(Bool(v))
        assert_equal(v.value(), UInt64(i * 3))

    # Capacidades inválidas.
    var raised = False
    try:
        _ = MpmcQueue.init_memory(region.unsafe_bitcast[UInt64](), 3)
    except HalError as err:
        raised = err.kind == HalErrorKind.invalid_argument
    assert_true(raised)


def test_seqlock_reader_writer_protocol() raises:
    var arena = ArenaAllocator(capacity=1024, alignment=64)
    var word = arena.allocate(8, 64)
    var lock = SeqLock.init_memory(word.unsafe_bitcast[UInt64]())
    var r0 = lock.read_begin()
    assert_equal(r0, UInt64(0))
    assert_false(lock.read_retry(r0))
    var token = lock.write_begin()
    assert_equal(token & UInt64(1), UInt64(1))
    assert_true(lock.read_retry(r0))
    lock.write_end(token)
    var r1 = lock.read_begin()
    assert_equal(r1, UInt64(2))
    assert_false(lock.read_retry(r1))


def test_snapshot_ab_write_and_optimistic_read() raises:
    var arena = ArenaAllocator(capacity=4096, alignment=64)
    var buf_bytes = 64
    var region = arena.allocate(
        (SNAPSHOT_HDR_BYTES + 2 * buf_bytes + 63) // 64 * 64 + 64, 64
    )
    var snap = SnapshotAB.init_memory(region, buf_bytes)
    var payload = List[UInt8](length=32, fill=0)
    for i in range(32):
        payload[i] = UInt8(i + 1)
    snap.write(payload.unsafe_ptr(), 32)
    var seq = snap.read_begin()
    var idx = snap.active_index()
    var view = snap.buffer_ptr(idx)
    for i in range(32):
        assert_equal(view.unsafe_load(i), UInt8(i + 1))
    assert_false(snap.read_retry(seq))
    assert_equal(idx, 1)

    # Segunda escritura alterna al búfer A y actualiza la secuencia.
    for i in range(32):
        payload[i] = UInt8(200 - i)
    snap.write(payload.unsafe_ptr(), 32)
    var seq2 = snap.read_begin()
    assert_true(seq2 > seq)
    var idx2 = snap.active_index()
    assert_equal(idx2, 0)
    var view2 = snap.buffer_ptr(idx2)
    for i in range(32):
        assert_equal(view2.unsafe_load(i), UInt8(200 - i))

    var raised = False
    try:
        snap.write(payload.unsafe_ptr(), buf_bytes + 1)
    except HalError as err:
        raised = err.kind == HalErrorKind.invalid_argument
    assert_true(raised)


def test_datapath_hash() raises:
    var src = List[UInt8](length=100, fill=0)
    for i in range(100):
        src[i] = UInt8((i * 13 + 3) & 0xFF)
    var h1 = simd_hash(src.unsafe_ptr(), 100)
    assert_equal(h1, simd_hash(src.unsafe_ptr(), 100))
    src[99] = UInt8((Int(src[99]) + 1) & 0xFF)
    assert_true(simd_hash(src.unsafe_ptr(), 100) != h1)
    # La cola (< 4 B) también altera el hash.
    var tail = List[UInt8](length=3, fill=1)
    var ht = simd_hash(tail.unsafe_ptr(), 3)
    tail[2] = UInt8(2)
    assert_true(simd_hash(tail.unsafe_ptr(), 3) != ht)
    assert_equal(simd_hash(tail.unsafe_ptr(), 0), UInt32(0x45D9F3B))


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
