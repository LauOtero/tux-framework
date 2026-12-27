"""Enumeraciones tipadas de SQLite: códigos, storage classes y flags.

Centraliza todos los valores numéricos del ABI de SQLite en enums fuertemente
tipados con conversión ``to_int``/``from_int``, validación ``is_valid`` y
representación textual ``name``/``write_to``. El resto del paquete usa estas
enumeraciones en lugar de literales o constantes sueltas.
"""

comptime RESULT_PRIMARY_MASK: Int32 = 0xFF
"""Máscara de los 8 bits bajos donde SQLite codifica el resultado primario."""

comptime RESULT_EXTENDED_MASK: Int32 = 0xFF00
"""Máscara de los bits de subcódigo de un resultado extendido."""


enum ResultCode(Writable):
    """Códigos de resultado primarios de SQLite (``SQLITE_*``).

    Cada caso corresponde a un valor del enum C ``sqlite3_result_code``. Los
    códigos extendidos se reducen al primario con ``from_extended``.
    """

    case ok
    case error
    case internal
    case perm
    case abort
    case busy
    case locked
    case nomem
    case readonly
    case interrupt
    case ioerr
    case corrupt
    case notfound
    case full
    case cantopen
    case protocol
    case empty
    case schema
    case toobig
    case constraint
    case mismatch
    case misuse
    case nolfs
    case auth
    case format
    case range
    case notadb
    case notice
    case warning
    case row
    case done

    @inline(.always)
    def to_int(self) -> Int32:
        """Convierte el código a su valor entero de SQLite.

        Returns:
            Valor ``SQLITE_*`` correspondiente.
        """
        match self:
            case .ok:
                return 0
            case .error:
                return 1
            case .internal:
                return 2
            case .perm:
                return 3
            case .abort:
                return 4
            case .busy:
                return 5
            case .locked:
                return 6
            case .nomem:
                return 7
            case .readonly:
                return 8
            case .interrupt:
                return 9
            case .ioerr:
                return 10
            case .corrupt:
                return 11
            case .notfound:
                return 12
            case .full:
                return 13
            case .cantopen:
                return 14
            case .protocol:
                return 15
            case .empty:
                return 16
            case .schema:
                return 17
            case .toobig:
                return 18
            case .constraint:
                return 19
            case .mismatch:
                return 20
            case .misuse:
                return 21
            case .nolfs:
                return 22
            case .auth:
                return 23
            case .format:
                return 24
            case .range:
                return 25
            case .notadb:
                return 26
            case .notice:
                return 27
            case .warning:
                return 28
            case .row:
                return 100
            case .done:
                return 101

    @staticmethod
    def from_int(value: Int32) -> Optional[Self]:
        """Convierte un entero primario a ``ResultCode``.

        Args:
            value: Código primario devuelto por libsqlite3.

        Returns:
            Código enum si ``value`` es un primario conocido; ``None`` si no.
        """
        match value:
            case 0:
                return ResultCode.ok
            case 1:
                return ResultCode.error
            case 2:
                return ResultCode.internal
            case 3:
                return ResultCode.perm
            case 4:
                return ResultCode.abort
            case 5:
                return ResultCode.busy
            case 6:
                return ResultCode.locked
            case 7:
                return ResultCode.nomem
            case 8:
                return ResultCode.readonly
            case 9:
                return ResultCode.interrupt
            case 10:
                return ResultCode.ioerr
            case 11:
                return ResultCode.corrupt
            case 12:
                return ResultCode.notfound
            case 13:
                return ResultCode.full
            case 14:
                return ResultCode.cantopen
            case 15:
                return ResultCode.protocol
            case 16:
                return ResultCode.empty
            case 17:
                return ResultCode.schema
            case 18:
                return ResultCode.toobig
            case 19:
                return ResultCode.constraint
            case 20:
                return ResultCode.mismatch
            case 21:
                return ResultCode.misuse
            case 22:
                return ResultCode.nolfs
            case 23:
                return ResultCode.auth
            case 24:
                return ResultCode.format
            case 25:
                return ResultCode.range
            case 26:
                return ResultCode.notadb
            case 27:
                return ResultCode.notice
            case 28:
                return ResultCode.warning
            case 100:
                return ResultCode.row
            case 101:
                return ResultCode.done
            case _:
                return None

    @staticmethod
    def from_extended(value: Int32) -> Optional[Self]:
        """Obtiene el código primario de un resultado potencialmente extendido.

        Args:
            value: Código de resultado completo (primario o extendido).

        Returns:
            Código enum si el primario es conocido; ``None`` si no.
        """
        return ResultCode.from_int(value & RESULT_PRIMARY_MASK)

    @staticmethod
    def is_valid(value: Int32) -> Bool:
        """Indica si un entero corresponde a un código primario conocido.

        Args:
            value: Valor candidato.

        Returns:
            ``True`` si ``from_int(value)`` existe.
        """
        if case .some(_) = ResultCode.from_int(value):
            return True
        return False

    @staticmethod
    @inline(.always)
    def is_ok_value(value: Int32) -> Bool:
        """Compara un código crudo con ``SQLITE_OK``.

        Args:
            value: Código devuelto por libsqlite3.

        Returns:
            ``True`` si ``value == SQLITE_OK``.
        """
        return value == ResultCode.ok.to_int()

    @staticmethod
    @inline(.always)
    def is_row_value(value: Int32) -> Bool:
        """Compara un código crudo con ``SQLITE_ROW``.

        Args:
            value: Código devuelto por ``sqlite3_step``.

        Returns:
            ``True`` si hay una fila disponible.
        """
        return value == ResultCode.row.to_int()

    @staticmethod
    @inline(.always)
    def is_done_value(value: Int32) -> Bool:
        """Compara un código crudo con ``SQLITE_DONE``.

        Args:
            value: Código devuelto por ``sqlite3_step``.

        Returns:
            ``True`` si la sentencia terminó.
        """
        return value == ResultCode.done.to_int()

    def is_error(self) -> Bool:
        """Indica si el código representa un fallo.

        Returns:
            ``True`` salvo para ``ok``, ``row`` y ``done``.
        """
        if self == ResultCode.ok:
            return False
        if self == ResultCode.row:
            return False
        if self == ResultCode.done:
            return False
        return True

    def name(self) -> StaticString:
        """Devuelve el nombre simbólico ``SQLITE_*`` del código.

        Returns:
            Nombre en mayúsculas, p. ej. ``"SQLITE_CONSTRAINT"``.
        """
        match self:
            case .ok:
                return "SQLITE_OK"
            case .error:
                return "SQLITE_ERROR"
            case .internal:
                return "SQLITE_INTERNAL"
            case .perm:
                return "SQLITE_PERM"
            case .abort:
                return "SQLITE_ABORT"
            case .busy:
                return "SQLITE_BUSY"
            case .locked:
                return "SQLITE_LOCKED"
            case .nomem:
                return "SQLITE_NOMEM"
            case .readonly:
                return "SQLITE_READONLY"
            case .interrupt:
                return "SQLITE_INTERRUPT"
            case .ioerr:
                return "SQLITE_IOERR"
            case .corrupt:
                return "SQLITE_CORRUPT"
            case .notfound:
                return "SQLITE_NOTFOUND"
            case .full:
                return "SQLITE_FULL"
            case .cantopen:
                return "SQLITE_CANTOPEN"
            case .protocol:
                return "SQLITE_PROTOCOL"
            case .empty:
                return "SQLITE_EMPTY"
            case .schema:
                return "SQLITE_SCHEMA"
            case .toobig:
                return "SQLITE_TOOBIG"
            case .constraint:
                return "SQLITE_CONSTRAINT"
            case .mismatch:
                return "SQLITE_MISMATCH"
            case .misuse:
                return "SQLITE_MISUSE"
            case .nolfs:
                return "SQLITE_NOLFS"
            case .auth:
                return "SQLITE_AUTH"
            case .format:
                return "SQLITE_FORMAT"
            case .range:
                return "SQLITE_RANGE"
            case .notadb:
                return "SQLITE_NOTADB"
            case .notice:
                return "SQLITE_NOTICE"
            case .warning:
                return "SQLITE_WARNING"
            case .row:
                return "SQLITE_ROW"
            case .done:
                return "SQLITE_DONE"

    def write_to(self, mut writer: Some[Writer]) -> None:
        """Escribe el nombre simbólico del código.

        Args:
            writer: Gestor de salida de texto destino.
        """
        writer.write(self.name())


