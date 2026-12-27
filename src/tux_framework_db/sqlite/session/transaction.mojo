"""Transacciones SQLite con rollback automatico al destruir el guard.

``Transaction`` se crea con ``Connection.begin()``. Si no se llama a
``commit()`` antes de que el valor se destruya, ``__deinit__`` emite
``ROLLBACK``: no hay commits implicitos.
"""

from std.memory import ArcPointer

from ..core.database import _Database
from ..types.codes import ResultCode
from ..types.errors import SqliteError
from ..query.params import Params
from ..query.result import Result
from ..query.statement import (
    Statement,
    _execute_sql,
    _execute_sql_no_params,
    _prepare_statement,
)


enum TransactionMode(Writable):
    """Modo de inicio de transaccion (``BEGIN DEFERRED/IMMEDIATE/EXCLUSIVE``).
    """

    case deferred
    case immediate
    case exclusive

    def to_int(self) -> Int32:
        """Convierte el modo a su indice de enumeracion.

        Returns:
            Entero 0..2 en orden de declaracion.
        """
        match self:
            case .deferred:
                return 0
            case .immediate:
                return 1
            case .exclusive:
                return 2

    @staticmethod
    def from_int(value: Int32) -> Optional[Self]:
        """Convierte un indice entero a ``TransactionMode``.

        Args:
            value: Entero 0..2.

        Returns:
            Modo correspondiente o ``None`` si esta fuera de rango.
        """
        match value:
            case 0:
                return TransactionMode.deferred
            case 1:
                return TransactionMode.immediate
            case 2:
                return TransactionMode.exclusive
            case _:
                return None

    @staticmethod
    def is_valid(value: Int32) -> Bool:
        """Indica si un entero corresponde a un modo de transaccion valido.

        Args:
            value: Valor candidato.

        Returns:
            ``True`` si ``from_int(value)`` existe.
        """
        if case .some(_) = TransactionMode.from_int(value):
            return True
        return False

    def name(self) -> StaticString:
        """Devuelve el nombre del modo.

        Returns:
            ``"DEFERRED"``, ``"IMMEDIATE"`` o ``"EXCLUSIVE"``.
        """
        match self:
            case .deferred:
                return "DEFERRED"
            case .immediate:
                return "IMMEDIATE"
            case .exclusive:
                return "EXCLUSIVE"

    def sql(self) -> StaticString:
        """Devuelve el literal SQL del modo.

        Returns:
            ``"DEFERRED"``, ``"IMMEDIATE"`` o ``"EXCLUSIVE"``.
        """
        return self.name()

    def write_to(self, mut writer: Some[Writer]) -> None:
        """Escribe el nombre del modo.

        Args:
            writer: Gestor de salida de texto destino.
        """
        writer.write(self.name())


comptime ASCII_UPPER_A: UInt8 = 65
comptime ASCII_UPPER_Z: UInt8 = 90
comptime ASCII_LOWER_A: UInt8 = 97
comptime ASCII_LOWER_Z: UInt8 = 122
comptime ASCII_DIGIT_0: UInt8 = 48
comptime ASCII_DIGIT_9: UInt8 = 57
comptime ASCII_UNDERSCORE: UInt8 = 95


def _is_valid_identifier(name: StringSpan) -> Bool:
    """Comprueba que un nombre de savepoint sea un identificador simple.

    Args:
        name: Nombre candidato.

    Returns:
        ``True`` si no esta vacio y solo contiene ``[A-Za-z0-9_]``.
    """
    if name.byte_length() == 0:
        return False
    for b in name.as_bytes():
        var is_alpha = (b >= ASCII_UPPER_A and b <= ASCII_UPPER_Z) or (
            b >= ASCII_LOWER_A and b <= ASCII_LOWER_Z
        )
        var is_digit = b >= ASCII_DIGIT_0 and b <= ASCII_DIGIT_9
        if not (is_alpha or is_digit or b == ASCII_UNDERSCORE):
            return False
    return True


