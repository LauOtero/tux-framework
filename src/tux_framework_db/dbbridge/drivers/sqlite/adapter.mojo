"""Adaptador SQLite de DBBridge sobre el paquete ``sqlite``.

Traduce parámetros y resultados al modelo portable, aplica el dialecto (``?``)
y convierte ``SqliteError`` en ``DbError`` clasificado.
"""

from std.memory import ArcPointer

from tux_framework_db.sqlite import (
    Connection as SqliteConnection,
    Params as SqliteParams,
    Result as SqliteResult,
    SqliteError,
    Transaction as SqliteTransaction,
    Value as SqliteValue,
)

from ...core.config import EngineConfig
from ...core.dialect import redact_secrets, translate_placeholders
from ...core.params import Params
from ...core.result import Result, make_result
from ...core.types import (
    Backend,
    DbError,
    DbErrorKind,
    IsolationLevel,
    Value,
)


def _substr(s: String, start: Int) -> String:
    """Devuelve ``s[start:]`` por bytes, recortado a los límites."""
    var b = s.as_bytes()
    var n = len(b)
    var a = start if start > 0 else 0
    if a >= n:
        return String("")
    return String(StringSpan(unsafe_from_utf8=Span(b)[a:n]))


def _sqlite_path(config: EngineConfig) -> String:
    """Resuelve la ruta de base SQLite a partir de la configuración.

    Acepta ``:memory:``, rutas directas y prefijos ``sqlite:``/``sqlite://``.
    """
    var dsn = config.dsn
    if dsn.byte_length() == 0:
        if config.database.byte_length() > 0:
            return config.database.copy()
        return String(":memory:")
    if dsn.startswith("sqlite://"):
        var rest = _substr(dsn, 9)
        return rest if rest.byte_length() > 0 else String(":memory:")
    if dsn.startswith("sqlite:"):
        var rest = _substr(dsn, 7)
        return rest if rest.byte_length() > 0 else String(":memory:")
    return dsn.copy()


def _map_sqlite_error(e: SqliteError) -> DbError:
    """Convierte un ``SqliteError`` en ``DbError`` portable."""
    var kind: DbErrorKind
    match e.code:
        case .constraint:
            kind = DbErrorKind.constraint
        case .busy:
            kind = DbErrorKind.timeout
        case .locked:
            kind = DbErrorKind.timeout
        case .misuse:
            kind = DbErrorKind.invalid_parameter
        case .range:
            kind = DbErrorKind.invalid_parameter
        case .mismatch:
            kind = DbErrorKind.type_mismatch
        case .readonly:
            kind = DbErrorKind.permission
        case .perm:
            kind = DbErrorKind.permission
        case .auth:
            kind = DbErrorKind.permission
        case .cantopen:
            kind = DbErrorKind.connection
        case .notfound:
            kind = DbErrorKind.not_found
        case .ioerr:
            kind = DbErrorKind.connection
        case .interrupt:
            kind = DbErrorKind.timeout
        case .error:
            var lower = e.message.lower()
            if "syntax" in lower:
                kind = DbErrorKind.syntax
            elif (
                "no such table" in lower
                or "no such column" in lower
                or "no such function" in lower
            ):
                kind = DbErrorKind.not_found
            elif (
                "unique" in lower
                or "not null" in lower
                or "foreign key" in lower
                or "check constraint" in lower
            ):
                kind = DbErrorKind.constraint
            else:
                kind = DbErrorKind.unknown
        case _:
            kind = DbErrorKind.unknown
    return DbError(
        kind,
        "sqlite: " + redact_secrets(e.message),
        sql=e.sql.copy(),
        native_code=String(e.code.name()),
    )


def _to_sqlite_params(params: Params) -> SqliteParams:
    """Convierte los parámetros portables al constructor de ``sqlite``."""
    var out = SqliteParams()
    for i in range(len(params)):
        match params._values[i]:
            case .null():
                out = out^.null()
            case .integer(v):
                out = out^.int64(v)
            case .real(v):
                out = out^.float64(v)
            case .text(v):
                out = out^.text(StringSpan(v))
            case .blob(v):
                out = out^.blob(Span(unsafe_ptr=v.unsafe_ptr(), length=len(v)))
    return out^


def _convert_value(var v: SqliteValue) -> Value:
    """Convierte un ``sqlite.Value`` en ``dbbridge.Value``."""
    match v:
        case .null():
            return Value.null()
        case .integer(x):
            return Value.integer(x)
        case .real(x):
            return Value.real(x)
        case .text(x):
            return Value.text(x.copy())
        case .blob(x):
            return Value.blob(x.copy())