enum ExtendedCode(Writable):
    """Códigos extendidos de violación de restricción modelados por el driver.
    """

    case check
    case foreignkey
    case notnull
    case primarykey
    case unique

    @inline(.always)
    def to_int(self) -> Int32:
        """Convierte el código extendido a su valor entero de SQLite.

        Returns:
            Valor ``SQLITE_CONSTRAINT_*`` correspondiente.
        """
        match self:
            case .check:
                return 275
            case .foreignkey:
                return 787
            case .notnull:
                return 1299
            case .primarykey:
                return 1555
            case .unique:
                return 2067

    @staticmethod
    def from_int(value: Int32) -> Optional[Self]:
        """Convierte un entero extendido a ``ExtendedCode``.

        Args:
            value: Código extendido devuelto por libsqlite3.

        Returns:
            Código enum si está modelado; ``None`` si no.
        """
        match value:
            case 275:
                return ExtendedCode.check
            case 787:
                return ExtendedCode.foreignkey
            case 1299:
                return ExtendedCode.notnull
            case 1555:
                return ExtendedCode.primarykey
            case 2067:
                return ExtendedCode.unique
            case _:
                return None

    @staticmethod
    def is_valid(value: Int32) -> Bool:
        """Indica si un entero corresponde a un código extendido modelado.

        Args:
            value: Valor candidato.

        Returns:
            ``True`` si ``from_int(value)`` existe.
        """
        if case .some(_) = ExtendedCode.from_int(value):
            return True
        return False

    def name(self) -> StaticString:
        """Devuelve el nombre simbólico del código extendido.

        Returns:
            Nombre ``SQLITE_CONSTRAINT_*``.
        """
        match self:
            case .check:
                return "SQLITE_CONSTRAINT_CHECK"
            case .foreignkey:
                return "SQLITE_CONSTRAINT_FOREIGNKEY"
            case .notnull:
                return "SQLITE_CONSTRAINT_NOTNULL"
            case .primarykey:
                return "SQLITE_CONSTRAINT_PRIMARYKEY"
            case .unique:
                return "SQLITE_CONSTRAINT_UNIQUE"

    def write_to(self, mut writer: Some[Writer]) -> None:
        """Escribe el nombre simbólico del código extendido.

        Args:
            writer: Gestor de salida de texto destino.
        """
        writer.write(self.name())


