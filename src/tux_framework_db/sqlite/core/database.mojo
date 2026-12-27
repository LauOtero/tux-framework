"""Estado compartido de una conexion SQLite (propiedad por ``ArcPointer``)."""

from std.ffi import c_int

from .ffi import (
    DbHandle,
    _close_v2,
    _errmsg,
    _errstr,
    _exec,
    _extended_errcode,
)
from ..types.codes import RESULT_EXTENDED_MASK, ResultCode
from ..types.errors import SqliteError


struct _Database:
    """Handle nativo de SQLite con estado de cierre y ultimo error.

    ``Connection``, ``Statement`` y ``Transaction`` comparten una copia de
    ``ArcPointer[_Database]``; la base se cierra cuando la ultima copia se
    destruye o cuando se llama a ``close()``.

    Attributes:
        handle: Puntero ``sqlite3*`` subyacente.
        closed: ``True`` si la conexion se cerro explicitamente.
        last_error: Ultimo ``SqliteError`` registrado, si lo hay.
    """

    var handle: DbHandle
    var closed: Bool
    var last_error: Optional[SqliteError]

    def __init__(out self, handle: DbHandle):
        """Envuelve un handle ``sqlite3*`` ya abierto.

        Args:
            handle: Puntero nativo devuelto por ``sqlite3_open_v2``.
        """
        self.handle = handle
        self.closed = False
        self.last_error = None

    def __deinit__(deinit self) -> None:
        """Cierra la base si seguia abierta al destruirse la ultima copia."""
        if not self.closed:
            _ = _close_v2(self.handle)

    def ensure_open(self) raises SqliteError:
        """Comprueba que la conexion siga abierta.

        Raises:
            SqliteError: Con ``SQLITE_MISUSE`` si ya se cerro.
        """
        if self.closed:
            raise SqliteError(ResultCode.misuse, "sqlite: connection is closed")

    def close(mut self) -> None:
        """Cierra la base con ``sqlite3_close_v2`` (idempotente)."""
        if not self.closed:
            _ = _close_v2(self.handle)
            self.closed = True

    def error(self, sql: StringSpan = "", rc: c_int = 0) -> SqliteError:
        """Construye un ``SqliteError`` a partir del estado de la conexion.

        Args:
            sql: Sentencia que provoco el fallo, si se conoce.
            rc: Codigo devuelto por la llamada fallida (0 si no se tiene).

        Returns:
            Error con codigo primario, extendido y mensaje de libsqlite3.
        """
        var extended = Int32(_extended_errcode(self.handle))
        if rc != ResultCode.ok.to_int():
            var rc32 = Int32(rc)
            if (
                rc32 & RESULT_EXTENDED_MASK
            ) != 0 or extended == ResultCode.ok.to_int():
                extended = rc32
        if extended == ResultCode.ok.to_int():
            extended = Int32(rc)
        var code = ResultCode.error
        if case .some(primary) = ResultCode.from_extended(extended):
            code = primary
        var message = _errmsg(self.handle)
        if message.byte_length() == 0:
            message = _errstr(extended)
        if message.byte_length() == 0:
            message = String("unknown sqlite error")
        return SqliteError(
            code, message, extended_code=extended, sql=String(sql)
        )

    def record(mut self, error: SqliteError) -> None:
        """Guarda el ultimo error para ``Connection.last_error()``.

        Args:
            error: Error a registrar (se copia).
        """
        self.last_error = error.copy()

    def exec_script(mut self, sql: StringSpan) raises SqliteError:
        """Ejecuta un script SQL completo con ``sqlite3_exec``.

        Args:
            sql: Una o varias sentencias separadas por ``;``.

        Raises:
            SqliteError: Si la conexion esta cerrada o SQLite falla.
        """
        self.ensure_open()
        var owned = String(sql)
        var rc = _exec(self.handle, owned.as_c_string_span())
        if rc != ResultCode.ok.to_int():
            var err = self.error(sql, rc)
            self.record(err.copy())
            raise err^
