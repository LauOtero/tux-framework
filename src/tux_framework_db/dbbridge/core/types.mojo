"""Tipos algebraicos comunes del framework DBBridge.

Define el motor (``Backend``), los niveles de aislamiento, los tipos de error
unificados (``DbErrorKind``/``DbError``) y el tipo de valor portable
(``Value``) que atraviesa la fachada pública independientemente del motor.
"""


enum Backend(Writable):
    """Motor de base de datos soportado."""

    case sqlite
    """SQLite (``libsqlite3``, enlazado en compilación)."""

    case postgres
    """PostgreSQL (``libpq``, cargado con ``dlopen``)."""

    case mysql
    """MariaDB/MySQL (``libmariadb``, cargado con ``dlopen``)."""

    def name(self) -> StaticString:
        """Nombre canónico del motor.

        Returns:
            ``"sqlite"``, ``"postgres"`` o ``"mysql"``.
        """
        match self:
            case .sqlite:
                return "sqlite"
            case .postgres:
                return "postgres"
            case .mysql:
                return "mysql"

    @staticmethod
    def parse(text: StringSpan) -> Optional[Self]:
        """Convierte un nombre o esquema de DSN en ``Backend``.

        Acepta ``sqlite``/``sqlite3``, ``postgres``/``postgresql``/``pg`` y
        ``mysql``/``mariadb`` (sin distinguir mayúsculas).

        Args:
            text: Nombre del motor.

        Returns:
            Motor correspondiente o ``None`` si no se reconoce.
        """
        var s = String(text).lower()
        if s == "sqlite" or s == "sqlite3":
            return Backend.sqlite
        if s == "postgres" or s == "postgresql" or s == "pg":
            return Backend.postgres
        if s == "mysql" or s == "mariadb":
            return Backend.mysql
        return None

    def write_to(self, mut writer: Some[Writer]):
        """Escribe el nombre canónico del motor.

        Args:
            writer: Destino de texto.
        """
        writer.write(self.name())


enum IsolationLevel(Writable):
    """Nivel de aislamiento transaccional portable."""

    case read_uncommitted
    """Permite lecturas sucias (``READ UNCOMMITTED``)."""

    case read_committed
    """Solo ve filas confirmadas (``READ COMMITTED``)."""

    case repeatable_read
    """Lecturas repetibles dentro de la transacción (``REPEATABLE READ``)."""

    case serializable
    """Aislamiento total serializable (``SERIALIZABLE``)."""

    def name(self) -> StaticString:
        """Nombre canónico del nivel.

        Returns:
            Literal como ``"READ COMMITTED"``.
        """
        match self:
            case .read_uncommitted:
                return "READ UNCOMMITTED"
            case .read_committed:
                return "READ COMMITTED"
            case .repeatable_read:
                return "REPEATABLE READ"
            case .serializable:
                return "SERIALIZABLE"

    def sql(self) -> StaticString:
        """Literal SQL del nivel de aislamiento.

        Returns:
            El mismo texto que ``name()``.
        """
        return self.name()

    def write_to(self, mut writer: Some[Writer]):
        """Escribe el nombre del nivel.

        Args:
            writer: Destino de texto.
        """
        writer.write(self.name())


enum DbErrorKind(Writable):
    """Clasificación portable de errores de base de datos."""

    case connection
    """Fallo al conectar o conexión perdida."""

    case syntax
    """Error de sintaxis SQL."""

    case constraint
    """Violación de restricción (UNIQUE, FK, NOT NULL, CHECK)."""

    case not_found
    """Tabla, columna o recurso inexistente."""

    case type_mismatch
    """Conversión de tipo incompatible."""

    case timeout
    """Bloqueo, espera o límite de tiempo superado."""

    case deadlock
    """Interbloqueo o fallo de serialización."""

    case transaction
    """Estado transaccional inválido o transacción finalizada."""

    case permission
    """Permisos insuficientes o credenciales inválidas."""

    case invalid_parameter
    """Parámetro inválido (JSON, SQL vacío, número de marcadores, etc.)."""

    case unsupported
    """Operación no soportada por el motor o adaptador."""

    case unknown
    """Error no clasificado."""

    def name(self) -> StaticString:
        """Nombre simbólico del tipo de error.

        Returns:
            Cadena como ``"constraint"``.
        """
        match self:
            case .connection:
                return "connection"
            case .syntax:
                return "syntax"
            case .constraint:
                return "constraint"
            case .not_found:
                return "not_found"
            case .type_mismatch:
                return "type_mismatch"
            case .timeout:
                return "timeout"
            case .deadlock:
                return "deadlock"
            case .transaction:
                return "transaction"
            case .permission:
                return "permission"
            case .invalid_parameter:
                return "invalid_parameter"
            case .unsupported:
                return "unsupported"
            case .unknown:
                return "unknown"

    def write_to(self, mut writer: Some[Writer]):
        """Escribe el nombre del tipo de error.

        Args:
            writer: Destino de texto.
        """
        writer.write(self.name())


