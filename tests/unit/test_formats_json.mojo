"""Pruebas unitarias para parse_json / serialize_json (formats/json.mojo)."""

from std.testing import assert_equal, assert_true, assert_false
from foundation.value import Value
from formats.json import parse_json, serialize_json


def test_parse_json_null() raises:
    var v = parse_json("null")
    assert_true(v.is_null())


def test_parse_json_boolean() raises:
    var v = parse_json("true")
    assert_true(v.is_boolean())
    assert_equal(v.as_boolean(), True)

    var v2 = parse_json("false")
    assert_true(v2.is_boolean())
    assert_equal(v2.as_boolean(), False)


def test_parse_json_number() raises:
    var v = parse_json("42")
    assert_true(v.is_number())
    assert_equal(v.as_number(), 42.0)

    var v2 = parse_json("3.14")
    assert_true(v2.is_number())
    assert_equal(v2.as_number(), 3.14)


def test_parse_json_string() raises:
    var v = parse_json('"hello"')
    assert_true(v.is_string())
    assert_equal(v.as_string(), "hello")


def test_parse_json_array() raises:
    var v = parse_json("[1,2,3]")
    assert_true(v.is_list())
    assert_equal(length(v.as_list()), 3)


def test_parse_json_object() raises:
    var v = parse_json('{"a":1,"b":2}')
    assert_true(v.is_dict())
    assert_equal(length(v.as_dict()), 2)


def test_parse_json_nested() raises:
    var v = parse_json('{"a":{"b":[1,2]},"c":true}')
    assert_true(v.is_dict())
    var d = v.as_dict()
    assert_true(d["a"].is_dict())
    assert_true(d["a"].as_dict()["b"].is_list())
    assert_equal(d["c"].as_boolean(), True)


def test_parse_json_whitespace() raises:
    var v = parse_json('  { "x" : 10 }  ')
    assert_true(v.is_dict())
    assert_equal(v.as_dict()["x"].as_number(), 10.0)


def test_parse_json_escapes() raises:
    var v = parse_json('"a\\nb\\tc"')
    assert_equal(v.as_string(), "a\n\tc")


def test_serialize_json_null() raises:
    assert_equal(serialize_json(Value.null()), "null")


def test_serialize_json_boolean() raises:
    assert_equal(serialize_json(Value.boolean(True)), "true")
    assert_equal(serialize_json(Value.boolean(False)), "false")


def test_serialize_json_number() raises:
    assert_equal(serialize_json(Value.number(42.0)), "42.0")
    assert_equal(serialize_json(Value.number(3.14)), "3.14")


def test_serialize_json_string() raises:
    assert_equal(serialize_json(Value.string("hello")), '"hello"')


def test_serialize_json_roundtrip() raises:
    var original = parse_json('{"a":1,"b":[2,3],"c":true,"d":null}')
    var serialized = serialize_json(original)
    var reparsed = parse_json(serialized)
    assert_equal(reparsed, original)
