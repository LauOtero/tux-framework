"""Adaptador MariaDB/MySQL de DBBridge sobre el paquete ``mariadb``.

Traduce parámetros y resultados al modelo portable y clasifica los errores
combinando SQLSTATE y errno nativos.
"""

from std.memory import ArcPointer

from tux_framework_db.mariadb import (
    Connection as MariaConnection,
    ConnectionConfig as MariaConfig,
    MysqlError,
    Params as MariaParams,
    Result as MariaResult,
    Transaction as MariaTransaction,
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


def _sqlstate_class(ss: String) -> String:
    """Devuelve los dos primeros caracteres de un SQLSTATE."""
    if ss.byte_length() < 2:
        return String("")
    var b = ss.as_bytes()
    return String(StringSpan(unsafe_from_utf8=Span(b)[0:2]))


def _map_mariadb_error(err: MysqlError, sql: String = "") -> DbError:
    """Clasifica un ``MysqlError`` en ``DbError`` portable."""
    var ss = err.sqlstate
    var cls = _sqlstate_class(ss)
    var errno = Int(err.errno)
    var kind = DbErrorKind.unknown
    if (
        cls == "08"
        or errno == 2002
        or errno == 2003
        or errno == 2006
        or (errno == 2013)
    ):
        kind = DbErrorKind.connection
    elif cls == "23" or errno == 1062:
        kind = DbErrorKind.constraint
    elif errno == 1146 or errno == 1054 or errno == 1049:
        kind = DbErrorKind.not_found
    elif cls == "28" or errno == 1045:
        kind = DbErrorKind.permission
    elif cls == "07" or errno == 2031:
        kind = DbErrorKind.invalid_parameter
    elif ss == "42601" or cls == "42" or errno == 1064 or errno == 1149:
        kind = DbErrorKind.syntax
    elif cls == "22":
        kind = DbErrorKind.type_mismatch
    elif cls == "25":
        kind = DbErrorKind.transaction
    elif ss == "40001" or errno == 1213:
        kind = DbErrorKind.deadlock
    elif errno == 1205:
        kind = DbErrorKind.timeout
    return DbError(
        kind,
        redact_secrets(err.format()),
        sql=sql.copy(),
        native_code=ss,
    )


def _to_mariadb_params(params: Params) -> MariaParams:
    """Convierte los parámetros portables al constructor de ``mariadb``."""
    var out = MariaParams()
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


def _convert_result(res: MariaResult) raises DbError -> Result:
    """Materializa un ``mariadb.Result`` como ``dbbridge.Result``."""
    var ncols = res.column_count()
    var names = List[String]()
    for c in range(ncols):
        try:
            names.append(res.column_name(c))
        except e:
            raise _map_mariadb_error(e)
    var rows_values = List[List[Value]]()
    rows_values.reserve(res.row_count())
    for r in range(res.row_count()):
        try:
            var row = res.row(r)
            var vals = List[Value]()
            vals.reserve(ncols)
            for c in range(ncols):
                match row._values[].values[c]:
                    case .null():
                        vals.append(Value.null())
                    case .integer(x):
                        vals.append(Value.integer(x))
                    case .real(x):
                        vals.append(Value.real(x))
                    case .text(x):
                        vals.append(Value.text(x.copy()))
                    case .blob(x):
                        vals.append(Value.blob(x.copy()))
            rows_values.append(vals^)
        except e:
            raise _map_mariadb_error(e)
    return make_result(
        names^,
        rows_values^,
        res.rows_affected(),
        res.last_insert_id(),
    )


def _open_connection(
    config: EngineConfig,
) raises DbError -> ArcPointer[MariaConnection]:
    """Abre una conexión MariaDB/MySQL según ``config``."""
    try:
        if config.dsn.byte_length() > 0:
            return ArcPointer(MariaConnection(config.dsn))
        var port = config.port if config.port > 0 else 3306
        var mcfg = MariaConfig(
            host=config.host,
            port=UInt16(port),
            user=config.user,
            password=config.password,
            database=config.database,
            unix_socket=config.unix_socket,
            connect_timeout=UInt32(config.connect_timeout),
            read_timeout=UInt32(config.read_timeout),
            write_timeout=UInt32(config.write_timeout),
        )
        return ArcPointer(MariaConnection(mcfg))
    except e:
        raise _map_mariadb_error(e)


def _execute(
    conn: ArcPointer[MariaConnection], sql: StringSpan, params: Params
) raises DbError -> Tuple[Int64, Optional[Int64]]:
    """Ejecuta una sentencia y devuelve ``(afectadas, insert_id)``."""
    var sql_text = translate_placeholders(Backend.mysql, sql)
    var affected: Int64
    try:
        affected = conn[].execute(
            StringSpan(sql_text), _to_mariadb_params(params)
        )
    except e:
        raise _map_mariadb_error(e, sql_text)
    return (affected, Optional(conn[].last_insert_id()))


def _query(
    conn: ArcPointer[MariaConnection], sql: StringSpan, params: Params
) raises DbError -> Result:
    """Ejecuta una consulta y devuelve el resultado portable."""
    var sql_text = translate_placeholders(Backend.mysql, sql)
    var res: MariaResult
    try:
        res = conn[].query(StringSpan(sql_text), _to_mariadb_params(params))
    except e:
        raise _map_mariadb_error(e, sql_text)
    return _convert_result(res)


def _begin(
    conn: ArcPointer[MariaConnection], level: IsolationLevel
) raises DbError -> ArcPointer[MariaTransaction]:
    """Inicia una transacción con el nivel de aislamiento solicitado."""
    try:
        return ArcPointer(conn[].begin_with_isolation(StringSpan(level.sql())))
    except e:
        raise _map_mariadb_error(e)


def _tx_execute(
    tx: ArcPointer[MariaTransaction], sql: StringSpan, params: Params
) raises DbError -> Tuple[Int64, Optional[Int64]]:
    """Ejecuta una sentencia dentro de la transacción."""
    var sql_text = translate_placeholders(Backend.mysql, sql)
    try:
        var affected = tx[].execute(
            StringSpan(sql_text), _to_mariadb_params(params)
        )
        return (affected, None)
    except e:
        raise _map_mariadb_error(e, sql_text)


def _tx_query(
    tx: ArcPointer[MariaTransaction], sql: StringSpan, params: Params
) raises DbError -> Result:
    """Ejecuta una consulta dentro de la transacción."""
    var sql_text = translate_placeholders(Backend.mysql, sql)
    var res: MariaResult
    try:
        res = tx[].query(StringSpan(sql_text), _to_mariadb_params(params))
    except e:
        raise _map_mariadb_error(e, sql_text)
    return _convert_result(res)


def _tx_commit(tx: ArcPointer[MariaTransaction]) raises DbError:
    """Confirma la transacción."""
    try:
        tx[].commit()
    except e:
        raise _map_mariadb_error(e)


def _tx_rollback(tx: ArcPointer[MariaTransaction]) raises DbError:
    """Revierte la transacción."""
    try:
        tx[].rollback()
    except e:
        raise _map_mariadb_error(e)


def _tx_savepoint(
    tx: ArcPointer[MariaTransaction], name: StringSpan
) raises DbError:
    """Crea un savepoint."""
    try:
        tx[].savepoint(name)
    except e:
        raise _map_mariadb_error(e)


def _tx_rollback_to(
    tx: ArcPointer[MariaTransaction], name: StringSpan
) raises DbError:
    """Revierte hasta el savepoint ``name``."""
    try:
        tx[].rollback_to(name)
    except e:
        raise _map_mariadb_error(e)


def _tx_release(
    tx: ArcPointer[MariaTransaction], name: StringSpan
) raises DbError:
    """Libera el savepoint ``name``."""
    try:
        tx[].release(name)
    except e:
        raise _map_mariadb_error(e)


def _tx_is_active(tx: ArcPointer[MariaTransaction]) -> Bool:
    """Indica si la transacción sigue activa."""
    return tx[].is_active()
