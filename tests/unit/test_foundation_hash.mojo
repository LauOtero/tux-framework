"""Pruebas unitarias para hash_bytes (foundation/hash.mojo)."""

from std.testing import TestSuite, assert_equal
from std.origin import MutUntrackedOrigin
from foundation.hash import hash_bytes
from foundation.bytes import Bytes


def test_hash_bytes_empty() raises:
    """Verificar hash de buffer vacío."""
    var h = hash_bytes(Pointer[Byte](unsafe_from_address=0), 0)
    # Hash vacío devuelve el offset FNV
    assert_equal(h, 14695981039346656037)


def test_hash_bytes_deterministic() raises:
    """Verificar que el hash es determinista (mismo input, mismo output)."""
    var data = [Byte(0x01), Byte(0x02), Byte(0x03), Byte(0x04)]
    var h1 = hash_bytes(data.ptr(), 4)
    var h2 = hash_bytes(data.ptr(), 4)
    assert_equal(h1, h2)


def test_hash_bytes_different_inputs() raises:
    """Verificar que inputs diferentes producen hashes diferentes."""
    var data1 = [Byte(0x01), Byte(0x02)]
    var data2 = [Byte(0x01), Byte(0x03)]
    var h1 = hash_bytes(data1.ptr(), 2)
    var h2 = hash_bytes(data2.ptr(), 2)
    assert_equal(h1 != h2, True)


def test_hash_bytes_obj() raises:
    """Verificar hash sobre objeto Bytes."""
    var b = Bytes[16]()
    b.append(0xAA)
    b.append(0xBB)
    b.append(0xCC)
    var h = hash_bytes_obj(b)
    assert_equal(h, hash_bytes(b.imm_ptr(), b.length()))

@main
def run() raises:
    TestSuite.discover_tests(__functions_in_module()).run()
