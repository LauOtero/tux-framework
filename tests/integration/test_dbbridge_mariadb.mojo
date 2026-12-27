"""Pruebas unitarias del motor MariaDB/MySQL a través de DBBridge.

Incluye pruebas sin servidor (fallo de conexión clasificado) y pruebas live
contra el servidor configurado en ``DBBRIDGE_TEST_MYSQL_DSN`` (por defecto
``mysql://<$USER>@127.0.0.1:3306/test``): CRUD, binding tipado, transacciones,
savepoints, metadatos y manejo de errores.
"""

from std.os import getenv
from std.testing import TestSuite, assert_equal, assert_true

from tux_framework_db import (
    Backend,
    DbError,
    DbErrorKind,
    EngineConfig,
    IsolationLevel,
    Params,
    connect,
)
from tux_framework_db.mariadb import (
    Connection as MariaConnection,
    Params as MariaParams,
    parse_connection_uri,
)


def _contains(values: List[String], needle: String) -> Bool:
    for v in values:
        if v == needle:
            return True
    return False


def _same_strings(a: List[String], b: List[String]) -> Bool:
    if len(a) != len(b):
        return False
    for i in range(len(a)):
        if a[i] != b[i]:
            return False
    return True


def _mysql_dsn() -> String:
    var env_dsn = getenv("DBBRIDGE_TEST_MYSQL_DSN", "")
    if env_dsn.byte_length() > 0:
        return env_dsn
    var user = getenv("USER", "laure")
    return String("mysql://") + user + "@127.0.0.1:3306/test"


def test_connection_failure() raises:
    var kind = DbErrorKind.unknown
    var code = String("")
    var failed = False
    try:
        _ = connect(
            Backend.mysql,
            "mysql://nobody@127.0.0.1:1/test?connect_timeout=1",
        )
    except e:
        failed = True
        kind = e.kind
        code = e.native_code
    assert_true(failed, "la conexión a puerto muerto debería fallar")
    assert_equal(kind, DbErrorKind.connection)
    assert_equal(code, String("08001"))


