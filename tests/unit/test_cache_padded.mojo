"""Pruebas unitarias para la estructura CachePadded."""

from std.testing import TestSuite, assert_equal, assert_true, assert_false
from memory.cache_padded import CachePadded
from std.sys.info import size_of
from std.ffi import external_call, c_int, c_size_t
from std.origin import MutUntrackedOrigin
from memory.cache_padded import CACHE_LINE_BYTES_X86, CACHE_LINE_BYTES_ARM, DEFAULT_PAD_BYTES, ARENA_ALIGN

def test_cache_padded_creation() raises:
    """Verificar creación de CachePadded con diferentes tipos."""
    # Prueba con UInt64
    var value = CachePadded(UInt64(42))
    assert_equal(value.value, UInt64(42))

    # Prueba con Float32
    var value2 = CachePadded(Float32(3.14))
    assert_equal(value2.value, Float32(3.14))

    # Prueba con una estructura personalizada
    struct Point:
        var x: Int
        var y: Int

    var point = CachePadded(Point(x=10, y=20))
    assert_equal(point.value.x, 10)
    assert_equal(point.value.y, 20)

def test_copyability() raises:
    """Verificar que CachePadded es copiable."""
    var original = CachePadded(UInt64(12345))
    var copy = original.copy()
    assert_equal(copy.value, UInt64(12345))
    assert_equal(original.value, UInt64(12345))
    assert_true(copy is not original)

def test_padding() raises:
    """Verificar que el padding es de 128 bytes."""
    var padding_size = size_of[Array[UInt8, 128]]()
    var padded = CachePadded(UInt64(0))
    assert_equal(size_of[padded], size_of[UInt64]() + padding_size)

def test_alignment() raises:
    """Verificar alineación correcta en diferentes arquitecturas."""
    # En x86, alineación a 64 bytes
    # En ARM64, alineación a 128 bytes
    # Comprobamos que el padding asegura la alineación
    var value = CachePadded(UInt64(0))
    assert_true((size_of[value]() & (CACHE_LINE_BYTES_X86 - 1)) == 0, "No alineado en x86")
    assert_true((size_of[value]() & (CACHE_LINE_BYTES_ARM - 1)) == 0, "No alineado en ARM64")

def test_deinit() raises:
    """Verificar que CachePadded se destruye correctamente."""
    var value = CachePadded(UInt64(0))
    # No hay que hacer nada específico para deinit en este caso
    # La prueba simplemente verifica que no falla

def test_comptime_constants() raises:
    """Verificar constantes de compilación."""
    assert_equal(CACHE_LINE_BYTES_X86, 64)
    assert_equal(CACHE_LINE_BYTES_ARM, 128)
    assert_equal(DEFAULT_PAD_BYTES, 128)
    assert_equal(ARENA_ALIGN, 64)

def test_multiple_instances() raises:
    """Verificar que múltiples instancias no comparten padding."""
    var instances = [CachePadded(UInt64(i)) for i in range(10)]
    for i in range(10):
        assert_equal(instances[i].value, UInt64(i))
        # Cada instancia debe tener su propio padding
        # Comprobamos que el tamaño es consistente
        assert_equal(size_of[instances[i]], size_of[UInt64]() + 128)
    assert_true(len(instances) == 10)