enum StorageClass(Writable):
    """Clases de almacenamiento de una columna SQLite (``sqlite3_column_type``).
    """

    case integer
    case float
    case text
    case blob
    case null

    @inline(.always)
    def to_int(self) -> Int32:
        """Convierte la clase de almacenamiento a su valor entero.

        Returns:
            Valor ``SQLITE_INTEGER``..``SQLITE_NULL``.
        """
        match self:
            case .integer:
                return 1
            case .float:
                return 2
            case .text:
                return 3
            case .blob:
                return 4
            case .null:
                return 5

    @staticmethod
    def from_int(value: Int32) -> Optional[Self]:
        """Convierte un entero de ``sqlite3_column_type`` a ``StorageClass``.

        Args:
            value: Valor devuelto por ``sqlite3_column_type``.

        Returns:
            Clase enum si es conocida; ``None`` si no.
        """
        match value:
            case 1:
                return StorageClass.integer
            case 2:
                return StorageClass.float
            case 3:
                return StorageClass.text
            case 4:
                return StorageClass.blob
            case 5:
                return StorageClass.null
            case _:
                return None

    @staticmethod
    def is_valid(value: Int32) -> Bool:
        """Indica si un entero es una clase de almacenamiento válida.

        Args:
            value: Valor candidato.

        Returns:
            ``True`` si ``from_int(value)`` existe.
        """
        if case .some(_) = StorageClass.from_int(value):
            return True
        return False

    @staticmethod
    @inline(.always)
    def is_integer(value: Int32) -> Bool:
        """Compara un valor crudo con ``SQLITE_INTEGER``.

        Args:
            value: Valor de ``sqlite3_column_type``.

        Returns:
            ``True`` para enteros.
        """
        return value == StorageClass.integer.to_int()

    @staticmethod
    @inline(.always)
    def is_float(value: Int32) -> Bool:
        """Compara un valor crudo con ``SQLITE_FLOAT``.

        Args:
            value: Valor de ``sqlite3_column_type``.

        Returns:
            ``True`` para reales.
        """
        return value == StorageClass.float.to_int()

    @staticmethod
    @inline(.always)
    def is_text(value: Int32) -> Bool:
        """Compara un valor crudo con ``SQLITE_TEXT``.

        Args:
            value: Valor de ``sqlite3_column_type``.

        Returns:
            ``True`` para texto.
        """
        return value == StorageClass.text.to_int()

    @staticmethod
    @inline(.always)
    def is_blob(value: Int32) -> Bool:
        """Compara un valor crudo con ``SQLITE_BLOB``.

        Args:
            value: Valor de ``sqlite3_column_type``.

        Returns:
            ``True`` para blobs.
        """
        return value == StorageClass.blob.to_int()

    @staticmethod
    @inline(.always)
    def is_null(value: Int32) -> Bool:
        """Compara un valor crudo con ``SQLITE_NULL``.

        Args:
            value: Valor de ``sqlite3_column_type``.

        Returns:
            ``True`` para NULL.
        """
        return value == StorageClass.null.to_int()

    def name(self) -> StaticString:
        """Devuelve el nombre textual de la clase.

        Returns:
            ``"INTEGER"``, ``"FLOAT"``, ``"TEXT"``, ``"BLOB"`` o ``"NULL"``.
        """
        match self:
            case .integer:
                return "INTEGER"
            case .float:
                return "FLOAT"
            case .text:
                return "TEXT"
            case .blob:
                return "BLOB"
            case .null:
                return "NULL"

    def write_to(self, mut writer: Some[Writer]) -> None:
        """Escribe el nombre de la clase.

        Args:
            writer: Gestor de salida de texto destino.
        """
        writer.write(self.name())


