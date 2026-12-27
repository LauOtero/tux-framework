"""Conexion SQLite: apertura, PRAGMAs, consultas, sentencias y transacciones."""

from std.ffi import c_int
from std.memory import ArcPointer

from tux_framework.sys.datapath import simd_hash

from ..core.ffi import (
    _open_v2,
    _close_v2,
    _errmsg,
    _errstr,
    _extended_errcode,
    _extended_result_codes,
    _busy_timeout,
    _is_autocommit,
    _total_changes,
    _last_insert_rowid,
    _interrupt,
    _libversion,
    _libversion_number,
)
from ..core.database import _Database
from ..types.codes import ResultCode
from ..types.config import ConnectionConfig
from ..types.errors import SqliteError
from ..query.params import Params
from ..query.result import Result
from ..query.statement import (
    Statement,
    _execute_sql,
    _execute_sql_no_params,
    _prepare_statement,
)
from .transaction import Transaction, TransactionMode


def sqlite_version() -> String:
    """Devuelve la version de ``libsqlite3`` enlazada.

    Returns:
        Cadena como ``"3.53.4"``.
    """
    return _libversion()


def sqlite_version_number() -> Int32:
    """Devuelve la version de ``libsqlite3`` enlazada como entero.

    Returns:
        Entero como ``3053004`` (mayor = mas reciente).
    """
    return Int32(_libversion_number())


def _connect(
    config: ConnectionConfig,
) raises SqliteError -> ArcPointer[_Database]:
    """Abre la base y aplica los PRAGMAs de la configuracion.

    Args:
        config: Parametros de apertura y PRAGMAs iniciales.

    Returns:
        Estado compartido de la base abierta.

    Raises:
        SqliteError: Si ``sqlite3_open_v2`` o algun PRAGMA falla.
    """
    var path = config.path.copy()
    var flags = config.open_flags()
    var (rc, maybe_db) = _open_v2(
        path.as_c_string_span(), c_int(flags.to_int())
    )
    if rc != ResultCode.ok.to_int():
        var code = ResultCode.error
        var extended = Int32(rc)
        var message = _errstr(rc)
        if case .some(handle) = maybe_db:
            var db_message = _errmsg(handle)
            if db_message.byte_length() > 0:
                message = db_message
            var ext = Int32(_extended_errcode(handle))
            if ext != ResultCode.ok.to_int():
                extended = ext
            if case .some(primary) = ResultCode.from_extended(extended):
                code = primary
            _ = _close_v2(handle)
        raise SqliteError(code, message, extended_code=extended)

    guard case .some(handle) = maybe_db else:
        raise SqliteError(ResultCode.nomem, "sqlite: open returned no handle")

    var db = ArcPointer(_Database(handle))
    if config.extended_result_codes:
        _ = _extended_result_codes(handle, c_int(1))
    if config.busy_timeout_ms >= 0:
        _ = _busy_timeout(handle, c_int(config.busy_timeout_ms))
    if config.foreign_keys:
        db[].exec_script("PRAGMA foreign_keys = ON")
    if case .some(mode) = config.journal_mode:
        db[].exec_script(String("PRAGMA journal_mode = ") + mode.sql())
    if case .some(sync) = config.synchronous:
        db[].exec_script(String("PRAGMA synchronous = ") + sync.sql())
    return db^


comptime _STMT_CACHE_MAX: Int = 16
"""Numero maximo de sentencias preparadas que cachea una conexion."""


struct _StmtCache(Movable):
    """Cache de sentencias preparadas compartida por copias de ``Connection``.

    Guarda como maximo ``_STMT_CACHE_MAX`` sentencias; una vez llena, las
    sentencias nuevas se preparan y ejecutan sin cachearse.
    """

    var sqls: List[String]
    var hashes: List[UInt32]
    var stmts: List[Statement]

    def __init__(out self):
        """Crea una cache vacia."""
        self.sqls = List[String]()
        self.hashes = List[UInt32]()
        self.stmts = List[Statement]()


