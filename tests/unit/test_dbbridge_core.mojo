"""Pruebas unitarias del núcleo de DBBridge (sin conexión a base de datos).

Cubre tipos algebraicos, ``Params``, ``Value``, dialecto (quoting y
traducción de placeholders), ``EngineConfig``, detección de motores y
clasificación de errores.
"""

from std.testing import TestSuite, assert_equal, assert_true

from tux_framework_db import (
    Backend,
    DbError,
    DbErrorKind,
    EngineConfig,
    IsolationLevel,
    Params,
    Value,
    available_backends,
    detect_backend_from_dsn,
    make_result,
    quote_identifier,
    redact_dsn,
    resolve_backend,
    translate_placeholders,
    validate_sql,
)


def test_backend_parse_and_name() raises:
    assert_equal(String(Backend.sqlite.name()), "sqlite")
    assert_equal(String(Backend.postgres.name()), "postgres")
    assert_equal(String(Backend.mysql.name()), "mysql")
    if case .some(b) = Backend.parse("sqlite3"):
        assert_equal(b, Backend.sqlite)
    else:
        assert_true(False)
    if case .some(b) = Backend.parse("PostgreSQL"):
        assert_equal(b, Backend.postgres)
    else:
        assert_true(False)
    if case .some(b) = Backend.parse("mariadb"):
        assert_equal(b, Backend.mysql)
    else:
        assert_true(False)
    if case .some(_) = Backend.parse("oracle"):
        assert_true(False)
    else:
        pass


def test_isolation_names() raises:
    assert_equal(String(IsolationLevel.read_committed.sql()), "READ COMMITTED")
    assert_equal(String(IsolationLevel.serializable.sql()), "SERIALIZABLE")
    assert_equal(
        String(IsolationLevel.repeatable_read.name()), "REPEATABLE READ"
    )


def test_params_builder() raises:
    var p = Params().int64(7).float64(1.5).text("ada").bool(True).null()
    assert_equal(len(p), 5)
    assert_true(not p.is_empty())
    match p.value(0):
        case .integer(v):
            assert_equal(v, Int64(7))
        case _:
            assert_true(False)
    match p.value(1):
        case .real(v):
            assert_true(v == 1.5)
        case _:
            assert_true(False)
    match p.value(2):
        case .text(v):
            assert_equal(v, String("ada"))
        case _:
            assert_true(False)
    match p.value(3):
        case .integer(v):
            assert_equal(v, Int64(1))
        case _:
            assert_true(False)
    assert_true(p.value(4).is_null())


def test_blob_param() raises:
    var raw: List[UInt8] = [1, 2, 3, 255]
    var p = Params().blob(raw)
    match p.value(0):
        case .blob(v):
            assert_equal(len(v), 4)
            assert_equal(v[0], UInt8(1))
            assert_equal(v[3], UInt8(255))
        case _:
            assert_true(False)


def test_quote_identifier() raises:
    assert_equal(
        quote_identifier(Backend.sqlite, "simple"),
        String('"simple"'),
    )
    assert_equal(
        quote_identifier(Backend.postgres, 'a"b'),
        String('"a""b"'),
    )
    assert_equal(
        quote_identifier(Backend.mysql, "a`b"),
        String("`a``b`"),
    )
    var failed = False
    try:
        _ = quote_identifier(Backend.sqlite, "")
    except e:
        failed = True
        assert_equal(e.kind, DbErrorKind.invalid_parameter)
    assert_true(failed)


def test_translate_placeholders_postgres() raises:
    var out = translate_placeholders(
        Backend.postgres, "SELECT * FROM t WHERE a = ? AND b = ?"
    )
    assert_equal(out, String("SELECT * FROM t WHERE a = $1 AND b = $2"))

    # Los ? dentro de cadenas, comentarios e identificadores no se tocan.
    var sql = (
        "SELECT '?', \"?\", a -- ?\n"
        "FROM t /* ? */ WHERE a = ? AND b = $$?$$ AND c = $tag$?$tag$"
    )
    var out2 = translate_placeholders(Backend.postgres, sql)
    assert_true("$1" in out2)
    assert_true("'?'" in out2)
    assert_true("$$?$$" in out2)
    assert_true("$tag$?$tag$" in out2)
    assert_true("-- ?" in out2)
    assert_true("/* ? */" in out2)
    # Solo hay un marcador real.
    assert_true(not ("$2" in out2))

    # SQLite/MySQL conservan ?
    assert_equal(
        translate_placeholders(Backend.sqlite, "SELECT ?"),
        String("SELECT ?"),
    )
    assert_equal(
        translate_placeholders(Backend.mysql, "SELECT ?"),
        String("SELECT ?"),
    )


def test_validate_sql() raises:
    var failed = False
    try:
        validate_sql("   ")
    except e:
        failed = True
        assert_equal(e.kind, DbErrorKind.invalid_parameter)
    assert_true(failed)
    validate_sql("SELECT 1")