def test_live_crud_errors_and_tx() raises:
    var dsn = _mysql_dsn()
    var db = connect(Backend.mysql, dsn)
    assert_equal(db.backend(), Backend.mysql)
    assert_true(db.is_open())
    assert_true(db.ping())
    assert_true(db.server_version().byte_length() > 0)

    _ = db.execute("DROP TABLE IF EXISTS dbbridge_test_maria")
    _ = db.execute("DROP TABLE IF EXISTS dbbridge_test_maria_u")
    _ = db.execute(
        "CREATE TABLE dbbridge_test_maria ("
        " id INT AUTO_INCREMENT PRIMARY KEY,"
        " name VARCHAR(80) NOT NULL,"
        " qty INT,"
        " price DOUBLE,"
        " active TINYINT(1),"
        " note VARCHAR(200),"
        " data VARBINARY(64))"
    )

    # --- CRUD + binding tipado ---
    var raw: List[UInt8] = [0, 1, 2, 255]
    var inserted = db.insert(
        (
            "INSERT INTO dbbridge_test_maria "
            "(name, qty, price, active, note, data) VALUES (?, ?, ?, ?, ?, ?)"
        ),
        Params()
        .text("widget")
        .int64(5)
        .float64(9.99)
        .bool(True)
        .null()
        .blob(raw),
    )
    assert_equal(inserted, Int64(1))
    var new_id: Int64 = -1
    if case .some(v) = db.last_insert_id():
        new_id = v
    assert_true(new_id > 0)

    var res = db.select(
        (
            "SELECT id, name, qty, price, active, note, data "
            "FROM dbbridge_test_maria WHERE id = ?"
        ),
        Params().int64(new_id),
    )
    assert_equal(res.row_count(), 1)
    assert_equal(res.column_count(), 7)
    var row = res.row(0)
    assert_equal(row.int64("id"), new_id)
    assert_equal(row.text("name"), String("widget"))
    assert_equal(row.int64("qty"), Int64(5))
    assert_true(row.float64("price") > 9.9)
    assert_true(row.bool("active"))
    assert_true(row.is_null("note"))
    if case .none = row.opt_text("note"):
        pass
    else:
        assert_true(False)
    assert_equal(row.opt_text("name"), String("widget"))
    assert_equal(row.opt_int64("qty"), Int64(5))
    var blob = row.blob("data")
    assert_equal(len(blob), 4)
    assert_equal(blob[3], UInt8(255))

    var seen = 0
    for r in res:
        seen += 1
        assert_equal(r.text("name"), String("widget"))
    assert_equal(seen, 1)

    var updated = db.update(
        "UPDATE dbbridge_test_maria SET qty = ?, note = ? WHERE id = ?",
        Params().int64(10).text("ok").int64(new_id),
    )
    assert_equal(updated, Int64(1))
    res = db.select(
        "SELECT qty, note FROM dbbridge_test_maria WHERE id = ?",
        Params().int64(new_id),
    )
    assert_equal(res.row(0).int64("qty"), Int64(10))
    assert_equal(res.row(0).text("note"), String("ok"))

    var deleted = db.delete(
        "DELETE FROM dbbridge_test_maria WHERE id = ?", Params().int64(new_id)
    )
    assert_equal(deleted, Int64(1))
    assert_equal(
        db.query("SELECT COUNT(*) FROM dbbridge_test_maria").row(0).int64(0),
        Int64(0),
    )

    # --- Errores ---
    _ = db.execute(
        "CREATE TABLE dbbridge_test_maria_u ("
        " id INT PRIMARY KEY, v VARCHAR(20) NOT NULL)"
    )
    _ = db.insert(
        "INSERT INTO dbbridge_test_maria_u (id, v) VALUES (?, ?)",
        Params().int64(1).text("a"),
    )
    var dup = False
    try:
        _ = db.insert(
            "INSERT INTO dbbridge_test_maria_u (id, v) VALUES (?, ?)",
            Params().int64(1).text("b"),
        )
    except e:
        dup = True
        assert_equal(e.kind, DbErrorKind.constraint)
        assert_equal(e.native_code, String("23000"))
    assert_true(dup)

    var notnull = False
    try:
        _ = db.insert(
            "INSERT INTO dbbridge_test_maria_u (id, v) VALUES (?, ?)",
            Params().int64(2).null(),
        )
    except e:
        notnull = True
        assert_equal(e.kind, DbErrorKind.constraint)
    assert_true(notnull)

    var syntax = False
    try:
        _ = db.query("SELEC * FROM dbbridge_test_maria_u")
    except e:
        syntax = True
        assert_equal(e.kind, DbErrorKind.syntax)
    assert_true(syntax)

    var missing = False
    try:
        _ = db.query("SELECT * FROM tabla_que_no_existe")
    except e:
        missing = True
        assert_equal(e.kind, DbErrorKind.not_found)
    assert_true(missing)

    var bad_params = False
    try:
        _ = db.execute(
            "INSERT INTO dbbridge_test_maria_u (id, v) VALUES (?, ?)",
            Params().int64(3),
        )
    except e:
        bad_params = True
        assert_equal(e.kind, DbErrorKind.invalid_parameter)
    assert_true(bad_params)

    var empty = False
    try:
        _ = db.execute("   ")
    except e:
        empty = True
        assert_equal(e.kind, DbErrorKind.invalid_parameter)
    assert_true(empty)

    # --- Transacciones ---
    _ = db.execute("CREATE TABLE dbbridge_test_maria_tx (id INT PRIMARY KEY)")

    var tx = db.begin()
    assert_true(tx.is_active())
    _ = tx.execute(
        "INSERT INTO dbbridge_test_maria_tx (id) VALUES (?)", Params().int64(1)
    )
    assert_equal(
        tx.query("SELECT COUNT(*) FROM dbbridge_test_maria_tx").row(0).int64(0),
        Int64(1),
    )
    tx.commit()
    assert_true(not tx.is_active())
    assert_equal(
        db.query("SELECT COUNT(*) FROM dbbridge_test_maria_tx").row(0).int64(0),
        Int64(1),
    )

    var tx2 = db.begin()
    _ = tx2.execute(
        "INSERT INTO dbbridge_test_maria_tx (id) VALUES (?)", Params().int64(2)
    )
    tx2.rollback()
    assert_equal(
        db.query("SELECT COUNT(*) FROM dbbridge_test_maria_tx").row(0).int64(0),
        Int64(1),
    )

    # Rollback implícito al destruir el guard
    for _ in range(1):
        var tx3 = db.begin()
        _ = tx3.execute(
            "INSERT INTO dbbridge_test_maria_tx (id) VALUES (?)",
            Params().int64(3),
        )
    assert_equal(
        db.query("SELECT COUNT(*) FROM dbbridge_test_maria_tx").row(0).int64(0),
        Int64(1),
    )

    # Savepoint
    var tx4 = db.begin_with(IsolationLevel.repeatable_read)
    _ = tx4.execute(
        "INSERT INTO dbbridge_test_maria_tx (id) VALUES (?)", Params().int64(4)
    )
    tx4.savepoint("sp1")
    _ = tx4.execute(
        "INSERT INTO dbbridge_test_maria_tx (id) VALUES (?)", Params().int64(5)
    )
    tx4.rollback_to("sp1")
    tx4.release("sp1")
    tx4.commit()
    assert_equal(
        db.query("SELECT COUNT(*) FROM dbbridge_test_maria_tx").row(0).int64(0),
        Int64(2),
    )

    # --- Metadatos ---
    var tables = db.tables()
    assert_true(_contains(tables, "dbbridge_test_maria"))
    var cols = db.table_columns("dbbridge_test_maria")
    var expected_cols: List[String] = [
        "id",
        "name",
        "qty",
        "price",
        "active",
        "note",
        "data",
    ]
    assert_true(_same_strings(cols, expected_cols))

    # Limpieza
    _ = db.execute("DROP TABLE IF EXISTS dbbridge_test_maria")
    _ = db.execute("DROP TABLE IF EXISTS dbbridge_test_maria_u")
    _ = db.execute("DROP TABLE IF EXISTS dbbridge_test_maria_tx")
    db.close()
    assert_true(not db.is_open())