struct Connection(Copyable, Movable):
    """Conexion a una base SQLite.

    Copiar ``Connection`` comparte la conexion subyacente mediante
    ``ArcPointer``; la base se cierra cuando la ultima copia se destruye o
    cuando se llama a ``close()``. ``Statement`` y ``Transaction`` comparten
    esa misma propiedad.
    """

    var _db: ArcPointer[_Database]
    var _cache: ArcPointer[_StmtCache]

    def __init__(out self, config: ConnectionConfig) raises SqliteError:
        """Abre una conexion con la configuracion indicada.

        Args:
            config: Ruta, flags y PRAGMAs iniciales.

        Raises:
            SqliteError: Si la apertura falla.
        """
        self._db = _connect(config)
        self._cache = ArcPointer(_StmtCache())

    def __init__(out self, path: StringSpan) raises SqliteError:
        """Abre una conexion a ``path`` con la configuracion por defecto.

        Args:
            path: Ruta del fichero o ``":memory:"``.

        Raises:
            SqliteError: Si la apertura falla.
        """
        self._db = _connect(ConnectionConfig(String(path)))
        self._cache = ArcPointer(_StmtCache())

    def prepare(self, sql: StringSpan) raises SqliteError -> Statement:
        """Prepara una sentencia SQL reutilizable.

        Args:
            sql: Texto SQL de una sola sentencia.

        Returns:
            Sentencia preparada que comparte esta conexion.

        Raises:
            SqliteError: Si la conexion esta cerrada o ``sql`` no compila.
        """
        return _prepare_statement(self._db, sql)

    def _run_cached(
        self, sql: StringSpan, params: Params
    ) raises SqliteError -> Result:
        """Ejecuta ``sql`` reutilizando una sentencia preparada si existe.

        Args:
            sql: Texto SQL de una sola sentencia.
            params: Valores posicionales a enlazar.

        Returns:
            Resultado materializado.

        Raises:
            SqliteError: Si la conexion esta cerrada, la preparacion falla o
                los parametros no coinciden.
        """
        self._db[].ensure_open()
        var cache = self._cache
        var h = simd_hash(sql.unsafe_ptr(), sql.byte_length())
        for i in range(len(cache[].sqls)):
            if cache[].hashes[i] == h and cache[].sqls[i] == sql:
                return cache[].stmts[i].execute(params)
        var stmt = _prepare_statement(self._db, sql)
        if len(cache[].sqls) < _STMT_CACHE_MAX:
            cache[].sqls.append(String(sql))
            cache[].hashes.append(h)
            cache[].stmts.append(stmt^)
            var idx = len(cache[].stmts) - 1
            return cache[].stmts[idx].execute(params)
        return stmt.execute(params)

    def execute(self, sql: StringSpan) raises SqliteError -> Result:
        """Ejecuta una sentencia sin parametros.

        Args:
            sql: Texto SQL de una sola sentencia.

        Returns:
            Resultado materializado (filas, cambios y ``rowid``).

        Raises:
            SqliteError: Si la conexion esta cerrada o SQL falla.
        """
        return self._run_cached(sql, Params())

    def execute(
        self, sql: StringSpan, params: Params
    ) raises SqliteError -> Result:
        """Ejecuta una sentencia con parametros posicionales.

        Args:
            sql: Texto SQL con marcadores ``?``.
            params: Valores en el orden de los marcadores.

        Returns:
            Resultado materializado (filas, cambios y ``rowid``).

        Raises:
            SqliteError: Si los parametros no coinciden o SQL falla.
        """
        return self._run_cached(sql, params)

    def query(self, sql: StringSpan) raises SqliteError -> Result:
        """Alias de ``execute(sql)`` para consultas.

        Args:
            sql: Texto SQL de una sola sentencia.

        Returns:
            Resultado materializado.

        Raises:
            SqliteError: Si la conexion esta cerrada o SQL falla.
        """
        return self.execute(sql)

    def query(
        self, sql: StringSpan, params: Params
    ) raises SqliteError -> Result:
        """Alias de ``execute(sql, params)`` para consultas.

        Args:
            sql: Texto SQL con marcadores ``?``.
            params: Valores en el orden de los marcadores.

        Returns:
            Resultado materializado.

        Raises:
            SqliteError: Si los parametros no coinciden o SQL falla.
        """
        return self.execute(sql, params)

    def execute_batch(self, sql: StringSpan) raises SqliteError -> None:
        """Ejecuta un script SQL con varias sentencias.

        Args:
            sql: Sentencias separadas por ``;``.

        Raises:
            SqliteError: Si la conexion esta cerrada o alguna sentencia falla.
        """
        self._db[].exec_script(sql)

    def begin(
        self, mode: TransactionMode = TransactionMode.deferred
    ) raises SqliteError -> Transaction:
        """Inicia una transaccion y devuelve su guard RAII.

        Args:
            mode: Modo de bloqueo inicial.

        Returns:
            Transaccion activa; hace ``ROLLBACK`` al destruirse si no se
            confirma.

        Raises:
            SqliteError: Si la conexion esta cerrada o ``BEGIN`` falla.
        """
        return Transaction(self._db, mode)

    def last_insert_rowid(self) raises SqliteError -> Int64:
        """Devuelve el ultimo ``rowid`` insertado en la conexion.

        Returns:
            Valor de ``sqlite3_last_insert_rowid``.

        Raises:
            SqliteError: Si la conexion esta cerrada.
        """
        self._db[].ensure_open()
        return _last_insert_rowid(self._db[].handle)

    def total_changes(self) raises SqliteError -> Int64:
        """Devuelve el total acumulado de filas modificadas.

        Returns:
            Valor de ``sqlite3_total_changes64``.

        Raises:
            SqliteError: Si la conexion esta cerrada.
        """
        self._db[].ensure_open()
        return _total_changes(self._db[].handle)

    def in_transaction(self) raises SqliteError -> Bool:
        """Indica si hay una transaccion abierta.

        Returns:
            ``True`` si ``sqlite3_get_autocommit`` es 0.

        Raises:
            SqliteError: Si la conexion esta cerrada.
        """
        self._db[].ensure_open()
        return not _is_autocommit(self._db[].handle)

    def busy_timeout(self, milliseconds: Int) raises SqliteError -> None:
        """Configura la espera maxima ante bloqueos.

        Args:
            milliseconds: Milisegundos de espera (0 desactiva).

        Raises:
            SqliteError: Si la conexion esta cerrada.
        """
        self._db[].ensure_open()
        _ = _busy_timeout(self._db[].handle, c_int(milliseconds))

    def interrupt(self) raises SqliteError -> None:
        """Cancela la operacion en curso (``sqlite3_interrupt``).

        Raises:
            SqliteError: Si la conexion esta cerrada.
        """
        self._db[].ensure_open()
        _interrupt(self._db[].handle)

    def close(self) -> None:
        """Cierra la conexion de forma explicita e idempotente."""
        self._db[].close()

    def is_closed(self) -> Bool:
        """Indica si la conexion se cerro explicitamente.

        Returns:
            ``True`` tras ``close()``.
        """
        return self._db[].closed

    def last_error(self) -> Optional[SqliteError]:
        """Devuelve el ultimo error estructurado registrado.

        Returns:
            Copia del ultimo ``SqliteError`` o ``None`` si no hubo errores.
        """
        return self._db[].last_error.copy()