def _convert_result(res: SqliteResult) raises DbError -> Result:
    """Materializa un ``sqlite.Result`` como ``dbbridge.Result``."""
    var names = List[String]()
    var ncols = res.column_count()
    for c in range(ncols):
        names.append(res.column_name(c))
    var rows_values = List[List[Value]]()
    rows_values.reserve(res.row_count())
    try:
        for r in range(res.row_count()):
            var row = res.row(r)
            var vals = List[Value]()
            vals.reserve(ncols)
            for c in range(ncols):
                var cell = row[c]
                vals.append(_convert_value(cell^))
            rows_values.append(vals^)
    except e:
        raise _map_sqlite_error(e)
    return make_result(
        names^,
        rows_values^,
        res.rows_affected(),
        res.last_insert_rowid(),
    )


def _open_connection(
    config: EngineConfig,
) raises DbError -> ArcPointer[SqliteConnection]:
    """Abre una conexión SQLite según ``config``."""
    var path = _sqlite_path(config)
    try:
        return ArcPointer(SqliteConnection(StringSpan(path)))
    except e:
        raise _map_sqlite_error(e)


def _execute(
    conn: ArcPointer[SqliteConnection], sql: StringSpan, params: Params
) raises DbError -> Tuple[Int64, Optional[Int64]]:
    """Ejecuta una sentencia y devuelve ``(filas_afectadas, last_rowid)``."""
    var sql_text = translate_placeholders(Backend.sqlite, sql)
    var res: SqliteResult
    try:
        res = conn[].execute(StringSpan(sql_text), _to_sqlite_params(params))
    except e:
        raise _map_sqlite_error(e)
    return (res.rows_affected(), Optional(res.last_insert_rowid()))


def _query(
    conn: ArcPointer[SqliteConnection], sql: StringSpan, params: Params
) raises DbError -> Result:
    """Ejecuta una consulta y materializa las filas en ``Result`` portable."""
    var sql_text = translate_placeholders(Backend.sqlite, sql)
    var res: SqliteResult
    try:
        res = conn[].execute(StringSpan(sql_text), _to_sqlite_params(params))
    except e:
        raise _map_sqlite_error(e)
    return _convert_result(res)


def _begin(
    conn: ArcPointer[SqliteConnection], level: IsolationLevel
) raises DbError -> ArcPointer[SqliteTransaction]:
    """Inicia una transacción SQLite (el nivel se acepta como mejor esfuerzo).
    """
    _ = level
    try:
        return ArcPointer(conn[].begin())
    except e:
        raise _map_sqlite_error(e)


def _tx_execute(
    tx: ArcPointer[SqliteTransaction], sql: StringSpan, params: Params
) raises DbError -> Tuple[Int64, Optional[Int64]]:
    """Ejecuta una sentencia dentro de la transacción SQLite."""
    var sql_text = translate_placeholders(Backend.sqlite, sql)
    var res: SqliteResult
    try:
        res = tx[].execute(StringSpan(sql_text), _to_sqlite_params(params))
    except e:
        raise _map_sqlite_error(e)
    return (res.rows_affected(), Optional(res.last_insert_rowid()))


def _tx_query(
    tx: ArcPointer[SqliteTransaction], sql: StringSpan, params: Params
) raises DbError -> Result:
    """Ejecuta una consulta dentro de la transacción SQLite."""
    var sql_text = translate_placeholders(Backend.sqlite, sql)
    var res: SqliteResult
    try:
        res = tx[].execute(StringSpan(sql_text), _to_sqlite_params(params))
    except e:
        raise _map_sqlite_error(e)
    return _convert_result(res)


def _tx_commit(tx: ArcPointer[SqliteTransaction]) raises DbError:
    """Confirma la transacción."""
    try:
        tx[].commit()
    except e:
        raise _map_sqlite_error(e)


def _tx_rollback(tx: ArcPointer[SqliteTransaction]) raises DbError:
    """Revierte la transacción."""
    try:
        tx[].rollback()
    except e:
        raise _map_sqlite_error(e)


def _tx_savepoint(
    tx: ArcPointer[SqliteTransaction], name: StringSpan
) raises DbError:
    """Crea un savepoint."""
    try:
        tx[].savepoint(name)
    except e:
        raise _map_sqlite_error(e)


def _tx_rollback_to(
    tx: ArcPointer[SqliteTransaction], name: StringSpan
) raises DbError:
    """Revierte hasta el savepoint ``name``."""
    try:
        tx[].rollback_to(name)
    except e:
        raise _map_sqlite_error(e)


def _tx_release(
    tx: ArcPointer[SqliteTransaction], name: StringSpan
) raises DbError:
    """Libera el savepoint ``name``."""
    try:
        tx[].release(name)
    except e:
        raise _map_sqlite_error(e)


def _tx_is_active(tx: ArcPointer[SqliteTransaction]) -> Bool:
    """Indica si la transacción sigue activa."""
    return tx[].is_active()
