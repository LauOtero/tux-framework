"""Internals de ejecución del cliente MariaDB: celda compartida y sentencias.

``_ConnCell`` es dueña del ``MYSQL*`` y la comparten ``Connection`` y
``Transaction`` mediante ``ArcPointer``. ``_run`` prepara una sentencia en el
servidor, enlaza los parámetros con ``mysql_stmt_bind_param`` (protocolo
binario) y materializa las filas como ``Value`` tipados.
"""

from std.memory import ArcPointer

from ._ffi import (
    FieldInfo,
    MYSQL_OPT_CONNECT_TIMEOUT,
    MYSQL_OPT_READ_TIMEOUT,
    MYSQL_OPT_WRITE_TIMEOUT,
    MYSQL_TYPE_BLOB,
    MYSQL_TYPE_DOUBLE,
    MYSQL_TYPE_FLOAT,
    MYSQL_TYPE_INT24,
    MYSQL_TYPE_LONG,
    MYSQL_TYPE_LONGLONG,
    MYSQL_TYPE_LONG_BLOB,
    MYSQL_TYPE_MEDIUM_BLOB,
    MYSQL_TYPE_NULL,
    MYSQL_TYPE_SHORT,
    MYSQL_TYPE_STRING,
    MYSQL_TYPE_TINY,
    MYSQL_TYPE_TINY_BLOB,
    MYSQL_TYPE_VAR_STRING,
    MYSQL_TYPE_YEAR,
    MysqlBind,
    mariadb_ffi,
)
from ..types.config import ConnectionConfig
from ..types.errors import MysqlError
from ..query.params import Param, Params
from ..query.result import (
    Result,
    Row,
    Value,
    _Names,
    _bytes_to_string,
    _copy_bytes_from,
    _parse_float64,
    _parse_int64_opt,
    _string_to_bytes,
)


comptime MYSQL_NO_DATA_LAST = 100
"""Código de retorno de ``mysql_stmt_fetch`` al agotar las filas."""


@fieldwise_init
struct _CachedMariaStmt(Movable):
    """Statement preparado de MariaDB cacheado por conexión (T-208)."""

    var sql: String
    """SQL exacto que actúa como clave."""
    var stmt: Int
    """Handle ``MYSQL_STMT*`` vivo en la sesión."""


comptime MARIA_STMT_CACHE_MAX: Int = 16
"""Tamaño máximo de la caché de ``MYSQL_STMT`` por conexión."""


struct _ConnCell(Movable):
    """Handle ``MYSQL*`` y estado compartido de una conexión."""

    var ptr: Int
    var last_error: Optional[MysqlError]
    var last_insert_id: Int64
    var stmt_cache: List[_CachedMariaStmt]
    var cache_hits: Int
    var cache_misses: Int

    def __init__(out self, ptr: Int):
        """Envuelve un ``MYSQL*`` abierto.

        Args:
            ptr: Dirección del handle nativo (``0`` si ya está cerrado).
        """
        self.ptr = ptr
        self.last_error = None
        self.last_insert_id = 0
        self.stmt_cache = List[_CachedMariaStmt]()
        self.cache_hits = 0
        self.cache_misses = 0

    def __deinit__(deinit self):
        """Cierra los statements cacheados y el handle nativo si sigue vivo."""
        if self.ptr != 0:
            try:
                ref ffi = mariadb_ffi()
                for i in range(len(self.stmt_cache)):
                    ffi.stmt_close(self.stmt_cache[i].stmt)
            except:
                pass
            try:
                ref ffi2 = mariadb_ffi()
                ffi2.close(self.ptr)
            except:
                pass