enum OpenFlag(Writable):
    """Flags individuales de ``sqlite3_open_v2`` (un bit cada uno)."""

    case readonly
    case readwrite
    case create
    case uri
    case memory
    case nomutex
    case fullmutex
    case sharedcache
    case privatecache

    @inline(.always)
    def to_int(self) -> Int32:
        """Devuelve el bit ``SQLITE_OPEN_*`` del flag.

        Returns:
            Máscara de un solo bit.
        """
        match self:
            case .readonly:
                return 0x00000001
            case .readwrite:
                return 0x00000002
            case .create:
                return 0x00000004
            case .uri:
                return 0x00000040
            case .memory:
                return 0x00000080
            case .nomutex:
                return 0x00008000
            case .fullmutex:
                return 0x00010000
            case .sharedcache:
                return 0x00020000
            case .privatecache:
                return 0x00040000

    @staticmethod
    def from_int(value: Int32) -> Optional[Self]:
        """Convierte un bit exacto a ``OpenFlag``.

        Args:
            value: Máscara candidata de un solo bit.

        Returns:
            Flag enum si coincide con un bit conocido; ``None`` si no.
        """
        match value:
            case 0x00000001:
                return OpenFlag.readonly
            case 0x00000002:
                return OpenFlag.readwrite
            case 0x00000004:
                return OpenFlag.create
            case 0x00000040:
                return OpenFlag.uri
            case 0x00000080:
                return OpenFlag.memory
            case 0x00008000:
                return OpenFlag.nomutex
            case 0x00010000:
                return OpenFlag.fullmutex
            case 0x00020000:
                return OpenFlag.sharedcache
            case 0x00040000:
                return OpenFlag.privatecache
            case _:
                return None

    @staticmethod
    def is_valid(value: Int32) -> Bool:
        """Indica si un entero es un flag individual conocido.

        Args:
            value: Máscara candidata.

        Returns:
            ``True`` si ``from_int(value)`` existe.
        """
        if case .some(_) = OpenFlag.from_int(value):
            return True
        return False

    def name(self) -> StaticString:
        """Devuelve el nombre simbólico ``SQLITE_OPEN_*`` del flag.

        Returns:
            Nombre del flag.
        """
        match self:
            case .readonly:
                return "SQLITE_OPEN_READONLY"
            case .readwrite:
                return "SQLITE_OPEN_READWRITE"
            case .create:
                return "SQLITE_OPEN_CREATE"
            case .uri:
                return "SQLITE_OPEN_URI"
            case .memory:
                return "SQLITE_OPEN_MEMORY"
            case .nomutex:
                return "SQLITE_OPEN_NOMUTEX"
            case .fullmutex:
                return "SQLITE_OPEN_FULLMUTEX"
            case .sharedcache:
                return "SQLITE_OPEN_SHAREDCACHE"
            case .privatecache:
                return "SQLITE_OPEN_PRIVATECACHE"

    def write_to(self, mut writer: Some[Writer]) -> None:
        """Escribe el nombre simbólico del flag.

        Args:
            writer: Gestor de salida de texto destino.
        """
        writer.write(self.name())


