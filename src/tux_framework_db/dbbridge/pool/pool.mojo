"""Pool de conexiones portable, thread-safe y con ``Lease`` RAII (T-205).

Un único pool soporta SQLite, PostgreSQL y MariaDB/MySQL sobre la fachada
``Connection`` de DBBridge:

- exclusión y espera con ``tux_framework.threads`` (``Mutex``/``CondVar``),
  con espera temporizada (``acquire_timeout_ms``) usando ``TscClock``;
- ``Lease`` RAII (``with pool.lease() as lease:``) que devuelve la conexión al
  terminar el ámbito, y ``PoolRef`` copiable para repartir el pool entre
  hilos;
- validación en la adquisición (``is_open``/``ping``), descarte de conexiones
  muertas con cuarentena contable y reconexión automática en la siguiente
  adquisición (failover);
- métricas de latencia de adquisición con ``DbMetrics`` (``LatencyHistogram``
  de ``rt/fastclock``) y trazas por ``Logger`` con ``would_emit()`` (sin SQL
  ni credenciales);
- sin asignación en la ruta de espera: la cola de espera es el propio
  ``CondVar`` y los contadores viven en un ``ArcPointer`` compartido.
"""

from std.ffi import _Global
from std.memory import ArcPointer

from contracts.logging import LogLevel
from tux_framework.rt.fastclock import read_tsc
from tux_framework.sys.log import Logger
from tux_framework.threads import CondVar, Mutex, MutexRef

from ..connection import Connection, connect
from ..core.config import EngineConfig
from ..core.metrics import DbMetrics, db_clock, db_now_ms
from ..core.types import DbError, DbErrorKind


def _make_logger() -> Logger:
    return Logger("dbbridge.pool", LogLevel.info)


comptime _POOL_LOGGER = _Global["dbbridge_pool_logger", _make_logger]


def _log_debug(message: StaticString):
    """Emite un mensaje DEBUG si el nivel configurado lo permite.

    Comprueba ``would_emit`` antes de construir el ``String`` del mensaje; el
    ``Logger`` vive en un global de proceso para no asignar en cada llamada.
    """
    try:
        var log = _POOL_LOGGER.get_or_create_ptr()[].copy()
        if log.would_emit(LogLevel.debug):
            log.debug(String(message))
    except:
        pass


struct PoolConfig(Copyable, Movable):
    """Parámetros de configuración del pool.

    Attributes:
        max_size: Número máximo de conexiones vivas gestionadas.
        validate_on_acquire: Si es ``True``, comprueba con ``ping()`` que una
            conexión ociosa sigue respondiendo antes de entregarla.
        acquire_timeout_ms: Espera máxima en ms cuando el pool está agotado
            (``0`` = fallo inmediato con ``DbErrorKind.timeout``).
    """

    var max_size: Int
    """Número máximo de conexiones vivas gestionadas por el pool."""

    var validate_on_acquire: Bool
    """Comprueba con ``ping()`` cada conexión ociosa antes de prestarla."""

    var acquire_timeout_ms: Int
    """Espera máxima en milisegundos al agotarse el pool (0 = inmediata)."""

    def __init__(
        out self,
        max_size: Int = 4,
        validate_on_acquire: Bool = False,
        acquire_timeout_ms: Int = 0,
    ):
        """Crea la configuración del pool.

        Args:
            max_size: Máximo de conexiones simultáneas (>= 1).
            validate_on_acquire: Valida la conexión ociosa con un ``ping``.
            acquire_timeout_ms: Espera máxima en ms cuando está agotado.
        """
        self.max_size = max_size if max_size > 0 else 1
        self.validate_on_acquire = validate_on_acquire
        self.acquire_timeout_ms = (
            acquire_timeout_ms if acquire_timeout_ms > 0 else 0
        )


