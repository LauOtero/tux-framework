"""Componente opcional ``tux_framework_db``: abstracción de bases de datos.

Re-exporta la fachada pública de ``dbbridge`` (SQLite, PostgreSQL y MariaDB
unificados), además de los clientes nativos ``sqlite``, ``postgres`` y
``mariadb``. Los tres motores cargan sus bibliotecas C con ``dlopen`` en
runtime a través de ``tux_framework.sys.dynlib``; ninguna se enlaza en
compilación ni se importa desde ``tux-framework`` o ``tux_framework_gpu``.

Ejemplo mínimo::

    from tux_framework_db import EngineConfig, Params, connect

    var db = connect(EngineConfig.for_sqlite(":memory:"))
    _ = db.execute("CREATE TABLE t (id INTEGER PRIMARY KEY, name TEXT)")
    _ = db.insert("INSERT INTO t (name) VALUES (?)", Params().text("ada"))
    var res = db.query("SELECT id, name FROM t")
    print(res.row(0).int64(0), res.row(0).text(1))
"""

from tux_framework_db.dbbridge import (
    Backend,
    Connection,
    ConnectionStats,
    DbError,
    DbErrorKind,
    DbMetrics,
    DbRtProfile,
    EngineConfig,
    IsolationLevel,
    Lease,
    Params,
    Pool,
    PoolConfig,
    PoolRef,
    PoolStats,
    QueryOptions,
    Result,
    ResultIterator,
    RetryPolicy,
    Row,
    Transaction,
    Value,
    available_backends,
    backend_from_env,
    connect,
    detect_backend_from_dsn,
    empty_result,
    make_result,
    mariadb_available,
    postgres_available,
    quote_identifier,
    redact_dsn,
    redact_secrets,
    resolve_backend,
    sqlite_available,
    translate_placeholders,
    validate_sql,
)
