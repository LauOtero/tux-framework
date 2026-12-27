"""Pruebas unitarias completas del motor SQLite a través de DBBridge.

Cubre conexión en memoria, CRUD, binding tipado, transacciones con commit,
rollback y savepoints, manejo de errores clasificados, metadatos y pool.
"""

from std.testing import TestSuite, assert_equal, assert_true

from tux_framework_db import (
    Backend,
    DbError,
    DbErrorKind,
    EngineConfig,
    Params,
    Pool,
    PoolConfig,
    QueryOptions,
    connect,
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


def test_connection_basics() raises:
    var db = connect(EngineConfig.for_sqlite(":memory:"))
    assert_equal(db.backend(), Backend.sqlite)
    assert_true(db.is_open())
    assert_true(db.ping())
    assert_true(db.server_version().byte_length() > 0)
    var manual = connect("sqlite::memory:")
    assert_equal(manual.backend(), Backend.sqlite)
    assert_true(manual.ping())
    manual.close()
    assert_true(not manual.is_open())
    assert_true(not manual.ping())
    db.close()
    assert_true(not db.is_open())


def test_crud_and_typed_values() raises:
    var db = connect(EngineConfig.for_sqlite(":memory:"))
    _ = db.execute(
        "CREATE TABLE items ("
        " id INTEGER PRIMARY KEY AUTOINCREMENT,"
        " name TEXT NOT NULL,"
        " qty INTEGER,"
        " price REAL,"
        " active INTEGER,"
        " note TEXT,"
        " data BLOB)"
    )

    var raw: List[UInt8] = [0, 1, 2, 255]
    var inserted = db.insert(
        (
            "INSERT INTO items (name, qty, price, active, note, data) "
            "VALUES (?, ?, ?, ?, ?, ?)"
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
    if case .some(v) = db.last_insert_id():
        assert_equal(v, Int64(1))
    else:
        assert_true(False)

    var res = db.select("SELECT * FROM items WHERE id = ?", Params().int64(1))
    assert_equal(res.row_count(), 1)
    assert_equal(res.column_count(), 7)
    var expected_cols: List[String] = [
        "id",
        "name",
        "qty",
        "price",
        "active",
        "note",
        "data",
    ]
    assert_true(_same_strings(res.column_names(), expected_cols))
    if case .some(idx) = res.column_index("name"):
        assert_equal(idx, 1)
    else:
        assert_true(False)
    if case .some(_) = res.column_index("nope"):
        assert_true(False)
    else:
        pass

    var row = res.row(0)
    assert_equal(row.int64("id"), Int64(1))
    assert_equal(row.int64(0), Int64(1))
    assert_equal(row.text("name"), String("widget"))
    assert_equal(row.text(0), String("1"))
    assert_equal(row.int64("qty"), Int64(5))
    assert_true(row.float64("price") > 9.9)
    assert_true(row.bool("active"))
    assert_true(row.is_null("note"))
    assert_true(row.is_null(5))
    if case .none = row.opt_text("note"):
        pass
    else:
        assert_true(False)
    assert_equal(row.opt_text("name"), String("widget"))
    assert_equal(row.opt_int64("qty"), Int64(5))
    var blob = row.blob("data")
    assert_equal(len(blob), 4)
    assert_equal(blob[3], UInt8(255))
    match row.get("name"):
        case .text(v):
            assert_equal(v, String("widget"))
        case _:
            assert_true(False)

    # Iteración sobre filas
    var seen = 0
    for r in res:
        seen += 1
        assert_equal(r.int64("id"), Int64(1))
    assert_equal(seen, 1)

    # Update
    var updated = db.update(
        "UPDATE items SET qty = ?, note = ? WHERE id = ?",
        Params().int64(10).text("ok").int64(1),
    )
    assert_equal(updated, Int64(1))
    res = db.select(
        "SELECT qty, note FROM items WHERE id = ?", Params().int64(1)
    )
    assert_equal(res.row(0).int64("qty"), Int64(10))
    assert_equal(res.row(0).text("note"), String("ok"))
    assert_true(not res.row(0).is_null("note"))

    # Delete
    var deleted = db.delete("DELETE FROM items WHERE id = ?", Params().int64(1))
    assert_equal(deleted, Int64(1))
    assert_equal(
        db.query("SELECT COUNT(*) FROM items").row(0).int64(0), Int64(0)
    )

    # Errores de acceso tipado
    _ = db.insert(
        "INSERT INTO items (name, qty) VALUES (?, ?)",
        Params().text("x").null(),
    )
    var r2 = db.query("SELECT name, qty FROM items").row(0)
    var type_failed = False
    try:
        _ = r2.int64("name")
    except e:
        type_failed = True
        assert_equal(e.kind, DbErrorKind.type_mismatch)
    assert_true(type_failed)

    var null_failed = False
    try:
        _ = r2.int64("qty")
    except e:
        null_failed = True
        assert_equal(e.kind, DbErrorKind.type_mismatch)
    assert_true(null_failed)

    var col_failed = False
    try:
        _ = r2.text("missing")
    except e:
        col_failed = True
        assert_equal(e.kind, DbErrorKind.not_found)
    assert_true(col_failed)

    var idx_failed = False
    try:
        _ = r2.text(99)
    except e:
        idx_failed = True
        assert_equal(e.kind, DbErrorKind.invalid_parameter)
    assert_true(idx_failed)

    db.close()


def test_error_handling() raises:
    var db = connect(EngineConfig.for_sqlite(":memory:"))
    _ = db.execute("CREATE TABLE u (id INTEGER PRIMARY KEY, v TEXT NOT NULL)")

    # Violación de restricción (UNIQUE/PK)
    _ = db.insert(
        "INSERT INTO u (id, v) VALUES (?, ?)", Params().int64(1).text("a")
    )
    var dup = False
    try:
        _ = db.insert(
            "INSERT INTO u (id, v) VALUES (?, ?)",
            Params().int64(1).text("b"),
        )
    except e:
        dup = True
        assert_equal(e.kind, DbErrorKind.constraint)
        assert_true("sqlite" in e.message)
    assert_true(dup)
    if case .some(err) = db.last_error():
        assert_equal(err.kind, DbErrorKind.constraint)
    else:
        assert_true(False)

    # NOT NULL
    var notnull = False
    try:
        _ = db.insert(
            "INSERT INTO u (id, v) VALUES (?, ?)",
            Params().int64(2).null(),
        )
    except e:
        notnull = True
        assert_equal(e.kind, DbErrorKind.constraint)
    assert_true(notnull)

    # Error de sintaxis
    var syntax = False
    try:
        _ = db.query("SELEC * FROM u")
    except e:
        syntax = True
        assert_equal(e.kind, DbErrorKind.syntax)
    assert_true(syntax)

    # Tabla inexistente
    var missing = False
    try:
        _ = db.query("SELECT * FROM no_existe")
    except e:
        missing = True
        assert_equal(e.kind, DbErrorKind.not_found)
    assert_true(missing)

    # Número de parámetros incorrecto
    var bad_params = False
    try:
        _ = db.execute(
            "INSERT INTO u (id, v) VALUES (?, ?)",
            Params().int64(3),
        )
    except e:
        bad_params = True
        assert_equal(e.kind, DbErrorKind.invalid_parameter)
    assert_true(bad_params)

    # SQL vacío
    var empty = False
    try:
        _ = db.execute("   ")
    except e:
        empty = True
        assert_equal(e.kind, DbErrorKind.invalid_parameter)
    assert_true(empty)

    db.close()


def test_transactions() raises:
    var db = connect(EngineConfig.for_sqlite(":memory:"))
    _ = db.execute("CREATE TABLE t (id INTEGER PRIMARY KEY, v TEXT)")

    # Commit
    var tx = db.begin()
    assert_true(tx.is_active())
    _ = tx.execute("INSERT INTO t (v) VALUES (?)", Params().text("a"))
    assert_equal(tx.query("SELECT COUNT(*) FROM t").row(0).int64(0), Int64(1))
    tx.commit()
    assert_true(not tx.is_active())
    assert_equal(db.query("SELECT COUNT(*) FROM t").row(0).int64(0), Int64(1))

    # Rollback explícito
    var tx2 = db.begin()
    _ = tx2.execute("INSERT INTO t (v) VALUES (?)", Params().text("b"))
    tx2.rollback()
    assert_equal(db.query("SELECT COUNT(*) FROM t").row(0).int64(0), Int64(1))

    # Rollback implícito al destruir el guard (sin commit)
    for _ in range(1):
        var tx3 = db.begin()
        _ = tx3.execute("INSERT INTO t (v) VALUES (?)", Params().text("c"))
    assert_equal(db.query("SELECT COUNT(*) FROM t").row(0).int64(0), Int64(1))

    # Savepoint + rollback_to + commit
    var tx4 = db.begin()
    _ = tx4.execute("INSERT INTO t (v) VALUES (?)", Params().text("d"))
    tx4.savepoint("sp1")
    _ = tx4.execute("INSERT INTO t (v) VALUES (?)", Params().text("e"))
    assert_equal(tx4.query("SELECT COUNT(*) FROM t").row(0).int64(0), Int64(3))
    tx4.rollback_to("sp1")
    assert_equal(tx4.query("SELECT COUNT(*) FROM t").row(0).int64(0), Int64(2))
    tx4.release("sp1")
    tx4.commit()
    assert_equal(db.query("SELECT COUNT(*) FROM t").row(0).int64(0), Int64(2))

    # Savepoint inválido
    var tx5 = db.begin()
    var bad_sp = False
    try:
        tx5.savepoint("mal nombre!")
    except e:
        bad_sp = True
        assert_equal(e.kind, DbErrorKind.invalid_parameter)
    assert_true(bad_sp)
    tx5.rollback()

    # Operación fuera de transacción finalizada
    var closed_tx = False
    try:
        _ = tx5.execute("INSERT INTO t (v) VALUES (?)", Params().text("z"))
    except e:
        closed_tx = True
        assert_equal(e.kind, DbErrorKind.invalid_parameter)
    assert_true(closed_tx)

    db.close()


def test_metadata_and_pool() raises:
    var cfg = EngineConfig.for_sqlite(":memory:")
    var db = connect(cfg)
    _ = db.execute("CREATE TABLE alpha (id INTEGER PRIMARY KEY, name TEXT)")
    _ = db.execute("CREATE TABLE beta (x INTEGER)")
    var tables = db.tables()
    assert_true(_contains(tables, "alpha"))
    assert_true(_contains(tables, "beta"))
    var cols = db.table_columns("alpha")
    var expected_alpha: List[String] = ["id", "name"]
    assert_true(_same_strings(cols, expected_alpha))
    db.close()

    # Pool: reutilización, agotamiento y cierre
    var pool = Pool(cfg, PoolConfig(max_size=1))
    var c1 = pool.acquire()
    _ = c1.execute("CREATE TABLE pooled (x INTEGER)")
    var exhausted = False
    try:
        _ = pool.acquire()
    except e:
        exhausted = True
        assert_equal(e.kind, DbErrorKind.timeout)
    assert_true(exhausted)
    pool.release(c1^)
    assert_equal(pool.idle_count(), 1)
    var c2 = pool.acquire()
    assert_true(_contains(c2.tables(), "pooled"))
    pool.release(c2^)
    pool.close()
    assert_equal(pool.idle_count(), 0)
    var closed_pool = False
    try:
        _ = pool.acquire()
    except e:
        closed_pool = True
        assert_equal(e.kind, DbErrorKind.connection)
    assert_true(closed_pool)

    # Una conexión cerrada devuelta al pool se descarta y se repone el cupo.
    var pool2 = Pool(cfg, PoolConfig(max_size=1))
    var cx = pool2.acquire()
    cx.close()
    pool2.release(cx^)
    assert_equal(pool2.idle_count(), 0)
    assert_equal(pool2.created_count(), 0)
    var cy = pool2.acquire()
    assert_true(cy.is_open())
    pool2.release(cy^)
    assert_equal(pool2.idle_count(), 1)
    pool2.close()

    # Con validación activa, una conexión sana se entrega tras el ping.
    var pool3 = Pool(cfg, PoolConfig(max_size=1, validate_on_acquire=True))
    var cz = pool3.acquire()
    _ = cz.execute("CREATE TABLE validated (x INTEGER)")
    pool3.release(cz^)
    var cw = pool3.acquire()
    assert_true(cw.is_open())
    assert_true(_contains(cw.tables(), "validated"))
    pool3.release(cw^)
    var pst = pool3.stats()
    assert_equal(pst.total_acquires, Int64(2))
    assert_equal(pst.total_releases, Int64(2))
    assert_equal(pst.total_created, Int64(1))
    assert_equal(pst.total_discarded, Int64(0))
    pool3.close()


def test_int64_limits_and_blob_roundtrip() raises:
    var db = connect(EngineConfig.for_sqlite(":memory:"))
    _ = db.execute("CREATE TABLE limits (i INTEGER, b BLOB)")
    var minv: Int64 = Int64(-9223372036854775807) - 1
    var maxv: Int64 = Int64(9223372036854775807)
    var payload: List[UInt8] = [0, 1, 255, 65, 0]
    var span = Span(unsafe_ptr=payload.unsafe_ptr(), length=len(payload))
    _ = db.execute(
        "INSERT INTO limits (i, b) VALUES (?, ?)",
        Params().int64(minv).blob(span),
    )
    _ = db.execute(
        "INSERT INTO limits (i, b) VALUES (?, ?)",
        Params().int64(maxv).blob(span),
    )
    var res = db.query("SELECT i, b FROM limits ORDER BY i")
    assert_equal(res.row_count(), 2)
    assert_equal(res.row(0).int64("i"), minv)
    assert_equal(res.row(1).int64("i"), maxv)
    var got = res.row(0).blob("b")
    assert_equal(len(got), 5)
    assert_equal(got[0], UInt8(0))
    assert_equal(got[2], UInt8(255))
    assert_equal(got[4], UInt8(0))

    # El iterador debe recorrer todas las filas en orden.
    var sum: Int64 = 0
    for row in res:
        sum += row.int64("i")
    assert_equal(sum, Int64(-1))
    db.close()


def test_query_options_and_metrics() raises:
    var db = connect(EngineConfig.for_sqlite(":memory:"))
    _ = db.execute("CREATE TABLE nums (n INTEGER)")
    for i in range(5):
        _ = db.execute(
            "INSERT INTO nums (n) VALUES (?)", Params().int64(Int64(i))
        )
    var limited = db.query(
        "SELECT n FROM nums ORDER BY n",
        Params(),
        QueryOptions(max_rows=2),
    )
    assert_equal(limited.row_count(), 2)
    assert_equal(limited.row(0).int64(0), Int64(0))
    assert_equal(limited.row(1).int64(0), Int64(1))
    var all = db.select(
        "SELECT n FROM nums ORDER BY n", Params(), QueryOptions()
    )
    assert_equal(all.row_count(), 5)
    var st = db.stats()
    assert_equal(st.statements, Int64(6))
    assert_equal(st.queries, Int64(2))
    assert_equal(st.rows_returned, Int64(10))
    assert_equal(st.errors, Int64(0))

    var failed = False
    try:
        _ = db.query("SELECT * FROM tabla_inexistente")
    except e:
        failed = True
    assert_true(failed)
    assert_equal(db.stats().errors, Int64(1))
    db.close()

    # Timeout de consulta con hilo temporizador (SQLite interrupt).
    var db2 = connect(EngineConfig.for_sqlite(":memory:"))
    var timed_out = False
    try:
        _ = db2.query(
            (
                "WITH RECURSIVE cnt(x) AS ("
                " SELECT 1 UNION ALL SELECT x + 1 FROM cnt WHERE x < 200000000"
                ") SELECT sum(x) FROM cnt"
            ),
            Params(),
            QueryOptions(timeout_ms=50),
        )
    except e:
        timed_out = True
        assert_equal(e.kind, DbErrorKind.timeout)
    assert_true(timed_out)
    # La conexión sigue utilizable tras la interrupción.
    assert_equal(db2.query("SELECT 1").row(0).int64(0), Int64(1))
    db2.close()


def test_execute_many_batch() raises:
    """T-210: lote portable reutilizando la caché de sentencias."""
    var db = connect(EngineConfig.for_sqlite(":memory:"))
    _ = db.execute("CREATE TABLE batch_t (id INTEGER PRIMARY KEY, v TEXT)")
    var batch = List[Params]()
    for i in range(100):
        batch.append(Params().int64(Int64(i)).text("v" + String(i)))
    var total = db.execute_many(
        "INSERT INTO batch_t (id, v) VALUES (?, ?)", batch
    )
    assert_equal(total, Int64(100))
    var res = db.query("SELECT COUNT(*) FROM batch_t")
    assert_equal(res.row(0).int64(0), Int64(100))
    db.close()


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
