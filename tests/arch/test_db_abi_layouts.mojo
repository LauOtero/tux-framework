"""Pruebas de ABI/layout de DBBridge y sus dependencias (T-304).

Verifica con ``size_of``/``align_of`` que las réplicas de tipos C de MariaDB y
las estructuras compartidas (``Event``, ``TaskSlot``/``TaskRingBuffer``,
``BufferPool`` y los blobs de pthread) mantienen el layout esperado en todas
las arquitecturas de 64 bits soportadas (x86_64, ARM64, RISC-V 64 y
LoongArch64), con el ajuste de alineación de Apple Silicon.
"""

from std.sys import align_of, size_of
from std.sys.info import CompilationTarget
from std.testing import TestSuite, assert_equal, assert_true

from tux_framework.exec.event import Event
from tux_framework.exec.executor import TaskRingBuffer, TaskSlot, TASK_RING_BYTES
from tux_framework.memory.pool import BufferPool, MAX_POOL_SLOTS, POOL_ALIGN
from tux_framework.threads.mutex import COND_BYTES, MUTEX_BYTES
from tux_framework_db.mariadb.core._ffi import MysqlBind, _MysqlFieldPrefix


comptime _SLOT_ALIGN: Int = 128 if CompilationTarget.is_macos() else 64


def test_mariadb_c_struct_layouts() raises:
    """Réplicas de ``MYSQL_BIND`` y ``MYSQL_FIELD`` (LP64)."""
    assert_equal(size_of[MysqlBind](), 112)
    assert_equal(align_of[MysqlBind](), 8)
    assert_equal(size_of[_MysqlFieldPrefix](), 120)
    assert_equal(align_of[_MysqlFieldPrefix](), 8)


def test_framework_shared_layouts() raises:
    """``Event``, slots del planificador, ``BufferPool`` y blobs pthread."""
    assert_equal(size_of[Event](), 16)
    assert_equal(align_of[Event](), 8)
    assert_equal(size_of[TaskSlot](), _SLOT_ALIGN)
    assert_equal(align_of[TaskSlot](), _SLOT_ALIGN)
    assert_equal(size_of[TaskRingBuffer](), TASK_RING_BYTES)
    assert_equal(align_of[TaskRingBuffer](), _SLOT_ALIGN)
    assert_equal(MUTEX_BYTES, 64)
    assert_equal(COND_BYTES, 64)
    assert_equal(POOL_ALIGN, _SLOT_ALIGN)
    assert_equal(MAX_POOL_SLOTS, 64)
    assert_true(size_of[BufferPool]() > 0)


def test_buffer_pool_alignment_at_runtime() raises:
    """Los slots que asigna ``BufferPool`` cumplen la alineación nativa."""
    var pool = BufferPool(64, 4)
    assert_equal(pool.alignment(), POOL_ALIGN)
    var p = pool.acquire()
    assert_true(Int(p) % POOL_ALIGN == 0)
    assert_true(pool.release(p))
    assert_equal(pool.available(), 4)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
