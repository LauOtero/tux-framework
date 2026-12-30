"""Pruebas unitarias para parse_yaml / serialize_yaml (formats/yaml/parser.mojo)."""

from std.testing import assert_equal, assert_true
from formats.yaml.parser import parse_yaml, serialize_yaml


def test_parse_yaml_scalar() raises:
    var v = parse_yaml("key: value")
    assert_true(v.is_dict())
    assert_equal(v.as_dict()["key"].as_string(), "value")


def test_parse_yaml_number() raises:
    var v = parse_yaml("port: 5432")
    assert_true(v.as_dict()["port"].is_number())
    assert_equal(v.as_dict()["port"].as_number(), 5432.0)


def test_parse_yaml_boolean() raises:
    var v = parse_yaml("enabled: true")
    assert_true(v.as_dict()["enabled"].is_boolean())
    assert_equal(v.as_dict()["enabled"].as_boolean(), True)


def test_parse_yaml_null() raises:
    var v = parse_yaml("timeout: null")
    assert_true(v.as_dict()["timeout"].is_null())


def test_parse_yaml_nested_map() raises:
    var yaml = """
db:
  host: localhost
  port: 5432
"""
    var v = parse_yaml(yaml)
    assert_true(v.as_dict()["db"].is_dict())
    assert_equal(v.as_dict()["db"].as_dict()["host"].as_string(), "localhost")
    assert_equal(v.as_dict()["db"].as_dict()["port"].as_number(), 5432.0)


def test_parse_yaml_list() raises:
    var yaml = """
items:
  - a
  - b
  - c
"""
    var v = parse_yaml(yaml)
    assert_true(v.as_dict()["items"].is_list())
    assert_equal(length(v.as_dict()["items"].as_list()), 3)


def test_parse_yaml_mixed() raises:
    var yaml = """
name: app
version: 1.0
debug: false
"""
    var v = parse_yaml(yaml)
    assert_equal(v.as_dict()["name"].as_string(), "app")
    assert_equal(v.as_dict()["version"].as_number(), 1.0)
    assert_equal(v.as_dict()["debug"].as_boolean(), False)


def test_serialize_yaml_roundtrip() raises:
    var original = parse_yaml("key: value\nnum: 42\nflag: true")
    var serialized = serialize_yaml(original)
    var reparsed = parse_yaml(serialized)
    assert_equal(reparsed.as_dict()["key"].as_string(), "value")
    assert_equal(reparsed.as_dict()["num"].as_number(), 42.0)
    assert_equal(reparsed.as_dict()["flag"].as_boolean(), True)
