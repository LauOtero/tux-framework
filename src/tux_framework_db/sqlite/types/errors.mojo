"""Errores estructurados de SQLite y predicados de clasificación.

Cada fallo de ``libsqlite3`` se convierte en un ``SqliteError`` con el código
primario (``ResultCode``), el código extendido, el mensaje y el SQL que lo
provocó. Las funciones de la API lanzan ``SqliteError`` mediante
``raises SqliteError``, de modo que el llamador puede inspeccionar los campos
en ``except``.
"""

from .codes import ExtendedCode, ResultCode


def code_name(code: ResultCode) -> String:
    """Devuelve el nombre simbólico de un código de resultado tipado.

    Args:
        code: Código de resultado SQLite.

    Returns:
        Nombre como ``"SQLITE_CONSTRAINT"``.
    """
    return String(code.name())


def code_name(rc: Int32) -> String:
    """Devuelve el nombre simbólico de un código crudo de SQLite.

    Args:
        rc: Código primario de resultado (``SQLITE_*``).

    Returns:
        Nombre como ``"SQLITE_CONSTRAINT"``, o ``"SQLITE_UNKNOWN"`` si el
        código no pertenece al conjunto documentado.
    """
    if case .some(code) = ResultCode.from_int(rc):
        return String(code.name())
    return "SQLITE_UNKNOWN"


struct SqliteError(Copyable, Movable, Writable):
    """Error devuelto por libsqlite3 o por la propia capa cliente.

    Attributes:
        code: Código primario tipado (``ResultCode``).
        extended_code: Código extendido crudo (p. ej. ``SQLITE_CONSTRAINT_UNIQUE``).
        message: Mensaje legible leído de ``sqlite3_errmsg``/``errstr``.
        sql: Sentencia que provocó el fallo (vacío si no aplica).
    """

    var code: ResultCode
    var extended_code: Int32
    var message: String
    var sql: String

    def __init__(
        out self,
        code: ResultCode,
        message: String,
        *,
        extended_code: Int32 = 0,
        sql: String = "",
    ):
        """Construye un error de SQLite.

        Args:
            code: Código primario del error.
            message: Descripción legible.
            extended_code: Código extendido; si es 0 se usa ``code.to_int()``.
            sql: Sentencia SQL asociada, si existe.
        """
        self.code = code
        self.extended_code = (
            extended_code if extended_code != 0 else code.to_int()
        )
        self.message = message
        self.sql = sql

    def extended(self) -> Optional[ExtendedCode]:
        """Convierte el código extendido crudo al enum modelado.

        Returns:
            ``ExtendedCode`` si está modelado; ``None`` en otro caso.
        """
        return ExtendedCode.from_int(self.extended_code)

    def is_constraint(self) -> Bool:
        """Indica si el error es una violación de restricción.

        Returns:
            ``True`` si el código primario es ``ResultCode.constraint``.
        """
        return self.code == ResultCode.constraint

    def is_unique_violation(self) -> Bool:
        """Indica si el fallo es una restricción UNIQUE o PRIMARY KEY.

        Returns:
            ``True`` para ``ExtendedCode.unique`` o ``ExtendedCode.primarykey``.
        """
        match ExtendedCode.from_int(self.extended_code):
            case .some(.unique):
                return True
            case .some(.primarykey):
                return True
            case _:
                return False

    def is_not_null_violation(self) -> Bool:
        """Indica si el fallo es una restricción NOT NULL.

        Returns:
            ``True`` para ``ExtendedCode.notnull``.
        """
        match ExtendedCode.from_int(self.extended_code):
            case .some(.notnull):
                return True
            case _:
                return False

    def is_foreign_key_violation(self) -> Bool:
        """Indica si el fallo es una restricción FOREIGN KEY.

        Returns:
            ``True`` para ``ExtendedCode.foreignkey``.
        """
        match ExtendedCode.from_int(self.extended_code):
            case .some(.foreignkey):
                return True
            case _:
                return False

    def is_check_violation(self) -> Bool:
        """Indica si el fallo es una restricción CHECK.

        Returns:
            ``True`` para ``ExtendedCode.check``.
        """
        match ExtendedCode.from_int(self.extended_code):
            case .some(.check):
                return True
            case _:
                return False

    def is_busy(self) -> Bool:
        """Indica si la base está ocupada por otro escritor.

        Returns:
            ``True`` si el código primario es ``ResultCode.busy``.
        """
        return self.code == ResultCode.busy

    def is_locked(self) -> Bool:
        """Indica si una tabla o página está bloqueada.

        Returns:
            ``True`` si el código primario es ``ResultCode.locked``.
        """
        return self.code == ResultCode.locked

    def is_readonly(self) -> Bool:
        """Indica si se intentó escribir en una base de solo lectura.

        Returns:
            ``True`` si el código primario es ``ResultCode.readonly``.
        """
        return self.code == ResultCode.readonly

    def is_corrupt(self) -> Bool:
        """Indica si la base de datos está corrupta.

        Returns:
            ``True`` si el código primario es ``ResultCode.corrupt``.
        """
        return self.code == ResultCode.corrupt

    def is_io_error(self) -> Bool:
        """Indica si el fallo proviene de una operación de E/S.

        Returns:
            ``True`` si el código primario es ``ResultCode.ioerr``.
        """
        return self.code == ResultCode.ioerr

    def is_full(self) -> Bool:
        """Indica si el disco o la base están llenos.

        Returns:
            ``True`` si el código primario es ``ResultCode.full``.
        """
        return self.code == ResultCode.full

    def is_interrupt(self) -> Bool:
        """Indica si la operación se canceló con ``interrupt()``.

        Returns:
            ``True`` si el código primario es ``ResultCode.interrupt``.
        """
        return self.code == ResultCode.interrupt

    def is_misuse(self) -> Bool:
        """Indica un uso incorrecto de la API cliente.

        Returns:
            ``True`` si el código primario es ``ResultCode.misuse``.
        """
        return self.code == ResultCode.misuse

    def is_mismatch(self) -> Bool:
        """Indica una conversión de tipo solicitada incompatible.

        Returns:
            ``True`` si el código primario es ``ResultCode.mismatch``.
        """
        return self.code == ResultCode.mismatch

    def is_transient(self) -> Bool:
        """Indica si el error puede reintentarse tras esperar.

        Returns:
            ``True`` para ``ResultCode.busy`` y ``ResultCode.locked``.
        """
        return self.code == ResultCode.busy or self.code == ResultCode.locked

    def write_to(self, mut writer: Some[Writer]) -> None:
        """Escribe el error como ``sqlite [NOMBRE (ext)] mensaje``.

        Args:
            writer: Gestor de salida de texto destino.
        """
        writer.write(
            "sqlite [",
            self.code.name(),
            " (",
            self.extended_code,
            ")] ",
            self.message,
        )
        if self.sql.byte_length() > 0:
            writer.write("\n  SQL: ", self.sql)

    def write_repr_to(self, mut writer: Some[Writer]) -> None:
        """Escribe una representación de depuración del error.

        Args:
            writer: Gestor de salida de texto destino.
        """
        writer.write(
            "SqliteError(code=",
            self.code.name(),
            ", extended_code=",
            self.extended_code,
            ", message=",
            self.message,
            ")",
        )
