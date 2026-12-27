"""DBBridge: framework de abstracción de bases de datos en Mojo 1.3.

API unificada sobre **SQLite**, **PostgreSQL** y **MariaDB/MySQL** con
detección automática de motor, selección explícita, CRUD, transacciones,
metadatos y pool de conexiones. Todos los motores comparten la misma
superficie pública (``Connection``, ``Transaction``, ``Params``, ``Result``,
``Row``, ``Value``, ``DbError``), por lo que cambiar de motor solo requiere
cambiar ``EngineConfig`` o el DSN.

Ejemplo mínimo::

    from dbbridge import EngineConfig, Params, connect

    var db = connect(EngineConfig.for_sqlite(":memory:"))
    _ = db.execute("CREATE TABLE t (id INTEGER PRIMARY KEY, name TEXT)")
    _ = db.insert("INSERT INTO t (name) VALUES (?)", Params().text("ada"))
    var res = db.query("SELECT id, name FROM t")
    print(res.row(0).int64(0), res.row(0).text(1))
"""

from .connection import (
    Connection,
    ConnectionStats,
    Transaction,
    connect,
    resolve_backend,
)
from .core import (
    Backend,
    DbError,
    DbErrorKind,
    DbMetrics,
    DbRtProfile,
    EngineConfig,
    IsolationLevel,
    Params,
    QueryOptions,
    Result,
    ResultIterator,
    RetryPolicy,
    Row,
    Value,
    empty_result,
    make_result,
    quote_identifier,
    redact_dsn,
    redact_secrets,
    translate_placeholders,
    validate_sql,
)
from .ffi import (
    available_backends,
    backend_from_env,
    detect_backend_from_dsn,
    mariadb_available,
    postgres_available,
    sqlite_available,
)
from .pool import Lease, Pool, PoolConfig, PoolRef, PoolStats
