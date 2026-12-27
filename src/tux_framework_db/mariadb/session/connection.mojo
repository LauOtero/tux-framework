"""Conexión al servidor MariaDB/MySQL sobre ``libmariadb``.

``Connection`` posee un ``MYSQL*`` a través de ``_ConnCell`` compartida con
``Transaction``. Todas las sentencias con parámetros viajan como sentencias
preparadas del servidor (``mysql_stmt_*``); los errores se lanzan como
``MysqlError`` con errno y SQLSTATE.
"""

from std.memory import ArcPointer

from ..core._exec import (
    _ConnCell,
    _clear_stmt_cache,
    connect_config,
    exec_text,
    run,
)
from ..core._ffi import mariadb_ffi
from ..types.config import ConnectionConfig, parse_connection_uri
from ..types.errors import MysqlError
from ..query.params import Params
from ..query.result import Result
from .transaction import Transaction


struct Connection(Movable):
    """Conexión a un servidor MariaDB/MySQL.

    Ejemplo::

        var conn = Connection("mysql://user:pass@127.0.0.1:3306/app")
        _ = conn.execute("INSERT INTO t VALUES (?, ?)", Params().int64(1).text("ada"))
        var res = conn.query("SELECT * FROM t")
    """

    var _cell: ArcPointer[_ConnCell]

    def __init__(out self, config: ConnectionConfig) raises MysqlError:
        """Abre una conexión con una configuración tipada.

        Args:
            config: Parámetros de conexión.

        Raises:
            MysqlError: Si la conexión no se puede establecer.
        """
        self._cell = ArcPointer(connect_config(config))

    def __init__(out self, dsn: String) raises MysqlError:
        """Abre una conexión a partir de una URI ``mysql://``/``mariadb://``.

        Args:
            dsn: URI de conexión.

        Raises:
            MysqlError: Si la URI es inválida o la conexión falla.
        """
        self = Self(parse_connection_uri(dsn))

    def close(mut self) -> None:
        """Cierra la conexión de forma idempotente."""
        if self._cell[].ptr != 0:
            _clear_stmt_cache(self._cell)
            try:
                ref ffi = mariadb_ffi()
                ffi.close(self._cell[].ptr)
            except:
                pass
            self._cell[].ptr = 0

    def cache_hits(self) -> Int:
        """Aciertos de la caché de ``MYSQL_STMT`` de esta sesión."""
        return self._cell[].cache_hits

    def cache_misses(self) -> Int:
        """Statements preparados nuevos (fallos de caché) en esta sesión."""
        return self._cell[].cache_misses

    def cache_size(self) -> Int:
        """Statements actualmente cacheados en esta sesión."""
        return len(self._cell[].stmt_cache)

    def is_open(self) -> Bool:
        """Indica si la conexión está abierta."""
        return self._cell[].ptr != 0

    def is_closed(self) -> Bool:
        """Indica si la conexión está cerrada."""
        return self._cell[].ptr == 0

    def ping(self) -> Bool:
        """Comprueba la conexión con el servidor (sin lanzar errores)."""
        if self._cell[].ptr == 0:
            return False
        try:
            ref ffi = mariadb_ffi()
            return ffi.ping(self._cell[].ptr)
        except:
            return False

    def execute(
        mut self, sql: StringSpan, params: Params = Params()
    ) raises MysqlError -> Int64:
        """Ejecuta una sentencia y devuelve las filas afectadas.

        Args:
            sql: SQL con marcadores ``?``.
            params: Valores posicionales.

        Returns:
            Filas afectadas por la sentencia.

        Raises:
            MysqlError: Si la ejecución falla.
        """
        return run(self._cell, String(sql), params, False).rows_affected()

    def query(
        mut self, sql: StringSpan, params: Params = Params()
    ) raises MysqlError -> Result:
        """Ejecuta una consulta y materializa sus filas.

        Args:
            sql: SQL con marcadores ``?``.
            params: Valores posicionales.

        Returns:
            Resultado con filas, columnas y filas afectadas.

        Raises:
            MysqlError: Si la consulta falla.
        """
        return run(self._cell, String(sql), params, True)

    def begin(mut self) raises MysqlError -> Transaction:
        """Inicia una transacción RAII.

        Returns:
            Transacción activa (revierte al destruirse sin ``commit``).

        Raises:
            MysqlError: Si no se puede iniciar la transacción.
        """
        return Transaction(self._cell)

    def begin_with_isolation(
        mut self, level_sql: StringSpan
    ) raises MysqlError -> Transaction:
        """Inicia una transacción fijando antes su nivel de aislamiento.

        Args:
            level_sql: Literal del nivel (``READ COMMITTED``, ``SERIALIZABLE``,
                ...).

        Returns:
            Transacción activa.

        Raises:
            MysqlError: Si ``SET TRANSACTION`` o el inicio fallan.
        """
        exec_text(
            self._cell,
            "SET TRANSACTION ISOLATION LEVEL " + String(level_sql),
        )
        return Transaction(self._cell)

    def server_version(self) raises MysqlError -> UInt64:
        """Devuelve la versión numérica del servidor."""
        if self._cell[].ptr == 0:
            raise MysqlError(
                errno=UInt32(2006),
                sqlstate=String("08006"),
                message="mariadb: la conexión está cerrada",
            )
        ref ffi = mariadb_ffi()
        return ffi.server_version(self._cell[].ptr)

    def last_insert_id(self) -> Int64:
        """Último identificador autoincremental insertado en esta conexión."""
        return self._cell[].last_insert_id

    def last_error(self) -> Optional[MysqlError]:
        """Último error estructurado registrado, si existe."""
        return self._cell[].last_error


def client_version() raises MysqlError -> UInt64:
    """Devuelve la versión numérica de ``libmariadb`` cargada."""
    ref ffi = mariadb_ffi()
    return ffi.client_version()