comptime ALL_OPEN_FLAGS_MASK: Int32 = (
    OpenFlag.readonly.to_int()
    | OpenFlag.readwrite.to_int()
    | OpenFlag.create.to_int()
    | OpenFlag.uri.to_int()
    | OpenFlag.memory.to_int()
    | OpenFlag.nomutex.to_int()
    | OpenFlag.fullmutex.to_int()
    | OpenFlag.sharedcache.to_int()
    | OpenFlag.privatecache.to_int()
)
"""Combinación OR de todos los flags de apertura modelados."""


struct OpenFlags(Copyable, Movable, Writable):
    """Máscara de flags de apertura validada frente a ``OpenFlag``."""

    var bits: Int32

    def __init__(out self, bits: Int32 = 0):
        """Crea una máscara de flags a partir de bits crudos.

        Args:
            bits: Combinación OR de bits ``OpenFlag``.
        """
        self.bits = bits

    def with(self, flag: OpenFlag) -> Self:
        """Devuelve una máscara nueva con el flag activado.

        Args:
            flag: Flag a activar.

        Returns:
            Nueva máscara con ``flag`` presente.
        """
        return OpenFlags(self.bits | flag.to_int())

    def contains(self, flag: OpenFlag) -> Bool:
        """Indica si el flag está activo en la máscara.

        Args:
            flag: Flag a comprobar.

        Returns:
            ``True`` si todos los bits de ``flag`` están presentes.
        """
        var bit = flag.to_int()
        return (self.bits & bit) == bit

    def to_int(self) -> Int32:
        """Devuelve la máscara cruda para el ABI C.

        Returns:
            Combinación OR de bits ``SQLITE_OPEN_*``.
        """
        return self.bits

    def is_valid(self) -> Bool:
        """Valida que la máscara solo use bits definidos en ``OpenFlag``.

        Returns:
            ``True`` si no hay bits desconocidos ni valores negativos.
        """
        return OpenFlags.is_valid(self.bits)

    @staticmethod
    def from_int(value: Int32) -> Optional[Self]:
        """Valida y convierte una máscara cruda a ``OpenFlags``.

        Args:
            value: Máscara candidata.

        Returns:
            ``OpenFlags`` si todos sus bits son flags conocidos; ``None`` si no.
        """
        if value < 0:
            return None
        if (value & ~ALL_OPEN_FLAGS_MASK) != 0:
            return None
        return OpenFlags(value)

    @staticmethod
    def is_valid(value: Int32) -> Bool:
        """Indica si una máscara cruda solo usa flags conocidos.

        Args:
            value: Máscara candidata.

        Returns:
            ``True`` si ``from_int(value)`` existe.
        """
        if case .some(_) = OpenFlags.from_int(value):
            return True
        return False

    def write_to(self, mut writer: Some[Writer]) -> None:
        """Escribe la máscara en forma legible.

        Args:
            writer: Gestor de salida de texto destino.
        """
        writer.write("OpenFlags(", self.bits, ")")
