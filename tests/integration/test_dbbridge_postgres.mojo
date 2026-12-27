"""Pruebas unitarias del motor PostgreSQL a través de DBBridge.

La parte sin servidor comprueba la clasificación del fallo de conexión. Las
pruebas live (CRUD, transacciones, savepoints, errores, metadatos) requieren
un servidor real indicado en ``DBBRIDGE_TEST_PG_DSN``; si la variable no está
definida, el programa falla explícitamente como fallo de entorno.
"""

from std.os import getenv
from std.testing import TestSuite, assert_equal, assert_true

from tux_framework_db import (
    Backend,
    DbErrorKind,
    EngineConfig,
    IsolationLevel,
    Params,
    QueryOptions,
    connect,
)
from tux_framework_db.postgres import (
    Connection as PgConnection,
    Params as PgParams,
)
from tux_framework_db.postgres.pool import (
    ConnectionPool,
    PoolConfig as PgPoolConfig,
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


def test_connection_failure() raises:
    var kind = DbErrorKind.unknown
    var code = String("")
    var failed = False
    try:
        _ = connect(
            EngineConfig(
                backend=Backend.postgres,
                dsn="postgresql://nobody@127.0.0.1:1/nope?connect_timeout=1",
            )
        )
    except e:
        failed = True
        kind = e.kind
        code = e.native_code
    assert_true(failed, "la conexión a puerto muerto debería fallar")
    assert_equal(kind, DbErrorKind.connection)
    assert_equal(code, String("08001"))


def _pg_dsn() raises -> String:
    """DSN de pruebas; falla de forma explícita si falta la variable."""
    var dsn = getenv("DBBRIDGE_TEST_PG_DSN", "")
    if dsn.byte_length() == 0:
        raise Error(
            "test_dbbridge_postgres: fallo de entorno: defina "
            "DBBRIDGE_TEST_PG_DSN con la URI de un servidor PostgreSQL de "
            "pruebas"
        )
    return dsn^


def test_live() raises:
    var dsn = _pg_dsn()
    var db = connect(Backend.postgres, dsn)
    assert_equal(db.backend(), Backend.postgres)
    assert_true(db.is_open())
    assert_true(db.ping())
    assert_true(db.server_version().byte_length() > 0)

    _ = db.execute("DROP TABLE IF EXISTS dbbridge_test_pg")
    _ = db.execute("DROP TABLE IF EXISTS dbbridge_test_pg_u")
    _ = db.execute("DROP TABLE IF EXISTS dbbridge_test_pg_tx")
    _ = db.execute(
        "CREATE TABLE dbbridge_test_pg ("
        " id BIGSERIAL PRIMARY KEY,"
        " name TEXT NOT NULL,"
        " qty BIGINT,"
        " price DOUBLE PRECISION,"
        " active BOOLEAN,"
        " note TEXT,"
        " data BYTEA)"
    )

    # --- CRUD + binding tipado ---
    var raw: List[UInt8] = [0, 1, 2, 255]
    var inserted = db.insert(
        (
            "INSERT INTO dbbridge_test_pg "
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
    if case .none = db.last_insert_id():
        pass
    else:
        assert_true(False)

    var res = db.select(
        (
            "SELECT id, name, qty, price, active, note, data "
            "FROM dbbridge_test_pg WHERE name = ?"
        ),
        Params().text("widget"),
    )
    assert_equal(res.row_count(), 1)
    assert_equal(res.column_count(), 7)
    var row = res.row(0)
    var new_id = row.int64("id")
    assert_true(new_id > 0)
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

    # INSERT ... RETURNING id (soporte PostgreSQL)
    var ret = db.query(
        "INSERT INTO dbbridge_test_pg (name, qty) VALUES (?, ?) RETURNING id",
        Params().text("ret").int64(1),
    )
    assert_true(ret.row(0).int64("id") > new_id)

    var seen = 0
    for r in res:
        seen += 1
        assert_equal(r.text("name"), String("widget"))
    assert_equal(seen, 1)

    var updated = db.update(
        "UPDATE dbbridge_test_pg SET qty = ?, note = ? WHERE id = ?",
        Params().int64(10).text("ok").int64(new_id),
    )
    assert_equal(updated, Int64(1))
    res = db.select(
        "SELECT qty, note FROM dbbridge_test_pg WHERE id = ?",
        Params().int64(new_id),
    )
    assert_equal(res.row(0).int64("qty"), Int64(10))
    assert_equal(res.row(0).text("note"), String("ok"))

    var deleted = db.delete(
        "DELETE FROM dbbridge_test_pg WHERE name = ?", Params().text("ret")
    )
    assert_equal(deleted, Int64(1))

    # --- Errores ---
    _ = db.execute(
        "CREATE TABLE dbbridge_test_pg_u ("
        " id BIGINT PRIMARY KEY, v TEXT NOT NULL)"
    )
    _ = db.insert(
        "INSERT INTO dbbridge_test_pg_u (id, v) VALUES (?, ?)",
        Params().int64(1).text("a"),
    )
    var dup = False
    try:
        _ = db.insert(
            "INSERT INTO dbbridge_test_pg_u (id, v) VALUES (?, ?)",
            Params().int64(1).text("b"),
        )
    except e:
        dup = True
        assert_equal(e.kind, DbErrorKind.constraint)
        assert_equal(e.native_code, String("23505"))
    assert_true(dup)

    var notnull = False
    try:
        _ = db.insert(
            "INSERT INTO dbbridge_test_pg_u (id, v) VALUES (?, ?)",
            Params().int64(2).null(),
        )
    except e:
        notnull = True
        assert_equal(e.kind, DbErrorKind.constraint)
    assert_true(notnull)

    var syntax = False
    try:
        _ = db.query("SELEC * FROM dbbridge_test_pg_u")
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
            "INSERT INTO dbbridge_test_pg_u (id, v) VALUES (?, ?)",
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
    _ = db.execute("CREATE TABLE dbbridge_test_pg_tx (id BIGINT PRIMARY KEY)")

    var tx = db.begin()
    assert_true(tx.is_active())
    _ = tx.execute(
        "INSERT INTO dbbridge_test_pg_tx (id) VALUES (?)", Params().int64(1)
    )
    assert_equal(
        tx.query("SELECT COUNT(*) FROM dbbridge_test_pg_tx").row(0).int64(0),
        Int64(1),
    )
    tx.commit()
    assert_true(not tx.is_active())
    assert_equal(
        db.query("SELECT COUNT(*) FROM dbbridge_test_pg_tx").row(0).int64(0),
        Int64(1),
    )

    var tx2 = db.begin()
    _ = tx2.execute(
        "INSERT INTO dbbridge_test_pg_tx (id) VALUES (?)", Params().int64(2)
    )
    tx2.rollback()
    assert_equal(
        db.query("SELECT COUNT(*) FROM dbbridge_test_pg_tx").row(0).int64(0),
        Int64(1),
    )

    for _ in range(1):
        var tx3 = db.begin()
        _ = tx3.execute(
            "INSERT INTO dbbridge_test_pg_tx (id) VALUES (?)",
            Params().int64(3),
        )
    assert_equal(
        db.query("SELECT COUNT(*) FROM dbbridge_test_pg_tx").row(0).int64(0),
        Int64(1),
    )

    var tx4 = db.begin_with(IsolationLevel.serializable)
    _ = tx4.execute(
        "INSERT INTO dbbridge_test_pg_tx (id) VALUES (?)", Params().int64(4)
    )
    tx4.savepoint("sp1")
    _ = tx4.execute(
        "INSERT INTO dbbridge_test_pg_tx (id) VALUES (?)", Params().int64(5)
    )
    tx4.rollback_to("sp1")
    tx4.release("sp1")
    tx4.commit()
    assert_equal(
        db.query("SELECT COUNT(*) FROM dbbridge_test_pg_tx").row(0).int64(0),
        Int64(2),
    )

    # --- Metadatos ---
    assert_true(_contains(db.tables(), "dbbridge_test_pg"))
    var expected_cols: List[String] = [
        "id",
        "name",
        "qty",
        "price",
        "active",
        "note",
        "data",
    ]
    assert_true(
        _same_strings(db.table_columns("dbbridge_test_pg"), expected_cols)
    )

    # Limpieza
    _ = db.execute("DROP TABLE IF EXISTS dbbridge_test_pg")
    _ = db.execute("DROP TABLE IF EXISTS dbbridge_test_pg_u")
    _ = db.execute("DROP TABLE IF EXISTS dbbridge_test_pg_tx")
    db.close()
    assert_true(not db.is_open())


def test_live_query_timeout() raises:
    var dsn = _pg_dsn()
    var db = connect(Backend.postgres, dsn)
    var timed_out = False
    try:
        _ = db.query(
            "SELECT pg_sleep(5)", Params(), QueryOptions(timeout_ms=100)
        )
    except e:
        timed_out = True
        assert_equal(e.kind, DbErrorKind.timeout)
    assert_true(timed_out)
    assert_true(db.ping())
    db.close()


def test_live_pool() raises:
    """Pool PostgreSQL: lease RAII, espera temporizada, stats y cierre."""
    var dsn = _pg_dsn()
    var pool = ConnectionPool(
        dsn,
        PgPoolConfig(max_size=1, acquire_timeout_ms=50, min_idle=0),
    )
    assert_equal(pool.ref().stats().idle, 0)
    with pool.lease() as lease:
        var res = lease.connection().query("SELECT 1 AS one")
        assert_equal(res.row(0).int64("one"), Int64(1))
        assert_true(lease.backend_pid() > 0)
        # Con la única conexión prestada, otra espera 50 ms y falla 53300.
        var timed_out = False
        try:
            with pool.lease() as _second:
                pass
        except e:
            timed_out = True
        assert_true(timed_out)
    var st = pool.stats()
    assert_equal(st.idle, 1)
    assert_equal(st.busy, 0)
    assert_true(st.opened >= 1)
    assert_true(st.waits >= 1)
    assert_true(st.timeouts >= 1)
    pool.close()
    var closed = False
    try:
        with pool.lease() as lease:
            var _ = lease.connection().ping()
    except e:
        closed = True
    assert_true(closed)


def test_live_statement_cache() raises:
    """T-208: caché de sentencias preparadas, invalidación y acotación."""
    var dsn = _pg_dsn()
    var conn = PgConnection(dsn)
    _ = conn.execute(
        "CREATE TABLE IF NOT EXISTS dbbridge_test_cache "
        "(id BIGINT PRIMARY KEY, v TEXT)"
    )
    _ = conn.execute("TRUNCATE dbbridge_test_cache")
    _ = conn.execute(
        "INSERT INTO dbbridge_test_cache (id, v) VALUES ($1, $2)",
        PgParams().int64(1).text("x"),
    )
    var sql = "SELECT v FROM dbbridge_test_cache WHERE id = $1"
    for _ in range(100):
        var res = conn.query(sql, PgParams().int64(1))
        assert_equal(res.row(0).text(0), String("x"))
    # 1 miss del INSERT + 1 miss del primer SELECT; 99 aciertos.
    assert_equal(conn.cache_misses(), 2)
    assert_true(conn.cache_hits() >= 99)
    assert_equal(conn.cache_size(), 2)

    # DDL invalida la caché local.
    _ = conn.execute("TRUNCATE dbbridge_test_cache")
    assert_equal(conn.cache_size(), 0)
    var res2 = conn.query(sql, PgParams().int64(1))
    assert_equal(res2.num_rows(), 0)
    assert_equal(conn.cache_misses(), 3)

    # Cota de entradas: 20 SQL distintas no superan PREPARED_CACHE_MAX (16).
    for k in range(20):
        var q = "SELECT $1::bigint + " + String(k)
        var r = conn.query(q, PgParams().int64(0))
        assert_equal(r.row(0).int64(0), Int64(k))
    assert_true(conn.cache_size() <= 16)
    conn.close()


def test_live_row_view() raises:
    """T-209: `RowView` (vista prestada) expone los mismos valores que `Row`."""
    var dsn = _pg_dsn()
    var conn = PgConnection(dsn)
    var res = conn.query(
        "SELECT 7::int2 AS a, 42::int4 AS b, -9007199254740993::int8 AS c, "
        "'t'::bool AS d, 3.5::float4 AS e, -0.25::float8 AS f, "
        "'\\xdeadbeef'::bytea AS g, 'hola'::text AS h, NULL::text AS i"
    )
    assert_equal(res.num_rows(), 1)
    var snap = res.row(0)
    var view = res.view(0)
    assert_equal(view.num_cols(), 9)
    assert_equal(view.column_index("b"), 1)
    assert_equal(view.int16(0), snap.int16(0))
    assert_equal(view.int32(1), snap.int32(1))
    assert_equal(view.int64(2), snap.int64(2))
    assert_equal(view.bool(3), snap.bool(3))
    assert_equal(view.float32(4), snap.float32(4))
    assert_equal(view.float64(5), snap.float64(5))
    assert_equal(view.column_oid(0), snap.column_oid(0))
    assert_equal(len(view.bytea(6)), 4)
    assert_equal(view.bytea(6)[0], UInt8(0xDE))
    assert_equal(view.text(7), String("hola"))
    assert_true(view.is_null(8))
    assert_true(snap.is_null(8))
    if case .none = view.opt_text(8):
        pass
    else:
        assert_true(False)
    # `to_row` es una instantánea independiente del Result.
    var copied = view.to_row()
    assert_equal(copied.text(7), String("hola"))
    conn.close()


def test_live_binary_protocol() raises:
    """T-210: paridad texto vs binario y fallback de tipos no binarios."""
    var dsn = _pg_dsn()
    var conn = PgConnection(dsn)
    var sql = (
        "SELECT 32767::int2 AS i2, (-2147483648)::int4 AS i4, "
        "9007199254740993::int8 AS i8, 't'::bool AS b, "
        "1.5::float4 AS f4, -2.25::float8 AS f8, "
        "'\\x00ff11'::bytea AS bl, 'hola'::text AS tx, "
        "DATE '2024-03-15' AS dt, TIME '13:14:15.5' AS tm, "
        "TIMESTAMP '2024-03-15 13:14:15.5' AS ts, "
        "TIMESTAMPTZ '2024-03-15 13:14:15.5+00' AS tz, "
        "'a0eebc99-9c0b-4ef8-bb6d-6bb9bd380a11'::uuid AS uu, "
        "'{\"a\":1}'::jsonb AS js, NULL::int8 AS nul"
    )
    var rt = conn.query(sql)
    var rb = conn.query_binary(sql)
    assert_true(not rt.is_binary())
    assert_true(rb.is_binary())
    assert_equal(rb.num_rows(), 1)
    assert_equal(rb.num_cols(), 15)
    var a = rt.row(0)
    var c = rb.row(0)
    assert_equal(c.int16(0), a.int16(0))
    assert_equal(c.int32(1), a.int32(1))
    assert_equal(c.int64(2), a.int64(2))
    assert_equal(c.bool(3), a.bool(3))
    assert_equal(c.float32(4), a.float32(4))
    assert_equal(c.float64(5), a.float64(5))
    var ba = a.bytea(6)
    var bc = c.bytea(6)
    assert_equal(len(bc), 3)
    for i in range(len(ba)):
        assert_equal(bc[i], ba[i])
    assert_equal(c.text(7), a.text(7))
    assert_equal(c.date_days(8), a.date_days(8))
    assert_equal(c.time_micros(9), a.time_micros(9))
    assert_equal(c.timestamp_micros(10), a.timestamp_micros(10))
    assert_equal(c.timestamptz_micros(11), a.timestamptz_micros(11))
    assert_equal(c.uuid(12), a.uuid(12))
    assert_equal(c.json(13), a.json(13))
    assert_true(c.is_null(14))
    assert_true(a.is_null(14))

    # Vista binaria: mismos valores sin instantánea.
    var vb = rb.view(0)
    assert_equal(vb.int64(2), a.int64(2))
    assert_true(vb.is_null(14))

    # Sentencia preparada en modo binario.
    var stmt = conn.prepare("tux_test_bin", "SELECT $1::int8 AS n, $2::text AS s")
    var rp = stmt.query_binary(PgParams().int64(-42).text("ok"))
    assert_equal(rp.row(0).int64("n"), Int64(-42))
    assert_equal(rp.row(0).text("s"), String("ok"))
    stmt.deallocate()
    conn.close()


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