def connect_config(config: ConnectionConfig) raises MysqlError -> _ConnCell:
    """Abre una conexión nativa con la configuración dada.

    Args:
        config: Parámetros de conexión.

    Returns:
        Celda que posee el ``MYSQL*`` abierto.

    Raises:
        MysqlError: Si ``mysql_init`` o ``mysql_real_connect`` fallan.
    """
    ref ffi = mariadb_ffi()
    var handle = ffi.init()
    if handle == 0:
        raise MysqlError(
            errno=UInt32(2002),
            sqlstate=String("08001"),
            message="mariadb: mysql_init devolvió NULL",
        )
    _ = ffi.set_character_set(handle, config.charset)
    if config.connect_timeout > 0:
        _ = ffi.set_timeout(
            handle,
            Int32(MYSQL_OPT_CONNECT_TIMEOUT),
            config.connect_timeout,
        )
    if config.read_timeout > 0:
        _ = ffi.set_timeout(
            handle, Int32(MYSQL_OPT_READ_TIMEOUT), config.read_timeout
        )
    if config.write_timeout > 0:
        _ = ffi.set_timeout(
            handle, Int32(MYSQL_OPT_WRITE_TIMEOUT), config.write_timeout
        )
    var connected = ffi.real_connect(
        handle,
        config.host,
        config.user,
        config.password,
        config.database,
        UInt32(config.port),
        config.unix_socket,
    )
    if connected == 0:
        var errno = ffi.errno_of(handle)
        var msg = ffi.error_message(handle)
        ffi.close(handle)
        raise MysqlError(
            errno=errno,
            sqlstate=String("08001"),
            message=msg,
        )
    return _ConnCell(handle)


def _record_and_raise(
    cell: ArcPointer[_ConnCell], var err: MysqlError
) raises MysqlError:
    """Registra ``err`` como último error de la conexión y lo lanza."""
    cell[].last_error = Optional(err.copy())
    raise err^


def _check_conn(cell: ArcPointer[_ConnCell], sql: String) raises MysqlError:
    """Valida que la conexión siga abierta."""
    if cell[].ptr == 0:
        _record_and_raise(
            cell,
            MysqlError(
                errno=UInt32(2006),
                sqlstate=String("08006"),
                message="mariadb: la conexión está cerrada",
                sql=sql,
            ),
        )


def exec_text(cell: ArcPointer[_ConnCell], sql: StringSpan) raises MysqlError:
    """Ejecuta SQL sin resultado por el protocolo de texto (control de tx).

    Args:
        cell: Celda de la conexión.
        sql: Sentencia como ``START TRANSACTION``, ``COMMIT``, etc.

    Raises:
        MysqlError: Si la conexión está cerrada o el servidor rechaza el SQL.
    """
    var text = String(sql)
    _check_conn(cell, text)
    ref ffi = mariadb_ffi()
    var rc = ffi.real_query(cell[].ptr, text)
    if rc != 0:
        var ss = ffi.sqlstate_of_conn(cell[].ptr)
        if ss.byte_length() != 5 or ss == "00000":
            ss = String("HY000")
        _record_and_raise(
            cell,
            MysqlError(
                errno=ffi.errno_of(cell[].ptr),
                sqlstate=ss,
                message=ffi.error_message(cell[].ptr),
                sql=text,
            ),
        )


def _copy_bytes(buf: List[UInt8], length: Int) raises MysqlError -> List[UInt8]:
    """Copia ``length`` bytes del buffer a una lista propia."""
    if length < 0 or length > len(buf):
        raise MysqlError(
            sqlstate=String("HY000"),
            message="mariadb: longitud de celda inválida",
        )
    return _copy_bytes_from(buf.unsafe_ptr(), length)


def _decode_value(
    info: FieldInfo, buf: List[UInt8], length: Int
) raises MysqlError -> Value:
    """Convierte bytes de una celda al ``Value`` tipado según el campo."""
    var t = info.type
    if (
        t == MYSQL_TYPE_TINY
        or t == MYSQL_TYPE_SHORT
        or t == MYSQL_TYPE_LONG
        or t == MYSQL_TYPE_LONGLONG
        or t == MYSQL_TYPE_INT24
        or t == MYSQL_TYPE_YEAR
    ):
        var s = _bytes_to_string(buf, length)
        if case .some(v) = _parse_int64_opt(s):
            return Value.integer(v)
        raise MysqlError(
            errno=UInt32(1366),
            sqlstate=String("22018"),
            message="mariadb: entero inválido en resultado: '" + s + "'",
        )
    if t == MYSQL_TYPE_FLOAT or t == MYSQL_TYPE_DOUBLE:
        var s = _bytes_to_string(buf, length)
        return Value.real(_parse_float64(s))
    if (
        t == MYSQL_TYPE_BLOB
        or t == MYSQL_TYPE_TINY_BLOB
        or t == MYSQL_TYPE_MEDIUM_BLOB
        or t == MYSQL_TYPE_LONG_BLOB
        or t == MYSQL_TYPE_VAR_STRING
        or t == MYSQL_TYPE_STRING
    ) and info.charsetnr == UInt32(63):
        return Value.blob(_copy_bytes(buf, length))
    return Value.text(_bytes_to_string(buf, length))