struct PoolStats(Copyable, Movable):
    """Contadores acumulados del pool de conexiones.

    Attributes:
        max_size: Límite configurado de conexiones vivas.
        idle: Conexiones ociosas disponibles.
        created: Conexiones vivas creadas por el pool.
        total_acquires: Préstamos entregados.
        total_releases: Devoluciones recibidas.
        total_created: Conexiones abiertas desde la creación del pool.
        total_discarded: Conexiones cerradas o descartadas por el pool.
    """

    var max_size: Int
    var idle: Int
    var created: Int
    var total_acquires: Int64
    var total_releases: Int64
    var total_created: Int64
    var total_discarded: Int64

    def __init__(
        out self,
        max_size: Int = 0,
        idle: Int = 0,
        created: Int = 0,
        total_acquires: Int64 = 0,
        total_releases: Int64 = 0,
        total_created: Int64 = 0,
        total_discarded: Int64 = 0,
    ):
        """Crea una instantánea de estadísticas del pool.

        Args:
            max_size: Límite configurado.
            idle: Conexiones ociosas.
            created: Conexiones vivas.
            total_acquires: Préstamos entregados.
            total_releases: Devoluciones recibidas.
            total_created: Conexiones abiertas.
            total_discarded: Conexiones descartadas.
        """
        self.max_size = max_size
        self.idle = idle
        self.created = created
        self.total_acquires = total_acquires
        self.total_releases = total_releases
        self.total_created = total_created
        self.total_discarded = total_discarded


struct _PoolState(Movable):
    """Estado compartido entre ``Pool``, ``PoolRef`` y ``Lease``.

    Vive en un ``ArcPointer`` para que un ``Lease`` pueda devolver la conexión
    aunque el valor ``Pool`` ya haya sido destruido.
    """

    var mutex: Mutex
    var cond: CondVar
    var config: EngineConfig
    var max_size: Int
    var validate_on_acquire: Bool
    var acquire_timeout_ms: Int
    var idle: List[Connection]
    var created: Int
    var closed: Bool
    var total_acquires: Int64
    var total_releases: Int64
    var total_created: Int64
    var total_discarded: Int64
    var acquire_metrics: DbMetrics

    def __init__(
        out self, config: EngineConfig, pool: PoolConfig
    ) raises:
        self.mutex = Mutex()
        self.cond = CondVar()
        self.config = config.copy()
        self.max_size = pool.max_size
        self.validate_on_acquire = pool.validate_on_acquire
        self.acquire_timeout_ms = pool.acquire_timeout_ms
        self.idle = List[Connection]()
        self.created = 0
        self.closed = False
        self.total_acquires = 0
        self.total_releases = 0
        self.total_created = 0
        self.total_discarded = 0
        self.acquire_metrics = DbMetrics()


def _lock(state: ArcPointer[_PoolState]) -> MutexRef:
    """Toma el mutex del estado compartido y devuelve la vista para soltarlo."""
    var view = MutexRef.at(state[].mutex.address())
    view.lock()
    return view


def _closed_error() -> DbError:
    return DbError(DbErrorKind.connection, "dbbridge: el pool está cerrado")


def _exhausted_error(max_size: Int) -> DbError:
    return DbError(
        DbErrorKind.timeout,
        "dbbridge: pool agotado (max_size=" + String(max_size) + ")",
    )


def _reusable(state: ArcPointer[_PoolState], conn: Connection) -> Bool:
    """Decide si una conexión está en condiciones de volver a prestarse."""
    if not conn.is_open():
        return False
    if state[].validate_on_acquire:
        return conn.ping()
    return True


def _finish_acquire(
    state: ArcPointer[_PoolState],
    var conn: Connection,
    start_tsc: UInt64,
    created_new: Bool,
) raises DbError -> Connection:
    """Cuenta el préstamo y registra su latencia bajo el mutex."""
    var view = _lock(state)
    state[].total_acquires += 1
    if created_new:
        state[].total_created += 1
    state[].acquire_metrics.record_ns(
        db_clock().delta_ns(start_tsc, read_tsc())
    )
    view.unlock()
    return conn^


