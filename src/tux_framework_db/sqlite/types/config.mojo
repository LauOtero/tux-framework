"""Configuración de conexión SQLite: flags de apertura y PRAGMAs iniciales."""

from .codes import OpenFlag, OpenFlags


enum JournalMode(Writable):
    """Modo de diario de SQLite (``PRAGMA journal_mode``).

    El entero asignado por ``to_int`` sigue el orden de declaración de los
    casos (0..5) y se usa solo para serialización/validación; el valor en SQL
    se obtiene con ``sql()``.
    """

    case delete
    case truncate
    case persist
    case memory
    case wal
    case off

    def to_int(self) -> Int32:
        """Convierte el modo a su índice de enumeración.

        Returns:
            Entero 0..5 en orden de declaración.
        """
        match self:
            case .delete:
                return 0
            case .truncate:
                return 1
            case .persist:
                return 2
            case .memory:
                return 3
            case .wal:
                return 4
            case .off:
                return 5

    @staticmethod
    def from_int(value: Int32) -> Optional[Self]:
        """Convierte un índice entero a ``JournalMode``.

        Args:
            value: Entero 0..5.

        Returns:
            Modo correspondiente o ``None`` si está fuera de rango.
        """
        match value:
            case 0:
                return JournalMode.delete
            case 1:
                return JournalMode.truncate
            case 2:
                return JournalMode.persist
            case 3:
                return JournalMode.memory
            case 4:
                return JournalMode.wal
            case 5:
                return JournalMode.off
            case _:
                return None

    @staticmethod
    def is_valid(value: Int32) -> Bool:
        """Indica si un entero corresponde a un modo de diario válido.

        Args:
            value: Valor candidato.

        Returns:
            ``True`` si ``from_int(value)`` existe.
        """
        if case .some(_) = JournalMode.from_int(value):
            return True
        return False

    def name(self) -> StaticString:
        """Devuelve el nombre del modo para mensajes y depuración.

        Returns:
            Nombre en mayúsculas (p. ej. ``"WAL"``).
        """
        match self:
            case .delete:
                return "DELETE"
            case .truncate:
                return "TRUNCATE"
            case .persist:
                return "PERSIST"
            case .memory:
                return "MEMORY"
            case .wal:
                return "WAL"
            case .off:
                return "OFF"

    def sql(self) -> StaticString:
        """Devuelve el literal SQL del modo de diario.

        Returns:
            Nombre del modo en mayúsculas (``DELETE``, ``WAL``, ...).
        """
        return self.name()

    def write_to(self, mut writer: Some[Writer]) -> None:
        """Escribe el nombre del modo.

        Args:
            writer: Gestor de salida de texto destino.
        """
        writer.write(self.name())


enum Synchronous(Writable):
    """Política de sincronización a disco (``PRAGMA synchronous``).

    ``to_int`` coincide con los valores numéricos de SQLite (0..3).
    """

    case off
    case normal
    case full
    case extra

    def to_int(self) -> Int32:
        """Convierte la política a su valor numérico de ``PRAGMA synchronous``.

        Returns:
            Entero 0 (OFF) a 3 (EXTRA).
        """
        match self:
            case .off:
                return 0
            case .normal:
                return 1
            case .full:
                return 2
            case .extra:
                return 3

    @staticmethod
    def from_int(value: Int32) -> Optional[Self]:
        """Convierte un valor de ``PRAGMA synchronous`` a ``Synchronous``.

        Args:
            value: Entero 0..3.

        Returns:
            Política correspondiente o ``None`` si está fuera de rango.
        """
        match value:
            case 0:
                return Synchronous.off
            case 1:
                return Synchronous.normal
            case 2:
                return Synchronous.full
            case 3:
                return Synchronous.extra
            case _:
                return None

    @staticmethod
    def is_valid(value: Int32) -> Bool:
        """Indica si un entero corresponde a una política válida.

        Args:
            value: Valor candidato.

        Returns:
            ``True`` si ``from_int(value)`` existe.
        """
        if case .some(_) = Synchronous.from_int(value):
            return True
        return False

    def name(self) -> StaticString:
        """Devuelve el nombre de la política para mensajes y depuración.

        Returns:
            Nombre en mayúsculas (``OFF``, ``NORMAL``, ...).
        """
        match self:
            case .off:
                return "OFF"
            case .normal:
                return "NORMAL"
            case .full:
                return "FULL"
            case .extra:
                return "EXTRA"

    def sql(self) -> StaticString:
        """Devuelve el literal SQL de la política de sincronización.

        Returns:
            Nombre de la política en mayúsculas (``OFF``, ``NORMAL``, ...).
        """
        return self.name()

    def write_to(self, mut writer: Some[Writer]) -> None:
        """Escribe el nombre de la política.

        Args:
            writer: Gestor de salida de texto destino.
        """
        writer.write(self.name())


