"""Errores estructurados del cliente MariaDB y predicados de clasificación.

Cada fallo de ``libmariadb`` se representa como ``MysqlError`` con el errno
nativo, el SQLSTATE de cinco caracteres, el mensaje del servidor y el texto
SQL ejecutado (si aplica). El formato textual es
``mariadb [SQLSTATE 23000] Duplicate entry ...``, el mismo que usan los demás
clientes del proyecto para que el SQLSTATE se pueda recuperar desde un
``Error`` genérico con ``sqlstate_parse``.
"""


struct MysqlError(Copyable, Movable, Writable):
    """Error devuelto por ``libmariadb`` o por la capa cliente.

    Attributes:
        errno: Código numérico nativo de MariaDB/MySQL (p. ej. 1062).
        sqlstate: Código SQLSTATE de cinco caracteres (p. ej. ``"23000"``).
        message: Mensaje legible del servidor o de la biblioteca cliente.
        sql: Sentencia que provocó el fallo (vacío si no aplica).
    """

    var errno: UInt32
    var sqlstate: String
    var message: String
    var sql: String

    def __init__(
        out self,
        errno: UInt32 = 0,
        sqlstate: String = "HY000",
        message: String = "",
        sql: String = "",
    ):
        """Construye un error MariaDB.

        Args:
            errno: Código numérico nativo.
            sqlstate: SQLSTATE de cinco caracteres.
            message: Mensaje de diagnóstico.
            sql: SQL asociado, opcional.
        """
        self.errno = errno
        self.sqlstate = sqlstate if sqlstate.byte_length() > 0 else String(
            "HY000"
        )
        self.message = message
        self.sql = sql

    def format(self) -> String:
        """Renderiza ``mariadb [SQLSTATE xxxxx] mensaje``.

        Returns:
            Texto autocontenido del error.
        """
        var out = String("mariadb [SQLSTATE ")
        out += self.sqlstate
        out += "] "
        out += self.message
        if self.sql.byte_length() > 0:
            out += "\n  SQL: " + self.sql
        return out

    def to_error(self) -> Error:
        """Convierte el error en un ``Error`` genérico de Mojo."""
        return Error(self.format())

    def is_unique_violation(self) -> Bool:
        """Indica si es una violación de clave única/primaria."""
        return self.errno == UInt32(1062) or self.sqlstate == "23000"

    def is_constraint_violation(self) -> Bool:
        """Indica si el SQLSTATE pertenece a la clase de integridad (23)."""
        return self.sqlstate.byte_length() == 5 and (
            _prefix2(self.sqlstate) == "23"
        )

    def is_deadlock(self) -> Bool:
        """Indica si el fallo es un interbloqueo o conflicto de serialización.
        """
        return (
            self.errno == UInt32(1213)
            or self.sqlstate == "40001"
            or self.sqlstate == "40P01"
        )

    def is_retryable(self) -> Bool:
        """Indica si la operación puede reintentarse de forma segura."""
        return self.is_deadlock() or self.errno == UInt32(1205)

    def write_to(self, mut writer: Some[Writer]):
        """Escribe el error formateado."""
        writer.write(self.format())

    def write_repr_to(self, mut writer: Some[Writer]):
        """Escribe una representación de depuración."""
        writer.write(
            "MysqlError(errno=",
            self.errno,
            ", sqlstate=",
            self.sqlstate,
            ", message=",
            self.message,
            ")",
        )


def _substr(s: String, start: Int, end: Int) -> String:
    """Extrae ``s[start:end]`` por bytes, recortado a los límites de ``s``."""
    var b = s.as_bytes()
    var n = len(b)
    var a = start if start > 0 else 0
    var e = end if end < n else n
    if a >= e:
        return String("")
    return String(StringSpan(unsafe_from_utf8=Span(b)[a:e]))


def _prefix2(s: String) -> String:
    """Devuelve los dos primeros bytes de ``s`` como ``String``."""
    return _substr(s, 0, 2)


def _starts_with_at(text: String, pos: Int, needle: String) -> Bool:
    """Indica si ``text`` contiene ``needle`` en la posición ``pos``."""
    var tb = text.as_bytes()
    var nb = needle.as_bytes()
    if pos < 0 or pos + len(nb) > len(tb):
        return False
    for j in range(len(nb)):
        if tb[pos + j] != nb[j]:
            return False
    return True


def sqlstate_of(err: MysqlError) -> String:
    """Devuelve el SQLSTATE de un ``MysqlError``."""
    return err.sqlstate


def sqlstate_parse(text: String) -> String:
    """Recupera el SQLSTATE de un mensaje formateado.

    Busca el token ``[SQLSTATE xxxxx]``. Si no existe devuelve una cadena
    vacía.

    Args:
        text: Mensaje formateado.

    Returns:
        Código de cinco caracteres o ``""``.
    """
    var needle = String("[SQLSTATE ")
    var n = text.byte_length()
    var i = 0
    while i + 15 <= n:
        if _starts_with_at(text, i, needle):
            if _substr(text, i + 14, i + 15) == "]":
                return _substr(text, i + 10, i + 15)
        i += 1
    return String("")


def is_unique_violation(err: MysqlError) -> Bool:
    """Predicado libre equivalente a ``MysqlError.is_unique_violation``."""
    return err.is_unique_violation()


def is_deadlock(err: MysqlError) -> Bool:
    """Predicado libre equivalente a ``MysqlError.is_deadlock``."""
    return err.is_deadlock()


def is_retryable(err: MysqlError) -> Bool:
    """Predicado libre equivalente a ``MysqlError.is_retryable``."""
    return err.is_retryable()


def is_connection_error(err: MysqlError) -> Bool:
    """Indica si el error pertenece a la clase de conexión (08)."""
    return _prefix2(err.sqlstate) == "08" or err.errno == UInt32(2006)
