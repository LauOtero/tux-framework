"""Opciones portables de consulta para DBBridge."""


struct QueryOptions(Copyable, Movable):
    """Opciones de materialización de una consulta portable.

    Attributes:
        max_rows: Número máximo de filas devueltas; ``0`` significa sin límite.
            El límite se aplica al acotar el ``Result`` ya materializado.
        timeout_ms: Tiempo máximo de ejecución en milisegundos (``0`` = sin
            límite). En SQLite y PostgreSQL un hilo temporizador cancela la
            consulta al vencer; en MariaDB/MySQL se ignora (use los timeouts
            de red de ``EngineConfig``).
    """

    var max_rows: Int
    """Máximo de filas devueltas (``0`` = sin límite)."""

    var timeout_ms: Int
    """Tiempo máximo de ejecución en milisegundos (``0`` = sin límite)."""

    def __init__(out self, max_rows: Int = 0, timeout_ms: Int = 0):
        """Crea opciones de consulta.

        Args:
            max_rows: Límite de filas devueltas (``0`` = sin límite).
            timeout_ms: Timeout de ejecución en ms (``0`` = sin límite).
        """
        self.max_rows = max_rows if max_rows > 0 else 0
        self.timeout_ms = timeout_ms if timeout_ms > 0 else 0


struct RetryPolicy(Copyable, Movable):
    """Política acotada de reintentos con backoff exponencial (T-207).

    Solo se reintentan errores ``is_retryable()`` (``timeout``/``deadlock``)
    y, si ``retry_connection`` es ``True``, también los de conexión. Las
    escrituras no son idempotentes por defecto: para reintentar escrituras
    ante errores de conexión hay que habilitar ``retry_connection`` de forma
    consciente (documentado en el manual).

    Attributes:
        max_attempts: Intentos totales (1 = sin reintentos).
        base_delay_ns: Espera inicial antes del primer reintento.
        max_delay_ns: Tope del backoff exponencial.
        retry_connection: Reintentar también errores ``connection``.
    """

    var max_attempts: Int
    """Intentos totales (``1`` = sin reintentos)."""

    var base_delay_ns: UInt64
    """Espera inicial en nanosegundos antes del primer reintento."""

    var max_delay_ns: UInt64
    """Tope del backoff exponencial en nanosegundos."""

    var retry_connection: Bool
    """Reintentar también errores de conexión (escrituras no idempotentes)."""

    def __init__(
        out self,
        max_attempts: Int = 1,
        base_delay_ns: UInt64 = 200_000,
        max_delay_ns: UInt64 = 2_000_000,
        retry_connection: Bool = False,
    ):
        """Crea una política de reintentos.

        Args:
            max_attempts: Intentos totales (>= 1).
            base_delay_ns: Espera inicial en ns.
            max_delay_ns: Tope del backoff en ns.
            retry_connection: Reintentar errores de conexión.
        """
        self.max_attempts = max_attempts if max_attempts > 1 else 1
        self.base_delay_ns = base_delay_ns
        self.max_delay_ns = (
            max_delay_ns if max_delay_ns >= base_delay_ns else base_delay_ns
        )
        self.retry_connection = retry_connection

    def enabled(self) -> Bool:
        """Indica si la política permite algún reintento."""
        return self.max_attempts > 1

    def delay_ns(self, attempt: Int) -> UInt64:
        """Backoff exponencial acotado para ``attempt`` (1..max_attempts-1).

        Args:
            attempt: Número del intento fallido (1 = primero).

        Returns:
            Espera en nanosegundos sin desbordamiento.
        """
        var delay = self.base_delay_ns
        var steps = attempt - 1
        if steps < 0:
            steps = 0
        if steps > 24:
            steps = 24
        for _ in range(steps):
            if delay >= self.max_delay_ns:
                break
            delay *= 2
        return delay if delay <= self.max_delay_ns else self.max_delay_ns