@inline(.always)
def _kw_at_ci(b: Span[UInt8, _], pos: Int, kw: StringSpan) -> Bool:
    """True si ``b[pos:]`` empieza por ``kw`` (ASCII sin mayúsculas) en límite
    de palabra."""
    var k = kw.as_bytes()
    var n = len(b)
    var m = len(k)
    if pos + m > n:
        return False
    for i in range(m):
        var c = b[pos + i]
        if c >= UInt8(65) and c <= UInt8(90):
            c += UInt8(32)
        if c != k[i]:
            return False
    if pos + m < n:
        var nxt = b[pos + m]
        if (
            (nxt >= UInt8(48) and nxt <= UInt8(57))
            or (nxt >= UInt8(65) and nxt <= UInt8(90))
            or (nxt >= UInt8(97) and nxt <= UInt8(122))
            or nxt == UInt8(95)
        ):
            return False
    return True


def _sql_invalidates_cache(sql: String) -> Bool:
    """DDL/introspección que invalidan ``MYSQL_STMT`` en el servidor."""
    var b = sql.as_bytes()
    var i = 0
    var n = len(b)
    while i < n and (
        b[i] == UInt8(32)
        or b[i] == UInt8(9)
        or b[i] == UInt8(10)
        or b[i] == UInt8(13)
    ):
        i += 1
    return (
        _kw_at_ci(b, i, "create")
        or _kw_at_ci(b, i, "drop")
        or _kw_at_ci(b, i, "alter")
        or _kw_at_ci(b, i, "truncate")
        or _kw_at_ci(b, i, "rename")
        or _kw_at_ci(b, i, "discard")
        or _kw_at_ci(b, i, "deallocate")
        or _kw_at_ci(b, i, "grant")
        or _kw_at_ci(b, i, "revoke")
    )


def _clear_stmt_cache(cell: ArcPointer[_ConnCell]):
    """Cierra y vacía la caché local de ``MYSQL_STMT``."""
    try:
        ref ffi = mariadb_ffi()
        for i in range(len(cell[].stmt_cache)):
            ffi.stmt_close(cell[].stmt_cache[i].stmt)
    except:
        pass
    cell[].stmt_cache.clear()


def _find_stmt(cell: ArcPointer[_ConnCell], sql: String) -> Int:
    """Índice del statement cacheado para ``sql`` o ``-1``."""
    for i in range(len(cell[].stmt_cache)):
        if cell[].stmt_cache[i].sql == sql:
            return i
    return -1


def _evict_stmt(cell: ArcPointer[_ConnCell], idx: Int):
    """Cierra y elimina la entrada ``idx`` de la caché."""
    var entry = cell[].stmt_cache.pop(idx)
    try:
        ref ffi = mariadb_ffi()
        ffi.stmt_close(entry.stmt)
    except:
        pass