def _acquire(state: ArcPointer[_PoolState]) raises DbError -> Connection:
    """Obtiene una conexión ociosa, abre una nueva o espera con plazo."""
    var timeout_ms = state[].acquire_timeout_ms
    var deadline = db_now_ms() + timeout_ms if timeout_ms > 0 else 0
    var start_tsc = read_tsc()
    var view = _lock(state)
    while True:
        if state[].closed:
            view.unlock()
            raise _closed_error()

        if len(state[].idle) > 0:
            var conn = state[].idle.pop()
            var validate = state[].validate_on_acquire
            view.unlock()
            var healthy = conn.is_open()
            if healthy and validate:
                healthy = conn.ping()
            if healthy:
                return _finish_acquire(state, conn^, start_tsc, False)
            # Conexión ociosa muerta: se cierra fuera del lock y se repone cupo.
            conn.close()
            var dropped = _lock(state)
            state[].total_discarded += 1
            if state[].created > 0:
                state[].created -= 1
            state[].cond.signal()
            dropped.unlock()
            _log_debug("dbbridge.pool: conexión ociosa muerta descartada")
            view = _lock(state)
            continue

        if state[].created < state[].max_size:
            # Reservar el cupo antes de conectar para no exceder max_size.
            state[].created += 1
            var cfg = state[].config.copy()
            view.unlock()
            var conn: Connection
            try:
                conn = connect(cfg)
            except e:
                var rolled = _lock(state)
                state[].created -= 1
                rolled.unlock()
                raise e.copy()
            return _finish_acquire(state, conn^, start_tsc, True)

        if timeout_ms <= 0 or db_now_ms() >= deadline:
            view.unlock()
            raise _exhausted_error(state[].max_size)

        var remaining = deadline - db_now_ms()
        if remaining < 1:
            remaining = 1
        state[].cond.timed_wait(view, remaining)


def _release(
    state: ArcPointer[_PoolState], var conn: Connection, reusable: Bool
):
    """Devuelve la conexión al pool o la descarta (cerrando fuera del lock)."""
    var doomed = List[Connection]()
    var view = _lock(state)
    state[].total_releases += 1
    if reusable and not state[].closed:
        state[].idle.append(conn^)
    else:
        state[].total_discarded += 1
        if state[].created > 0:
            state[].created -= 1
        doomed.append(conn^)
    state[].cond.signal()
    view.unlock()
    while len(doomed) > 0:
        var c = doomed.pop()
        c.close()


def _release_conn(state: ArcPointer[_PoolState], var conn: Connection):
    """Calcula la salud antes de mover la conexión y la libera."""
    var reusable = _reusable(state, conn)
    _release(state, conn^, reusable)


def _close(state: ArcPointer[_PoolState]):
    """Cierra todas las conexiones ociosas y rechaza futuras adquisiciones."""
    var doomed = List[Connection]()
    var view = _lock(state)
    state[].closed = True
    while len(state[].idle) > 0:
        doomed.append(state[].idle.pop())
    var n = len(doomed)
    state[].total_discarded += Int64(n)
    if state[].created >= n:
        state[].created -= n
    else:
        state[].created = 0
    state[].cond.broadcast()
    view.unlock()
    _log_debug("dbbridge.pool: pool cerrado")
    while len(doomed) > 0:
        var c = doomed.pop()
        c.close()


def _stats(state: ArcPointer[_PoolState]) -> PoolStats:
    var view = _lock(state)
    var out = PoolStats(
        state[].max_size,
        len(state[].idle),
        state[].created,
        state[].total_acquires,
        state[].total_releases,
        state[].total_created,
        state[].total_discarded,
    )
    view.unlock()
    return out^


def _idle_count(state: ArcPointer[_PoolState]) -> Int:
    var view = _lock(state)
    var n = len(state[].idle)
    view.unlock()
    return n


def _created_count(state: ArcPointer[_PoolState]) -> Int:
    var view = _lock(state)
    var n = state[].created
    view.unlock()
    return n


def _acquire_metrics(state: ArcPointer[_PoolState]) -> DbMetrics:
    var view = _lock(state)
    var m = state[].acquire_metrics.copy()
    view.unlock()
    return m^


