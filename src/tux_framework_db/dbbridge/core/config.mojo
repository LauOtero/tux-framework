"""Configuración de conexión portable de DBBridge.

``EngineConfig`` transporta el motor deseado (o ``None`` para autodetección),
la URI/DSN o campos tipados. Los adaptadores traducen esta configuración a la
configuración nativa de cada librería cliente.
"""

from .dialect import redact_dsn
from .types import Backend


struct EngineConfig(Copyable, Movable, Writable):
    """Parámetros de apertura de una conexión, independientes del motor."""

    var backend: Optional[Backend]
    """Motor explícito; ``None`` activa la autodetección."""

    var dsn: String
    """URI de conexión o ruta de fichero SQLite."""

    var host: String
    """Servidor destino para configuración tipada."""

    var port: Int
    """Puerto TCP (``0`` usa el puerto por defecto del motor)."""

    var user: String
    """Usuario de base de datos."""

    var password: String
    """Contraseña de base de datos."""

    var database: String
    """Base de datos o fichero SQLite."""

    var unix_socket: String
    """Ruta del socket Unix para MariaDB/MySQL."""

    var connect_timeout: Int
    """Timeout de conexión en segundos."""

    var read_timeout: Int
    """Timeout de lectura de red en segundos (0 = sin límite)."""

    var write_timeout: Int
    """Timeout de escritura de red en segundos (0 = sin límite)."""

    def __init__(
        out self,
        *,
        backend: Optional[Backend] = None,
        dsn: String = "",
        host: String = "localhost",
        port: Int = 0,
        user: String = "",
        password: String = "",
        database: String = "",
        unix_socket: String = "",
        connect_timeout: Int = 10,
        read_timeout: Int = 0,
        write_timeout: Int = 0,
    ):
        """Construye una configuración de conexión.

        Args:
            backend: Motor explícito o ``None`` para autodetección.
            dsn: URI de conexión o ruta SQLite.
            host: Servidor.
            port: Puerto (``0`` = por defecto del motor).
            user: Usuario.
            password: Contraseña.
            database: Base de datos o fichero SQLite.
            unix_socket: Socket Unix.
            connect_timeout: Timeout en segundos.
            read_timeout: Timeout de lectura en segundos (0 = sin límite).
            write_timeout: Timeout de escritura en segundos (0 = sin límite).
        """
        self.backend = backend
        self.dsn = dsn
        self.host = host
        self.port = port
        self.user = user
        self.password = password
        self.database = database
        self.unix_socket = unix_socket
        self.connect_timeout = connect_timeout
        self.read_timeout = read_timeout
        self.write_timeout = write_timeout

    @staticmethod
    def for_sqlite(path: StringSpan = ":memory:") -> Self:
        """Configura una conexión SQLite.

        Args:
            path: Ruta del fichero o ``":memory:"``.

        Returns:
            Configuración con motor SQLite explícito.
        """
        return Self(backend=Backend.sqlite, dsn=String(path))

    @staticmethod
    def for_postgres(dsn: String) -> Self:
        """Configura una conexión PostgreSQL explícita.

        Args:
            dsn: URI o conninfo de libpq.

        Returns:
            Configuración con motor PostgreSQL explícito.
        """
        return Self(backend=Backend.postgres, dsn=dsn)

    @staticmethod
    def for_mysql(dsn: String) -> Self:
        """Configura una conexión MariaDB/MySQL explícita.

        Args:
            dsn: URI ``mysql://`` o ``mariadb://``.

        Returns:
            Configuración con motor MariaDB/MySQL explícito.
        """
        return Self(backend=Backend.mysql, dsn=dsn)

    @staticmethod
    def auto(dsn: StringSpan = "") -> Self:
        """Configura una conexión con detección automática de motor.

        Args:
            dsn: URI opcional; su esquema puede determinar el motor.

        Returns:
            Configuración con ``backend=None``.
        """
        return Self(backend=None, dsn=String(dsn))

    def with_backend(var self, backend: Backend) -> Self:
        """Fija un motor explícito.

        Args:
            backend: Motor a seleccionar.

        Returns:
            La propia configuración modificada.
        """
        self.backend = backend
        return self^

    def with_credentials(var self, user: String, password: String) -> Self:
        """Fija usuario y contraseña.

        Args:
            user: Usuario.
            password: Contraseña.

        Returns:
            La propia configuración modificada.
        """
        self.user = user.copy()
        self.password = password.copy()
        return self^

    def redacted_dsn(self) -> String:
        """Devuelve el DSN con la contraseña oculta para logs.

        Returns:
            URI con ``***`` en la contraseña si estaba presente.
        """
        return redact_dsn(self.dsn)

    def write_to(self, mut writer: Some[Writer]):
        """Escribe un resumen seguro de la configuración.

        Args:
            writer: Destino de texto.
        """
        writer.write("EngineConfig(backend=")
        if case .some(b) = self.backend:
            writer.write(b.name())
        else:
            writer.write("auto")
        if self.dsn.byte_length() > 0:
            writer.write(", dsn=", self.redacted_dsn())
        if self.host.byte_length() > 0 and self.dsn.byte_length() == 0:
            writer.write(", host=", self.host)
            if self.port > 0:
                writer.write(", port=", self.port)
            if self.database.byte_length() > 0:
                writer.write(", database=", self.database)
        writer.write(")")