def _prepare_cached(
    cell: ArcPointer[_ConnCell],
    conn_ptr: Int,
    sql: String,
    params: Params,
) raises MysqlError -> Int:
    """Prepara ``sql``, valida el número de parámetros y lo cachea."""
    ref ffi = mariadb_ffi()
    var stmt = ffi.stmt_init(conn_ptr)
    if stmt == 0:
        raise MysqlError(
            errno=ffi.errno_of(conn_ptr),
            sqlstate=ffi.sqlstate_of_conn(conn_ptr),
            message=ffi.error_message(conn_ptr),
            sql=sql,
        )
    var rc = ffi.stmt_prepare(stmt, sql)
    if rc != 0:
        var err = MysqlError(
            errno=ffi.stmt_errno(stmt),
            sqlstate=ffi.stmt_sqlstate(stmt),
            message=ffi.stmt_error(stmt),
            sql=sql,
        )
        if err.sqlstate.byte_length() != 5:
            err.sqlstate = String("HY000")
        ffi.stmt_close(stmt)
        raise err^
    var param_count = Int(ffi.stmt_param_count(stmt))
    var got = len(params)
    if param_count != got:
        ffi.stmt_close(stmt)
        raise MysqlError(
            sqlstate=String("07001"),
            message="mariadb: la sentencia espera "
            + String(param_count)
            + " parámetro(s), se recibieron "
            + String(got),
            sql=sql,
        )
    if len(cell[].stmt_cache) >= MARIA_STMT_CACHE_MAX:
        var old = cell[].stmt_cache.pop(0)
        ffi.stmt_close(old.stmt)
    cell[].stmt_cache.append(_CachedMariaStmt(sql.copy(), stmt))
    cell[].cache_misses += 1
    return stmt


def run(
    cell: ArcPointer[_ConnCell],
    sql: String,
    params: Params,
    fetch_rows: Bool,
) raises MysqlError -> Result:
    """Ejecuta ``sql`` en el servidor con ``params`` enlazados.

    Reutiliza un ``MYSQL_STMT`` cacheado por conexión (clave: SQL exacto,
    máximo ``MARIA_STMT_CACHE_MAX``). Ante ``ER_NEED_REPREPARE``/``ER_UNKNOWN_
    STMT_HANDLER`` retira el statement y reintenta una vez; cualquier error de
    ejecución invalida la entrada para no reutilizar un estado sucio.

    Args:
        cell: Celda de la conexión.
        sql: Sentencia SQL con marcadores ``?``.
        params: Parámetros posicionales.
        fetch_rows: Si ``True`` materializa las filas del resultado.

    Returns:
        ``Result`` con filas (si aplica), filas afectadas e insert id.

    Raises:
        MysqlError: Cualquier error de preparación, enlace o ejecución.
    """
    _check_conn(cell, sql)
    var invalidates = _sql_invalidates_cache(sql)
    if invalidates:
        _clear_stmt_cache(cell)
    var attempt = 0
    while True:
        attempt += 1
        try:
            var idx = _find_stmt(cell, sql)
            var stmt: Int
            if idx >= 0:
                stmt = cell[].stmt_cache[idx].stmt
                cell[].cache_hits += 1
            else:
                stmt = _prepare_cached(cell, cell[].ptr, sql, params)
            try:
                var res = _exec_bound(stmt, sql, params, fetch_rows)
                cell[].last_insert_id = res.last_insert_id()
                if invalidates:
                    _clear_stmt_cache(cell)
                return res^
            except e:
                var idx_now = _find_stmt(cell, sql)
                if idx_now >= 0:
                    _evict_stmt(cell, idx_now)
                if attempt == 1 and (e.errno == 1615 or e.errno == 1243):
                    continue
                raise e.copy()
        except e:
            cell[].last_error = Optional(e.copy())
            raise e.copy()


