"""Adaptador PostgreSQL de DBBridge sobre el paquete ``postgres``.

Traduce ``?`` a ``$1..$n``, convierte parámetros y resultados al modelo
portable y clasifica los errores a partir de su SQLSTATE.
"""

from std.memory import ArcPointer

from tux_framework_db.postgres import (
    Connection as PostgresConnection,
    ConnectionConfig as PostgresConfig,
    OID_BOOL,
    OID_BYTEA,
    OID_FLOAT4,
    OID_FLOAT8,
    OID_INT2,
    OID_INT4,
    OID_INT8,
    Params as PostgresParams,
    Result as PostgresResult,
    Transaction as PostgresTransaction,
    sqlstate_class,
    sqlstate_of,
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


def _map_postgres_error(err: Error, sql: String = "") -> DbError:
    """Clasifica un ``Error`` de PostgreSQL según su SQLSTATE.

    Args:
        err: Error capturado del paquete ``postgres``.
        sql: Sentencia asociada (opcional).

    Returns:
        ``DbError`` con el tipo portable y el SQLSTATE como código nativo.
    """
    var code = sqlstate_of(err)
    var cls = sqlstate_class(code)
    var kind = DbErrorKind.unknown
    if code == "08P01" or cls == "07":
        kind = DbErrorKind.invalid_parameter
    elif cls == "08":
        kind = DbErrorKind.connection
    elif cls == "23":
        kind = DbErrorKind.constraint
    elif code == "42P01" or code == "42703" or code == "3F000":
        kind = DbErrorKind.not_found
    elif code == "42501" or cls == "28":
        kind = DbErrorKind.permission
    elif code == "42601" or (cls == "42" and code != "42809"):
        kind = DbErrorKind.syntax
    elif cls == "22":
        kind = DbErrorKind.type_mismatch
    elif cls == "25":
        kind = DbErrorKind.transaction
    elif code == "40001" or code == "40P01":
        kind = DbErrorKind.deadlock
    elif code == "55P03" or code == "57014":
        kind = DbErrorKind.timeout
    elif code == "28P01" or code == "28000":
        kind = DbErrorKind.permission
    return DbError(
        kind,
        redact_secrets(String(err)),
        sql=sql.copy(),
        native_code=code,
    )


def _to_postgres_params(params: Params) -> PostgresParams:
    """Convierte los parámetros portables al constructor de ``postgres``."""
    var out = PostgresParams()
    for i in range(len(params)):
        match params._values[i]:
            case .null():
                out = out^.null()
            case .integer(v):
                # OID 0 (texto no tipado): el servidor infiere el tipo del
                # contexto, p. ej. BOOLEAN acepta "1"/"0" y BIGINT "5".
                out = out^.text(String(v))
            case .real(v):
                out = out^.float64(v)
            case .text(v):
                out = out^.text(v.copy())
            case .blob(v):
                out = out^.bytea(Span(unsafe_ptr=v.unsafe_ptr(), length=len(v)))
    return out^


def _convert_result(res: PostgresResult) raises DbError -> Result:
    """Materializa un ``postgres.Result`` como ``dbbridge.Result``."""
    var nrows = res.num_rows()
    var ncols = res.num_cols()
    var names = List[String]()
    for c in range(ncols):
        try:
            names.append(res.column_name(c))
        except e:
            raise _map_postgres_error(e)
    var rows_values = List[List[Value]]()
    rows_values.reserve(nrows)
    for r in range(nrows):
        try:
            # Vista prestada zero-copy sobre el PGresult (T-209): evita
            # construir una instantánea Row (y sus List[String]/List[Bool]
            # intermedias) por fila.
            var row = res.view(r)
            var vals = List[Value]()
            vals.reserve(ncols)
            for c in range(ncols):
                if row.is_null(c):
                    vals.append(Value.null())
                else:
                    var oid = row.column_oid(c)
                    if oid == OID_INT2 or oid == OID_INT4 or oid == OID_INT8:
                        vals.append(Value.integer(row.int64(c)))
                    elif oid == OID_BOOL:
                        vals.append(
                            Value.integer(Int64(1) if row.bool(c) else Int64(0))
                        )
                    elif oid == OID_FLOAT4 or oid == OID_FLOAT8:
                        vals.append(Value.real(row.float64(c)))
                    elif oid == OID_BYTEA:
                        vals.append(Value.blob(row.bytea(c)))
                    else:
                        vals.append(Value.text(row.text(c)))
            rows_values.append(vals^)
        except e:
            raise _map_postgres_error(e)
    var affected: Int64
    try:
        affected = Int64(res.affected_rows())
    except e:
        raise _map_postgres_error(e)
    return make_result(names^, rows_values^, affected, -1)


def _open_connection(
    config: EngineConfig,
) raises DbError -> ArcPointer[PostgresConnection]:
    """Abre una conexión PostgreSQL según ``config``."""
    try:
        if config.dsn.byte_length() > 0:
            return ArcPointer(PostgresConnection(config.dsn))
        var port = config.port if config.port > 0 else 5432
        var dbname = (
            config.database if config.database.byte_length()
            > 0 else String("postgres")
        )
        var pcfg = PostgresConfig(
            host=config.host,
            port=port,
            dbname=dbname,
            user=config.user,
            password=config.password,
            connect_timeout=config.connect_timeout,
        )
        return ArcPointer(PostgresConnection(pcfg))
    except e:
        raise _map_postgres_error(e)


def _execute(
    conn: ArcPointer[PostgresConnection], sql: StringSpan, params: Params
) raises DbError -> Tuple[Int64, Optional[Int64]]:
    """Ejecuta una sentencia y devuelve ``(afectadas, None)``."""
    var sql_text = translate_placeholders(Backend.postgres, sql)
    try:
        var affected = conn[].execute(sql_text, _to_postgres_params(params))
        return (Int64(affected), None)
    except e:
        raise _map_postgres_error(e, sql_text)


def _query(
    conn: ArcPointer[PostgresConnection], sql: StringSpan, params: Params
) raises DbError -> Result:
    """Ejecuta una consulta y devuelve el resultado portable."""
    var sql_text = translate_placeholders(Backend.postgres, sql)
    var res: PostgresResult
    try:
        res = conn[].query(sql_text, _to_postgres_params(params))
    except e:
        raise _map_postgres_error(e, sql_text)
    return _convert_result(res)


def _begin(
    conn: ArcPointer[PostgresConnection], level: IsolationLevel
) raises DbError -> ArcPointer[PostgresTransaction]:
    """Inicia una transacción y fija su nivel de aislamiento."""
    try:
        var tx = conn[].begin()
        _ = tx.execute("SET TRANSACTION ISOLATION LEVEL " + String(level.sql()))
        return ArcPointer(tx^)
    except e:
        raise _map_postgres_error(e)


def _tx_execute(
    tx: ArcPointer[PostgresTransaction], sql: StringSpan, params: Params
) raises DbError -> Tuple[Int64, Optional[Int64]]:
    """Ejecuta una sentencia dentro de la transacción."""
    var sql_text = translate_placeholders(Backend.postgres, sql)
    try:
        var affected = tx[].execute(sql_text, _to_postgres_params(params))
        return (Int64(affected), None)
    except e:
        raise _map_postgres_error(e, sql_text)


def _tx_query(
    tx: ArcPointer[PostgresTransaction], sql: StringSpan, params: Params
) raises DbError -> Result:
    """Ejecuta una consulta dentro de la transacción."""
    var sql_text = translate_placeholders(Backend.postgres, sql)
    var res: PostgresResult
    try:
        res = tx[].query(sql_text, _to_postgres_params(params))
    except e:
        raise _map_postgres_error(e, sql_text)
    return _convert_result(res)


def _tx_commit(tx: ArcPointer[PostgresTransaction]) raises DbError:
    """Confirma la transacción."""
    try:
        tx[].commit()
    except e:
        raise _map_postgres_error(e)


def _tx_rollback(tx: ArcPointer[PostgresTransaction]) raises DbError:
    """Revierte la transacción."""
    try:
        tx[].rollback()
    except e:
        raise _map_postgres_error(e)


def _tx_savepoint(
    tx: ArcPointer[PostgresTransaction], name: StringSpan
) raises DbError:
    """Crea un savepoint."""
    try:
        tx[].savepoint(String(name))
    except e:
        raise _map_postgres_error(e)


def _tx_rollback_to(
    tx: ArcPointer[PostgresTransaction], name: StringSpan
) raises DbError:
    """Revierte hasta el savepoint ``name``."""
    try:
        tx[].rollback_to(String(name))
    except e:
        raise _map_postgres_error(e)


def _tx_release(
    tx: ArcPointer[PostgresTransaction], name: StringSpan
) raises DbError:
    """Libera el savepoint ``name``."""
    try:
        tx[].release(String(name))
    except e:
        raise _map_postgres_error(e)


def _tx_is_active(tx: ArcPointer[PostgresTransaction]) -> Bool:
    """Indica si la transacción sigue activa."""
    return tx[].is_open()