def test_config_and_redaction() raises:
    var cfg = EngineConfig.for_sqlite(":memory:")
    if case .some(b) = cfg.backend:
        assert_equal(b, Backend.sqlite)
    else:
        assert_true(False)
    assert_equal(cfg.dsn, String(":memory:"))

    var secret_cfg = EngineConfig(
        backend=Backend.postgres,
        dsn="postgresql://user:s3cr3t@host:5432/app",
    )
    var redacted = secret_cfg.redacted_dsn()
    assert_true(not ("s3cr3t" in redacted))
    assert_true("***" in redacted)
    assert_true("user" in redacted)

    assert_equal(
        redact_dsn("mysql://u:pw@h/db"),
        String("mysql://u:***@h/db"),
    )
    assert_equal(redact_dsn(":memory:"), String(":memory:"))


def test_detect_backend_from_dsn() raises:
    if case .some(b) = detect_backend_from_dsn("postgresql://h/db"):
        assert_equal(b, Backend.postgres)
    else:
        assert_true(False)
    if case .some(b) = detect_backend_from_dsn("mysql://u@h/db"):
        assert_equal(b, Backend.mysql)
    else:
        assert_true(False)
    if case .some(b) = detect_backend_from_dsn("mariadb://u@h/db"):
        assert_equal(b, Backend.mysql)
    else:
        assert_true(False)
    if case .some(b) = detect_backend_from_dsn("sqlite:///tmp/x.db"):
        assert_equal(b, Backend.sqlite)
    else:
        assert_true(False)
    if case .some(b) = detect_backend_from_dsn("/tmp/app.sqlite3"):
        assert_equal(b, Backend.sqlite)
    else:
        assert_true(False)
    if case .some(_) = detect_backend_from_dsn("oracle://h/db"):
        assert_true(False)
    else:
        pass


def test_available_backends_and_resolve() raises:
    var avail = available_backends()
    assert_true(len(avail) >= 1)
    var has_sqlite = False
    for b in avail:
        if b == Backend.sqlite:
            has_sqlite = True
    assert_true(has_sqlite, "SQLite debe estar disponible")

    # Motor explícito gana sobre el esquema del DSN.
    var explicit = EngineConfig(
        backend=Backend.sqlite, dsn="postgresql://host/db"
    )
    assert_equal(resolve_backend(explicit), Backend.sqlite)

    # Sin motor explícito, el esquema del DSN decide.
    var by_dsn = EngineConfig.auto("postgresql://host/db")
    assert_equal(resolve_backend(by_dsn), Backend.postgres)


def test_db_error_classification() raises:
    var err = DbError(
        DbErrorKind.constraint, "dup", sql="INSERT", native_code="23505"
    )
    assert_true(err.is_constraint_violation())
    assert_true(not err.is_retryable())
    var text = err.format()
    assert_true("constraint" in text)
    assert_true("23505" in text)
    assert_true("INSERT" in text)

    var retry = DbError(DbErrorKind.timeout, "busy")
    assert_true(retry.is_retryable())


def test_result_integer_parsing_and_bool() raises:
    var names: List[String] = ["i", "t", "b"]
    var rows: List[List[Value]] = [
        [
            Value.text("9223372036854775807"),
            Value.text("hola"),
            Value.text("TRUE"),
        ],
        [
            Value.text("-9223372036854775808"),
            Value.text(""),
            Value.text("no"),
        ],
        [Value.text("42"), Value.text("x"), Value.integer(1)],
    ]
    var res = make_result(names^, rows^, affected=2, insert_id=7)
    assert_equal(res.row_count(), 3)
    assert_equal(res.rows_affected(), 2)
    assert_equal(res.last_insert_id(), 7)
    assert_equal(res.column_names()[1], "t")
    # El orden de las filas debe conservarse tras moverlas por la pila.
    assert_equal(res.row(0).text("t"), "hola")
    assert_equal(res.row(2).text("t"), "x")
    assert_equal(res.row(0).int64(0), Int64(9223372036854775807))
    assert_equal(res.row(1).int64(0), Int64(-9223372036854775807) - 1)
    assert_true(res.row(0).bool("b"))
    assert_true(not res.row(1).bool("b"))

    # Iterador sobre copia del resultado sin perder filas ni orden.
    var copy_res = res.copy()
    var seen = 0
    for row in copy_res:
        if seen == 1:
            assert_equal(row.text("t"), "")
        seen += 1
    assert_equal(seen, 3)

    # Desbordamiento de Int64 debe rechazarse como type_mismatch.
    var bad_rows: List[List[Value]] = [
        [Value.text("9223372036854775808")],
        [Value.text("-9223372036854775809")],
    ]
    var bad_names: List[String] = ["x"]
    var bad = make_result(bad_names^, bad_rows^)
    for i in range(2):
        var overflowed = False
        try:
            _ = bad.row(i).int64(0)
        except e:
            overflowed = True
            assert_equal(e.kind, DbErrorKind.type_mismatch)
        assert_true(overflowed)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