def _exec_bound(
    stmt: Int, sql: String, params: Params, fetch_rows: Bool
) raises MysqlError -> Result:
    """Enlaza parámetros y ejecuta un ``MYSQL_STMT`` ya preparado."""
    ref ffi = mariadb_ffi()
    var got = len(params)

    # Buffers de parámetros (viven hasta después de stmt_execute).
    var bufs = List[List[UInt8]]()
    var int_bufs = List[Int64](length=got, fill=Int64(0))
    var double_bufs = List[Float64](length=got, fill=Float64(0.0))
    var buffers = List[Int](length=got, fill=0)
    var buf_lengths = List[UInt64](length=got, fill=UInt64(0))
    var lens = List[UInt64](length=got, fill=UInt64(0))
    var nulls = List[Int8](length=got, fill=Int8(0))
    var binds = List[MysqlBind]()
    var bind_types = List[Int32](length=got, fill=Int32(0))
    for i in range(got):
        match params._values[i]:
            case .null():
                bufs.append(List[UInt8]())
                nulls[i] = 1
                lens[i] = 0
                bind_types[i] = Int32(MYSQL_TYPE_NULL)
            case .int_value(v):
                # Enteros nativos (protocolo binario): sin conversión a texto.
                int_bufs[i] = v
                bind_types[i] = Int32(MYSQL_TYPE_LONGLONG)
            case .float_value(v):
                double_bufs[i] = v
                bind_types[i] = Int32(MYSQL_TYPE_DOUBLE)
            case .text_value(v):
                var b = _string_to_bytes(v)
                buffers[i] = Int(b.unsafe_ptr())
                buf_lengths[i] = UInt64(len(b))
                lens[i] = UInt64(len(b))
                bufs.append(b^)
                bind_types[i] = Int32(MYSQL_TYPE_STRING)
            case .blob_value(v):
                # El blob vive en ``params`` durante toda la ejecución: se
                # enlaza su dirección sin copiar.
                buffers[i] = Int(v.unsafe_ptr())
                buf_lengths[i] = UInt64(len(v))
                lens[i] = UInt64(len(v))
                bind_types[i] = Int32(MYSQL_TYPE_BLOB)
            case .bool_value(v):
                int_bufs[i] = Int64(1) if v else Int64(0)
                bind_types[i] = Int32(MYSQL_TYPE_LONGLONG)

    for i in range(got):
        var bind = MysqlBind()
        if bind_types[i] == Int32(MYSQL_TYPE_LONGLONG):
            bind.buffer = Int(int_bufs.unsafe_ptr().unsafe_offset(i))
            bind.buffer_length = UInt64(8)
        elif bind_types[i] == Int32(MYSQL_TYPE_DOUBLE):
            bind.buffer = Int(double_bufs.unsafe_ptr().unsafe_offset(i))
            bind.buffer_length = UInt64(8)
        else:
            bind.buffer = buffers[i]
            bind.buffer_length = buf_lengths[i]
        bind.length = Int(lens.unsafe_ptr().unsafe_offset(i))
        bind.is_null = Int(nulls.unsafe_ptr().unsafe_offset(i))
        bind.buffer_type = bind_types[i]
        binds.append(bind^)

    if got > 0:
        if not ffi.stmt_bind_param(stmt, Int(binds.unsafe_ptr())):
            var err = MysqlError(
                errno=ffi.stmt_errno(stmt),
                sqlstate=ffi.stmt_sqlstate(stmt),
                message=ffi.stmt_error(stmt),
                sql=sql,
            )
            raise err^

    var rc = ffi.stmt_execute(stmt)
    _ = bufs^
    _ = int_bufs^
    _ = double_bufs^
    _ = buffers^
    _ = buf_lengths^
    _ = lens^
    _ = nulls^
    _ = bind_types^
    _ = binds^
    if rc != 0:
        var err = MysqlError(
            errno=ffi.stmt_errno(stmt),
            sqlstate=ffi.stmt_sqlstate(stmt),
            message=ffi.stmt_error(stmt),
            sql=sql,
        )
        if err.sqlstate.byte_length() != 5:
            err.sqlstate = String("HY000")
        raise err^

    var field_count = Int(ffi.stmt_field_count(stmt))
    if field_count == 0 or not fetch_rows:
        var affected = Int64(ffi.stmt_affected_rows(stmt))
        var insert_id = Int64(ffi.stmt_insert_id(stmt))
        return Result(List[Row](), List[String](), affected, insert_id)

    var meta = ffi.stmt_result_metadata(stmt)
    if meta == 0:
        var affected = Int64(ffi.stmt_affected_rows(stmt))
        var insert_id = Int64(ffi.stmt_insert_id(stmt))
        return Result(List[Row](), List[String](), affected, insert_id)

    _ = ffi.stmt_update_max_length(stmt)
    var store_rc = ffi.stmt_store_result(stmt)
    if store_rc != 0:
        var err = MysqlError(
            errno=ffi.stmt_errno(stmt),
            sqlstate=ffi.stmt_sqlstate(stmt),
            message=ffi.stmt_error(stmt),
            sql=sql,
        )
        ffi.free_result(meta)
        raise err^

    var ncols = Int(ffi.num_fields(meta))
    var names = List[String]()
    var infos = List[FieldInfo]()
    var out_bufs = List[List[UInt8]]()
    for i in range(ncols):
        var info = ffi.field_info(meta, UInt32(i))
        names.append(info.name.copy())
        var cap = Int(info.max_length) + 1
        if cap < 2:
            cap = 2
        out_bufs.append(List[UInt8](length=cap, fill=0))
        infos.append(info.copy())

    var out_lens = List[UInt64](length=ncols, fill=UInt64(0))
    var out_nulls = List[Int8](length=ncols, fill=Int8(0))
    var out_errors = List[Int8](length=ncols, fill=Int8(0))
    var out_binds = List[MysqlBind]()
    for i in range(ncols):
        var bind = MysqlBind()
        bind.buffer = Int(out_bufs[i].unsafe_ptr())
        bind.buffer_length = UInt64(len(out_bufs[i]))
        bind.length = Int(out_lens.unsafe_ptr().unsafe_offset(i))
        bind.is_null = Int(out_nulls.unsafe_ptr().unsafe_offset(i))
        bind.error = Int(out_errors.unsafe_ptr().unsafe_offset(i))
        bind.buffer_type = MYSQL_TYPE_STRING
        out_binds.append(bind^)

    if not ffi.stmt_bind_result(stmt, Int(out_binds.unsafe_ptr())):
        var err = MysqlError(
            errno=ffi.stmt_errno(stmt),
            sqlstate=ffi.stmt_sqlstate(stmt),
            message=ffi.stmt_error(stmt),
            sql=sql,
        )
        ffi.free_result(meta)
        raise err^

    var rows = List[Row]()
    var shared_names = ArcPointer(_Names(names.copy()))
    while True:
        var frc = ffi.stmt_fetch(stmt)
        if frc == 0 or frc == 101:
            if frc == 101:
                # MYSQL_DATA_TRUNCATED: rechazar en lugar de devolver datos
                # recortados silenciosamente (buffer incapaz para la celda).
                for i in range(ncols):
                    if out_nulls[i] == 0 and Int(out_lens[i]) >= len(
                        out_bufs[i]
                    ):
                        var err = MysqlError(
                            errno=UInt32(1406),
                            sqlstate=String("22001"),
                            message=(
                                "mariadb: dato truncado en la columna "
                                + String(i)
                                + " (longitud="
                                + String(out_lens[i])
                                + ", buffer="
                                + String(len(out_bufs[i]))
                                + ")"
                            ),
                            sql=sql,
                        )
                        _ = out_bufs^
                        _ = out_lens^
                        _ = out_nulls^
                        _ = out_errors^
                        _ = out_binds^
                        ffi.free_result(meta)
                        ffi.stmt_free_result(stmt)
                        raise err^
            var values = List[Value]()
            for i in range(ncols):
                if out_nulls[i] != 0:
                    values.append(Value.null())
                else:
                    var ln = Int(out_lens[i])
                    values.append(_decode_value(infos[i], out_bufs[i], ln))
            rows.append(Row(values^, shared_names))
        elif frc == MYSQL_NO_DATA_LAST:
            break
        else:
            var err = MysqlError(
                errno=ffi.stmt_errno(stmt),
                sqlstate=ffi.stmt_sqlstate(stmt),
                message=ffi.stmt_error(stmt),
                sql=sql,
            )
            _ = out_bufs^
            _ = out_lens^
            _ = out_nulls^
            _ = out_errors^
            _ = out_binds^
            ffi.free_result(meta)
            ffi.stmt_free_result(stmt)
            raise err^

    var affected = Int64(ffi.stmt_affected_rows(stmt))
    var insert_id = Int64(ffi.stmt_insert_id(stmt))
    _ = out_bufs^
    _ = out_lens^
    _ = out_nulls^
    _ = out_errors^
    _ = out_binds^
    ffi.free_result(meta)
    ffi.stmt_free_result(stmt)
    return Result(rows^, names^, affected, insert_id)
