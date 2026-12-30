"""Pruebas unitarias para operaciones de texto (foundation/text.mojo)."""

from std.testing import TestSuite, assert_equal, assert_true, assert_false
from foundation.text import (
    to_upper,
    to_lower,
    trim,
    split,
    length,
    is_empty,
    contains,
    index_of,
    contains_simd,
)


def test_to_upper() raises:
    """Verificar conversión a mayúsculas."""
    assert_equal(to_upper("hello"), "HELLO")
    assert_equal(to_upper("Hello World"), "HELLO WORLD")


def test_to_lower() raises:
    """Verificar conversión a minúsculas."""
    assert_equal(to_lower("HELLO"), "hello")
    assert_equal(to_lower("Hello World"), "hello world")


def test_trim() raises:
    """Verificar eliminación de espacios en blanco."""
    assert_equal(trim("  hello  "), "hello")
    assert_equal(trim("hello"), "hello")
    assert_equal(trim(""), "")


def test_split() raises:
    """Verificar división de texto por delimitador."""
    var tokens = split("a,b,c", 0x2C)  # coma
    assert_equal(length(tokens), 3)


def test_length() raises:
    """Verificar longitud de texto."""
    assert_equal(length("hello"), 5)
    assert_equal(length(""), 0)


def test_is_empty() raises:
    """Verificar si el texto está vacío."""
    assert_true(is_empty(""))
    assert_false(is_empty("hello"))


def test_contains() raises:
    """Verificar si el texto contiene un byte."""
    assert_true(contains("hello", Byte(0x6C)))  # 'l'
    assert_false(contains("hello", Byte(0x7A)))  # 'z'


def test_index_of() raises:
    """Verificar búsqueda de índice de un byte."""
    assert_equal(index_of("hello", Byte(0x6C)), 2)
    assert_equal(index_of("hello", Byte(0x7A)), -1)


def test_contains_simd() raises:
    """Verificar versión SIMD de contains."""
    assert_true(contains_simd("hello", Byte(0x6C)))
    assert_false(contains_simd("hello", Byte(0x7A)))


@main
def run() raises:
    TestSuite.discover_tests(__functions_in_module()).run()
