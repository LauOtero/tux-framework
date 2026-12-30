"""Pruebas unitarias para Value (foundation/value.mojo)."""

from std.testing import TestSuite, assert_equal, assert_true, assert_false
from foundation.value import Value


def test_value_null() raises:
    """Verificar creación de Value.null."""
    var v = Value.null()
    assert_true(v.is_null())
    assert_false(v.is_boolean())
    assert_false(v.is_number())


def test_value_boolean() raises:
    """Verificar creación de Value.boolean."""
    var v = Value.boolean(True)
    assert_true(v.is_boolean())
    assert_equal(v.as_boolean(), True)

    var v2 = Value.boolean(False)
    assert_equal(v2.as_boolean(), False)


def test_value_number() raises:
    """Verificar creación de Value.number."""
    var v = Value.number(42.0)
    assert_true(v.is_number())
    assert_equal(v.as_number(), 42.0)

    var v2 = Value.number(3.14)
    assert_equal(v2.as_number(), 3.14)


def test_value_string() raises:
    """Verificar creación de Value.string."""
    var v = Value.string("hello")
    assert_true(v.is_string())
    assert_equal(v.as_string(), "hello")


def test_value_list() raises:
    """Verificar creación de Value.list."""
    var items: List[Value] = List[Value]()
    items.append(Value.number(1))
    items.append(Value.number(2))
    var v = Value.list(items)
    assert_true(v.is_list())
    assert_equal(length(v.as_list()), 2)


def test_value_dict() raises:
    """Verificar creación de Value.dict."""
    var entries: Dict[String, Value] = Dict[String, Value]()
    entries["key1"] = Value.number(1)
    entries["key2"] = Value.string("value2")
    var v = Value.dict(entries)
    assert_true(v.is_dict())
    assert_equal(length(v.as_dict()), 2)

@main
def run() raises:
    TestSuite.discover_tests(__functions_in_module()).run()
