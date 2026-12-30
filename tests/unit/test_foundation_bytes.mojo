"""Pruebas unitarias para Bytes (foundation/bytes.mojo).

from std.testing import TestSuite, assert_equal, assert_true, assert_false
from std.origin import MutUntrackedOrigin
from foundation.bytes import Bytes

def test_bytes_creation() raises:
    """Verificar creación de Bytes con diferentes capacidades."""
    var b = Bytes[64]()
    assert_true(b.is_empty())
    assert_equal(b.length(), 0)
    assert_equal(b.size(), 64)

def test_bytes_fill() raises:
    """Verificar llenado de Bytes con un valor."""
    var b = Bytes[16]()
    b.fill(0xAA)
    assert_equal(b.length(), 0)  # fill solo opera sobre len válido

    # Ahora con datos
    var b2 = Bytes[16]()
    b2.append(0x01)
    b2.append(0x02)
    b2.append(0x03)
    b2.fill(0xFF)
    assert_equal(b2.get(0), 0xFF)
    assert_equal(b2.get(1), 0xFF)
    assert_equal(b2.get(2), 0xFF)

def test_bytes_copy_from() raises:
    """Verificar copia de datos externos a Bytes."""
    var b = Bytes[16]()
    var src: Pointer[Byte, MutUntrackedOrigin] = Pointer[Byte](unsafe_from_address=0)
    # Usar un arreglo temporal como fuente
    var data = [Byte(0x11), Byte(0x22), Byte(0x33), Byte(0x44)]
    b.copy_from(data.ptr(), 4)
    assert_equal(b.length(), 4)
    assert_equal(b.get(0), 0x11)
    assert_equal(b.get(1), 0x22)
    assert_equal(b.get(2), 0x33)
    assert_equal(b.get(3), 0x44)

def test_bytes_append() raises:
    """Verificar añadir bytes uno por uno."""
    var b = Bytes[8]()
    b.append(0x01)
    b.append(0x02)
    b.append(0x03)
    assert_equal(b.length(), 3)
    assert_equal(b.get(0), 0x01)
    assert_equal(b.get(1), 0x02)
    assert_equal(b.get(2), 0x03)

def test_bytes_append_bytes() raises:
    """Verificar añadir múltiples bytes desde un puntero."""
    var b = Bytes[16]()
    var data = [Byte(0xAA), Byte(0xBB), Byte(0xCC)]
    b.append_bytes(data.ptr(), 3)
    assert_equal(b.length(), 3)
    assert_equal(b.get(0), 0xAA)
    assert_equal(b.get(1), 0xBB)
    assert_equal(b.get(2), 0xCC)

def test_bytes_get_set() raises:
    """Verificar get/set de bytes por índice."""
    var b = Bytes[16]()
    b.append(0x10)
    b.append(0x20)
    b.set(0, 0x99)
    assert_equal(b.get(0), 0x99)
    assert_equal(b.get(1), 0x20)

def test_bytes_equals() raises:
    """Verificar comparación de Bytes."""
    var b1 = Bytes[16]()
    b1.append(0x01)
    b1.append(0x02)

    var b2 = Bytes[16]()
    b2.append(0x01)
    b2.append(0x02)

    var b3 = Bytes[16]()
    b3.append(0x01)
    b3.append(0x03)

    assert_true(b1.equals(b2))
    assert_false(b1.equals(b3))

def test_bytes_slice() raises:
    """Verificar extracción de sub-buffers."""
    var b = Bytes[16]()
    b.append(0x10)
    b.append(0x20)
    b.append(0x30)
    b.append(0x40)

    var s = b.slice(1, 2)
    assert_equal(s.length(), 2)
    assert_equal(s.get(0), 0x20)
    assert_equal(s.get(1), 0x30)

def test_bytes_clear() raises:
    """Verificar limpieza de Bytes."""
    var b = Bytes[16]()
    b.append(0x01)
    b.append(0x02)
    b.clear()
    assert_equal(b.length(), 0)
    assert_true(b.is_empty())

def test_bytes_full() raises:
    """Verificar comportamiento cuando el buffer está lleno."""
    var b = Bytes[2]()
    b.append(0x01)
    b.append(0x02)
    assert_true(b.is_full())

@main
def run() raises:
    TestSuite.discover_tests(__functions_in_module()).run()