struct DbError(Copyable, Movable, Writable):
    """Error normalizado de DBBridge, independiente del motor."""

    var kind: DbErrorKind
    """Clasificación portable del fallo."""

    var message: String
    """Mensaje legible (incluye el motor de origen)."""

    var sql: String
    """Sentencia SQL asociada, si existe."""

    var native_code: String
    """Código nativo en texto (SQLSTATE, result code, errno)."""

    def __init__(
        out self,
        kind: DbErrorKind,
        message: String,
        *,
        sql: String = "",
        native_code: String = "",
    ):
        """Construye un error normalizado.

        Args:
            kind: Clasificación del error.
            message: Mensaje legible.
            sql: SQL asociado (opcional).
            native_code: Código nativo en texto (opcional).
        """
        self.kind = kind
        self.message = message
        self.sql = sql
        self.native_code = native_code

    def format(self) -> String:
        """Renderiza ``dbbridge [kind] mensaje [native=...]``.

        Returns:
            Texto autocontenido del error.
        """
        var out = String("dbbridge [")
        out += self.kind.name()
        out += "] "
        out += self.message
        if self.native_code.byte_length() > 0:
            out += " [native="
            out += self.native_code
            out += "]"
        if self.sql.byte_length() > 0:
            out += "\n  SQL: " + self.sql
        return out

    def to_error(self) -> Error:
        """Convierte el error en ``Error`` genérico de Mojo.

        Returns:
            ``Error`` con el mensaje formateado.
        """
        return Error(self.format())

    def is_constraint_violation(self) -> Bool:
        """Indica si el error es una violación de restricción.

        Returns:
            ``True`` si ``kind == constraint``.
        """
        return self.kind == DbErrorKind.constraint

    def is_connection_error(self) -> Bool:
        """Indica si el error es de conexión.

        Returns:
            ``True`` si ``kind == connection``.
        """
        return self.kind == DbErrorKind.connection

    def is_retryable(self) -> Bool:
        """Indica si el fallo puede reintentarse.

        Returns:
            ``True`` para ``timeout`` o ``deadlock``.
        """
        return (
            self.kind == DbErrorKind.timeout
            or self.kind == DbErrorKind.deadlock
        )

    def write_to(self, mut writer: Some[Writer]):
        """Escribe el error usando ``format()``.

        Args:
            writer: Destino de texto.
        """
        writer.write(self.format())

    def write_repr_to(self, mut writer: Some[Writer]):
        """Escribe una representación de depuración.

        Args:
            writer: Destino de texto.
        """
        writer.write(
            "DbError(kind=",
            self.kind.name(),
            ", message=",
            self.message,
            ", native_code=",
            self.native_code,
            ")",
        )


union Value(Copyable, Movable, Writable):
    """Valor portable de una celda o parámetro SQL."""

    case null()
    """SQL NULL."""

    case integer(Int64)
    """Entero de 64 bits."""

    case real(Float64)
    """Real de 64 bits."""

    case text(String)
    """Texto UTF-8 poseído."""

    case blob(List[UInt8])
    """Bytes binarios poseídos."""

    def is_null(self) -> Bool:
        """Indica si el valor es SQL NULL.

        Returns:
            ``True`` para el caso ``null``.
        """
        match self:
            case .null():
                return True
            case _:
                return False

    def type_name(self) -> StaticString:
        """Nombre del caso activo.

        Returns:
            ``"null"``, ``"integer"``, ``"real"``, ``"text"`` o ``"blob"``.
        """
        match self:
            case .null():
                return "null"
            case .integer(_):
                return "integer"
            case .real(_):
                return "real"
            case .text(_):
                return "text"
            case .blob(_):
                return "blob"

    def write_to(self, mut writer: Some[Writer]):
        """Escribe el valor en forma legible.

        Args:
            writer: Destino de texto.
        """
        match self:
            case .null():
                writer.write("NULL")
            case .integer(v):
                writer.write(v)
            case .real(v):
                writer.write(v)
            case .text(v):
                writer.write(v)
            case .blob(v):
                writer.write("<blob ", len(v), " bytes>")