struct ConnectionConfig(Copyable, Movable):
    """Parámetros para abrir una conexión SQLite.

    Attributes:
        path: Ruta del fichero, ``":memory:"`` o URI ``file:`` si ``uri=True``.
        read_only: Abre en modo solo lectura.
        create: Crea el fichero si no existe (ignorado en solo lectura).
        uri: Interpreta ``path`` como URI de SQLite.
        no_mutex: Desactiva el mutex interno (un solo hilo por conexión).
        busy_timeout_ms: Espera ante bloqueos en milisegundos (0 desactiva).
        foreign_keys: Activa ``PRAGMA foreign_keys = ON`` al abrir.
        journal_mode: Modo de diario a aplicar, si se indica.
        synchronous: Política de sincronización a aplicar, si se indica.
        extended_result_codes: Habilita códigos de error extendidos.
    """

    var path: String
    var read_only: Bool
    var create: Bool
    var uri: Bool
    var no_mutex: Bool
    var busy_timeout_ms: Int
    var foreign_keys: Bool
    var journal_mode: Optional[JournalMode]
    var synchronous: Optional[Synchronous]
    var extended_result_codes: Bool

    def __init__(
        out self,
        path: String = ":memory:",
        *,
        read_only: Bool = False,
        create: Bool = True,
        uri: Bool = False,
        no_mutex: Bool = False,
        busy_timeout_ms: Int = 5000,
        foreign_keys: Bool = False,
        journal_mode: Optional[JournalMode] = None,
        synchronous: Optional[Synchronous] = None,
        extended_result_codes: Bool = True,
    ):
        """Crea una configuración de conexión.

        Args:
            path: Ruta del fichero o ``":memory:"``.
            read_only: Abre en solo lectura.
            create: Crea la base si no existe.
            uri: Interpreta ``path`` como URI.
            no_mutex: Desactiva el mutex interno de SQLite.
            busy_timeout_ms: Espera máxima ante bloqueos en milisegundos.
            foreign_keys: Activa las claves foráneas al abrir.
            journal_mode: Modo de diario opcional.
            synchronous: Política de sincronización opcional.
            extended_result_codes: Habilita códigos extendidos.
        """
        self.path = path
        self.read_only = read_only
        self.create = create
        self.uri = uri
        self.no_mutex = no_mutex
        self.busy_timeout_ms = busy_timeout_ms
        self.foreign_keys = foreign_keys
        self.journal_mode = journal_mode
        self.synchronous = synchronous
        self.extended_result_codes = extended_result_codes

    def open_flags(self) -> OpenFlags:
        """Calcula la máscara tipada de flags para ``sqlite3_open_v2``.

        Returns:
            ``OpenFlags`` combinando ``read_only``, ``create``, ``uri`` y
            ``no_mutex``.
        """
        var flags = OpenFlags()
        if self.read_only:
            flags = flags.with(OpenFlag.readonly)
        else:
            flags = flags.with(OpenFlag.readwrite)
        if not self.read_only and self.create:
            flags = flags.with(OpenFlag.create)
        if self.uri:
            flags = flags.with(OpenFlag.uri)
        if self.no_mutex:
            flags = flags.with(OpenFlag.nomutex)
        return flags^
