"""Pruebas unitarias para parse_ini / serialize_ini (formats/ini.mojo)."""

from std.testing import assert_equal, assert_true, TestSuite
from formats.ini import parse_ini, serialize_ini


def test_parse_ini_simple() raises:
    var ini = """
[section1]
key1=value1
key2=value2
"""
    var result = parse_ini(ini)
    assert_true(result.contains("section1"))
    assert_equal(result["section1"]["key1"], "value1")
    assert_equal(result["section1"]["key2"], "value2")


def test_parse_ini_multiple_sections() raises:
    var ini = """
[db]
host=localhost
port=5432

[cache]
ttl=3600
"""
    var result = parse_ini(ini)
    assert_equal(result["db"]["host"], "localhost")
    assert_equal(result["db"]["port"], "5432")
    assert_equal(result["cache"]["ttl"], "3600")


def test_parse_ini_comments() raises:
    var ini = """
# comentario
[section]
; otro comentario
key=value
"""
    var result = parse_ini(ini)
    assert_equal(result["section"]["key"], "value")


def test_parse_ini_spaces() raises:
    var ini = """
[section]
  key  =  value  
"""
    var result = parse_ini(ini)
    assert_equal(result["section"]["key"], "value")


def test_serialize_ini_simple() raises:
    var sections = Dict[String, Dict[String, String]]()
    sections["section1"] = Dict[String, String]()
    sections["section1"]["key1"] = "value1"
    sections["section1"]["key2"] = "value2"
    var result = serialize_ini(sections)
    assert_true(result.contains("[section1]"))
    assert_true(result.contains("key1=value1"))
    assert_true(result.contains("key2=value2"))


def test_serialize_ini_roundtrip() raises:
    var original = """
[db]
host=localhost
port=5432

[cache]
ttl=3600
"""
    var parsed = parse_ini(original)
    var serialized = serialize_ini(parsed)
    var reparsed = parse_ini(serialized)
    assert_equal(reparsed["db"]["host"], "localhost")
    assert_equal(reparsed["db"]["port"], "5432")
    assert_equal(reparsed["cache"]["ttl"], "3600")