def test_live_int64_limits() raises:
    var dsn = _mysql_dsn()
    var db = connect(Backend.mysql, dsn)
    _ = db.execute("DROP TABLE IF EXISTS dbbridge_test_maria_limits")
    _ = db.execute(
        "CREATE TABLE dbbridge_test_maria_limits (i BIGINT NOT NULL)"
    )
    var minv: Int64 = Int64(-9223372036854775807) - 1
    var maxv: Int64 = Int64(9223372036854775807)
    _ = db.insert(
        "INSERT INTO dbbridge_test_maria_limits (i) VALUES (?)",
        Params().int64(minv),
    )
    _ = db.insert(
        "INSERT INTO dbbridge_test_maria_limits (i) VALUES (?)",
        Params().int64(maxv),
    )
    var res = db.query("SELECT i FROM dbbridge_test_maria_limits ORDER BY i")
    assert_equal(res.row_count(), 2)
    assert_equal(res.row(0).int64(0), minv)
    assert_equal(res.row(1).int64(0), maxv)

    # Texto que desborda Int64 en una celda DECIMAL debe rechazarse.
    var overflow = db.query(
        "SELECT CAST('9223372036854775808' AS DECIMAL(20, 0)) AS v"
    )
    var rejected = False
    try:
        _ = overflow.row(0).int64(0)
    except e:
        rejected = True
        assert_equal(e.kind, DbErrorKind.type_mismatch)
    assert_true(rejected)

    _ = db.execute("DROP TABLE IF EXISTS dbbridge_test_maria_limits")
    db.close()


def test_uri_timeouts() raises:
    var cfg = parse_connection_uri(
        "mysql://u:p@127.0.0.1:3307/db"
        "?connect_timeout=2&read_timeout=7&write_timeout=3"
    )
    assert_equal(cfg.port, UInt16(3307))
    assert_equal(cfg.connect_timeout, UInt32(2))
    assert_equal(cfg.read_timeout, UInt32(7))
    assert_equal(cfg.write_timeout, UInt32(3))


def test_live_statement_cache() raises:
    """T-208: caché de MYSQL_STMT, invalidación DDL y cota de entradas."""
    var dsn = _mysql_dsn()
    var conn = MariaConnection(dsn)
    _ = conn.execute("DROP TABLE IF EXISTS dbbridge_test_cache")
    _ = conn.execute(
        "CREATE TABLE dbbridge_test_cache "
        "(id BIGINT PRIMARY KEY, v VARCHAR(32))"
    )
    _ = conn.execute("TRUNCATE TABLE dbbridge_test_cache")
    _ = conn.execute(
        "INSERT INTO dbbridge_test_cache (id, v) VALUES (?, ?)",
        MariaParams().int64(1).text("x"),
    )
    var sql = "SELECT v FROM dbbridge_test_cache WHERE id = ?"
    var misses_before = conn.cache_misses()
    var size_before = conn.cache_size()
    for _ in range(100):
        var res = conn.query(sql, MariaParams().int64(1))
        assert_equal(res.row(0).text(0), String("x"))
    # Un único prepare para el SELECT; el resto son aciertos de caché.
    assert_equal(conn.cache_misses() - misses_before, 1)
    assert_true(conn.cache_hits() >= 99)
    assert_equal(conn.cache_size(), size_before + 1)

    # DDL invalida la caché local (y cierra sus statements).
    var misses_before_truncate = conn.cache_misses()
    _ = conn.execute("TRUNCATE TABLE dbbridge_test_cache")
    assert_equal(conn.cache_size(), 0)
    var misses_after_truncate = conn.cache_misses()
    assert_equal(misses_after_truncate - misses_before_truncate, 1)
    var res2 = conn.query(sql, MariaParams().int64(1))
    assert_equal(res2.row_count(), 0)
    assert_equal(conn.cache_misses() - misses_after_truncate, 1)

    # Cota de entradas: 20 SQL distintas no superan MARIA_STMT_CACHE_MAX.
    for k in range(20):
        var q = "SELECT ? -- c" + String(k)
        var r = conn.query(q, MariaParams().int64(Int64(7)))
        assert_equal(r.row_count(), 1)
        assert_equal(r.row(0).int64(0), Int64(7))
    assert_true(conn.cache_size() <= 16)
    conn.close()


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