struct Lease(Movable):
    """Préstamo RAII de una conexión al pool.

    Se destruye al salir del bloque ``with`` y devuelve la conexión al pool
    (o la descarta si murió). Ejemplo::

        with pool.lease() as lease:
            _ = lease.connection().execute("SELECT 1")
    """

    var _state: ArcPointer[_PoolState]
    var _conn: Connection

    def __init__(
        out self, state: ArcPointer[_PoolState], var conn: Connection
    ):
        self._state = state
        self._conn = conn^

    def __enter__(deinit self) -> Self:
        """Transfiere el préstamo al bloque ``with``."""
        return self^

    def __deinit__(deinit self):
        """Devuelve o descarta la conexión al terminar el ámbito."""
        var state = self._state
        _release_conn(state, self._conn^)

    def connection(mut self) -> ref[origin_of(self._conn)] Connection:
        """Referencia mutable a la conexión prestada."""
        return self._conn


@fieldwise_init
struct PoolRef(Copyable, ImplicitlyCopyable, Movable):
    """Handle copiable del pool para repartir entre hilos."""

    var _state: ArcPointer[_PoolState]

    def acquire(self) raises DbError -> Connection:
        """Obtiene una conexión. Véase ``Pool.acquire``."""
        return _acquire(self._state)

    def lease(self) raises DbError -> Lease:
        """Obtiene un préstamo RAII. Véase ``Pool.lease``."""
        var conn = _acquire(self._state)
        return Lease(self._state, conn^)

    def release(self, var conn: Connection):
        """Devuelve una conexión. Véase ``Pool.release``."""
        _release_conn(self._state, conn^)

    def stats(self) -> PoolStats:
        """Instantánea de contadores coherente con la concurrencia."""
        return _stats(self._state)

    def acquire_metrics(self) -> DbMetrics:
        """Histograma de latencias de adquisición."""
        return _acquire_metrics(self._state)


struct Pool(Movable):
    """Pool de conexiones portable y thread-safe para DBBridge."""

    var _state: ArcPointer[_PoolState]

    def __init__(
        out self, config: EngineConfig, pool: PoolConfig = PoolConfig()
    ) raises DbError:
        """Crea un pool vacío (las conexiones se abren al hacer ``acquire``).

        Args:
            config: Configuración de conexión a reutilizar.
            pool: Política del pool.

        Raises:
            DbError: Si no se pudo inicializar el mutex o el condvar.
        """
        try:
            self._state = ArcPointer(_PoolState(config, pool))
        except e:
            raise DbError(
                DbErrorKind.connection,
                (
                    "dbbridge: no se pudo inicializar el pool (mutex/condvar): "
                    + String(e)
                ),
            )

    def acquire(mut self) raises DbError -> Connection:
        """Obtiene una conexión ociosa, abre una nueva o espera con plazo.

        Returns:
            Conexión prestada al llamador.

        Raises:
            DbError: Si el pool está cerrado, agotado o la conexión falla.
        """
        return _acquire(self._state)

    def lease(mut self) raises DbError -> Lease:
        """Obtiene un préstamo RAII (``with pool.lease() as lease:``)."""
        var conn = _acquire(self._state)
        return Lease(self._state, conn^)

    def release(mut self, var conn: Connection) -> None:
        """Devuelve una conexión al pool o la descarta.

        Args:
            conn: Conexión previamente adquirida.
        """
        _release_conn(self._state, conn^)

    def close(mut self) -> None:
        """Cierra todas las conexiones ociosas y marca el pool como cerrado."""
        _close(self._state)

    def idle_count(self) -> Int:
        """Número de conexiones ociosas disponibles.

        Returns:
            Cantidad de conexiones en la lista de ociosas.
        """
        return _idle_count(self._state)

    def created_count(self) -> Int:
        """Número de conexiones creadas y vivas.

        Returns:
            Contador de conexiones abiertas por el pool.
        """
        return _created_count(self._state)

    def stats(self) -> PoolStats:
        """Devuelve una instantánea de las estadísticas del pool.

        Returns:
            Contadores de uso, creación y descarte de conexiones.
        """
        return _stats(self._state)

    def ref(self) -> PoolRef:
        """Handle copiable del pool para hilos trabajadores."""
        return PoolRef(self._state)

    def acquire_metrics(self) -> DbMetrics:
        """Histograma de latencias de adquisición (p50/p99/WCET)."""
        return _acquire_metrics(self._state)