struct Transaction(Movable):
    """Guard RAII de una transaccion SQLite.

    Comparte la conexion mediante ``ArcPointer[_Database]``. Al destruirse
    hace ``ROLLBACK`` si sigue activa.
    """

    var _db: ArcPointer[_Database]
    var _active: Bool

    def __init__(
        out self,
        db: ArcPointer[_Database],
        mode: TransactionMode = TransactionMode.deferred,
    ) raises SqliteError:
        """Inicia la transaccion con ``BEGIN``.

        Args:
            db: Estado compartido de la conexion.
            mode: Modo de bloqueo inicial.

        Raises:
            SqliteError: Si la conexion esta cerrada o ``BEGIN`` falla (por
                ejemplo, si ya hay una transaccion activa).
        """
        self._db = db
        self._active = False
        var sql = String("BEGIN ") + mode.sql()
        self._db[].exec_script(sql)
        self._active = True

    def __deinit__(deinit self) -> None:
        """Hace ``ROLLBACK`` si la transaccion sigue activa."""
        if self._active:
            try:
                self._db[].exec_script("ROLLBACK")
            except:
                pass

    def _ensure_active(self) raises SqliteError:
        """Comprueba que la transaccion siga activa.

        Raises:
            SqliteError: Con ``SQLITE_MISUSE`` si ya se confirmo o revirtio.
        """
        if not self._active:
            raise SqliteError(
                ResultCode.misuse, "sqlite: transaction is not active"
            )
        self._db[].ensure_open()

    def is_active(self) -> Bool:
        """Indica si la transaccion sigue sin confirmar ni revertir.

        Returns:
            ``True`` mientras esta activa.
        """
        return self._active

    def commit(mut self) raises SqliteError:
        """Confirma la transaccion con ``COMMIT``.

        Raises:
            SqliteError: Si no esta activa o ``COMMIT`` falla.
        """
        self._ensure_active()
        self._db[].exec_script("COMMIT")
        self._active = False

    def rollback(mut self) raises SqliteError:
        """Revierte la transaccion con ``ROLLBACK``.

        Raises:
            SqliteError: Si no esta activa o ``ROLLBACK`` falla.
        """
        self._ensure_active()
        self._db[].exec_script("ROLLBACK")
        self._active = False

    def savepoint(mut self, name: StringSpan) raises SqliteError:
        """Crea un savepoint dentro de la transaccion.

        Args:
            name: Nombre del savepoint (``[A-Za-z0-9_]+``).

        Raises:
            SqliteError: Si la transaccion no esta activa, el nombre no es
                valido o SQLite falla.
        """
        self._ensure_active()
        if not _is_valid_identifier(name):
            raise SqliteError(
                ResultCode.misuse,
                "sqlite: invalid savepoint name: " + String(name),
            )
        self._db[].exec_script(String("SAVEPOINT ") + String(name))

    def release(mut self, name: StringSpan) raises SqliteError:
        """Libera un savepoint con ``RELEASE SAVEPOINT``.

        Args:
            name: Nombre del savepoint.

        Raises:
            SqliteError: Si la transaccion no esta activa, el nombre no es
                valido o SQLite falla.
        """
        self._ensure_active()
        if not _is_valid_identifier(name):
            raise SqliteError(
                ResultCode.misuse,
                "sqlite: invalid savepoint name: " + String(name),
            )
        self._db[].exec_script(String("RELEASE SAVEPOINT ") + String(name))

    def rollback_to(mut self, name: StringSpan) raises SqliteError:
        """Revierte hasta un savepoint con ``ROLLBACK TO SAVEPOINT``.

        Args:
            name: Nombre del savepoint.

        Raises:
            SqliteError: Si la transaccion no esta activa, el nombre no es
                valido o SQLite falla.
        """
        self._ensure_active()
        if not _is_valid_identifier(name):
            raise SqliteError(
                ResultCode.misuse,
                "sqlite: invalid savepoint name: " + String(name),
            )
        self._db[].exec_script(String("ROLLBACK TO SAVEPOINT ") + String(name))

    def prepare(self, sql: StringSpan) raises SqliteError -> Statement:
        """Prepara una sentencia dentro de la transaccion.

        Args:
            sql: Texto SQL a preparar.

        Returns:
            Sentencia preparada.

        Raises:
            SqliteError: Si la transaccion no esta activa o SQL falla.
        """
        self._ensure_active()
        return _prepare_statement(self._db, sql)

    def execute(self, sql: StringSpan) raises SqliteError -> Result:
        """Ejecuta SQL sin parametros dentro de la transaccion.

        Args:
            sql: Sentencia SQL a ejecutar.

        Returns:
            Resultado materializado.

        Raises:
            SqliteError: Si la transaccion no esta activa o SQL falla.
        """
        self._ensure_active()
        return _execute_sql_no_params(self._db, sql)

    def execute(
        self, sql: StringSpan, params: Params
    ) raises SqliteError -> Result:
        """Ejecuta SQL con parametros dentro de la transaccion.

        Args:
            sql: Sentencia SQL a ejecutar.
            params: Valores posicionales a enlazar.

        Returns:
            Resultado materializado.

        Raises:
            SqliteError: Si la transaccion no esta activa o SQL falla.
        """
        self._ensure_active()
        return _execute_sql(self._db, sql, params)

    def query(self, sql: StringSpan) raises SqliteError -> Result:
        """Alias de ``execute(sql)`` para consultas.

        Args:
            sql: Sentencia SQL a ejecutar.

        Returns:
            Resultado materializado.

        Raises:
            SqliteError: Si la transaccion no esta activa o SQL falla.
        """
        return self.execute(sql)

    def query(
        self, sql: StringSpan, params: Params
    ) raises SqliteError -> Result:
        """Alias de ``execute(sql, params)`` para consultas.

        Args:
            sql: Sentencia SQL a ejecutar.
            params: Valores posicionales a enlazar.

        Returns:
            Resultado materializado.

        Raises:
            SqliteError: Si la transaccion no esta activa o SQL falla.
        """
        return self.execute(sql, params)
