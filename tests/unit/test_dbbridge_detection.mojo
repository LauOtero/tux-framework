"""Pruebas unitarias de carga dinámica y detección FFI unificada (T-201)."""

from std.testing import TestSuite, assert_equal, assert_true

from contracts.errors import HalError, HalErrorKind
from tux_framework.sys.dynlib import (
    executable_dir,
    find_library,
    library_candidates,
    open_library,
)
from tux_framework_db.dbbridge.ffi.detection import (
    available_backends,
    mariadb_available,
    postgres_available,
    sqlite_available,
)
from tux_framework_db.sqlite.core.ffi import sqlite_available as sqlite_loaded


def test_candidates_and_paths() raises:
    var cands = library_candidates("libsqlite3.so.0")
    assert_true(len(cands) >= 1)
    assert_equal(cands[len(cands) - 1], "libsqlite3.so.0")
    var found = find_library("libsqlite3.so.0")
    assert_true(found.byte_length() > 0)
    var exe = executable_dir()
    assert_true(exe.byte_length() > 0)
    assert_true(exe.startswith("/"))


def test_open_missing_library_hal_error() raises:
    var raised = False
    try:
        _ = open_library("test_db", "libdefinitely_missing_tux.so")
    except e:
        raised = True
        assert_equal(e.kind, HalErrorKind.not_found)
        assert_true(e.detail.byte_length() > 0)
    assert_true(raised)


def test_detection_matches_loader_and_is_cached() raises:
    assert_equal(sqlite_available(), sqlite_loaded())
    var first = available_backends()
    var second = available_backends()
    assert_equal(len(first), len(second))
    for i in range(len(first)):
        assert_equal(first[i], second[i])
    # Las sondas son perezosas y consistentes entre llamadas.
    assert_equal(postgres_available(), postgres_available())
    assert_equal(mariadb_available(), mariadb_available())


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
