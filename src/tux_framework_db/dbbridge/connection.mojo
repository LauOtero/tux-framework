"""Fachada pública uniforme de DBBridge: ``Connection`` y ``Transaction``.

Una misma API (``execute``, ``query``, ``insert``, ``update``, ``delete``,
``select``, ``begin``, metadatos) se despacha al adaptador del motor activo.
El código de aplicación no cambia al cambiar de motor: basta cambiar la
configuración o el DSN.
"""

from std.ffi import c_int, external_call
from std.memory import ArcPointer

from tux_framework.exec.event import Event
from tux_framework.exec.reactor import Reactor
from tux_framework.rt.fastclock import TscClock, read_tsc
from tux_framework.threads import OpaquePtr, ThreadHandle, opaque_ptr

from tux_framework_db.sqlite import (
    Connection as SqliteConnection,
    Transaction as SqliteTransaction,
    sqlite_version,
)
from tux_framework_db.postgres import (
    Connection as PostgresConnection,
    Transaction as PostgresTransaction,
)
from tux_framework_db.mariadb import (
    Connection as MariaConnection,
    Transaction as MariaTransaction,
)

from .core.config import EngineConfig
from .core.dialect import quote_identifier
from .core.metrics import DbMetrics, db_clock
from .core.options import QueryOptions, RetryPolicy
from .core.params import Params
from .core.result import Result
from .core.types import (
    Backend,
    DbError,
    DbErrorKind,
    IsolationLevel,
)

from .drivers.sqlite import (
    _begin as sqlite_begin,
    _execute as sqlite_execute,
    _open_connection as sqlite_open,
    _query as sqlite_query,
    _tx_commit as sqlite_tx_commit,
    _tx_execute as sqlite_tx_execute,
    _tx_is_active as sqlite_tx_is_active,
    _tx_query as sqlite_tx_query,
    _tx_release as sqlite_tx_release,
    _tx_rollback as sqlite_tx_rollback,
    _tx_rollback_to as sqlite_tx_rollback_to,
    _tx_savepoint as sqlite_tx_savepoint,
)
from .drivers.postgres import (
    _begin as postgres_begin,
    _execute as postgres_execute,
    _open_connection as postgres_open,
    _query as postgres_query,
    _tx_commit as postgres_tx_commit,
    _tx_execute as postgres_tx_execute,
    _tx_is_active as postgres_tx_is_active,
    _tx_query as postgres_tx_query,
    _tx_release as postgres_tx_release,
    _tx_rollback as postgres_tx_rollback,
    _tx_rollback_to as postgres_tx_rollback_to,
    _tx_savepoint as postgres_tx_savepoint,
)
from .drivers.postgres.adapter import _map_postgres_error
from .drivers.mariadb import (
    _begin as mysql_begin,
    _execute as mysql_execute,
    _open_connection as mysql_open,
    _query as mysql_query,
    _tx_commit as mysql_tx_commit,
    _tx_execute as mysql_tx_execute,
    _tx_is_active as mysql_tx_is_active,
    _tx_query as mysql_tx_query,
    _tx_release as mysql_tx_release,
    _tx_rollback as mysql_tx_rollback,
    _tx_rollback_to as mysql_tx_rollback_to,
    _tx_savepoint as mysql_tx_savepoint,
)
from .drivers.mariadb.adapter import _map_mariadb_error
from .ffi.detection import (
    available_backends,
    backend_from_env,
    detect_backend_from_dsn,
)


union _ConnImpl(Copyable, Movable):
    """Implementación concreta de una conexión (un caso por motor)."""

    case sqlite(ArcPointer[SqliteConnection])
    case postgres(ArcPointer[PostgresConnection])
    case mysql(ArcPointer[MariaConnection])


union _TxImpl(Copyable, Movable):
    """Implementación concreta de una transacción (un caso por motor)."""

    case sqlite(ArcPointer[SqliteTransaction])
    case postgres(ArcPointer[PostgresTransaction])
    case mysql(ArcPointer[MariaTransaction])


union _CancelTarget(Copyable, Movable):
    """Conexión sobre la que el hilo temporizador puede cancelar una consulta.
    """

    case none()
    case sqlite(ArcPointer[SqliteConnection])
    case postgres(ArcPointer[PostgresConnection])


@fieldwise_init
struct _CancelCtx(Copyable, Movable):
    """Contexto compartido entre el hilo principal y el temporizador."""

    var target: _CancelTarget
    var budget_cycles: UInt64
    var flag_addr: Int
    var clock: TscClock


def _timeout_thread(opaque: OpaquePtr) -> OpaquePtr:
    """Hilo temporizador: cancela la consulta si vence el plazo.

    Espera el flag de fin mediante ``Reactor.wait_flag`` (3 etapas: instantánea,
    micro-spin y aparcamiento) con presupuesto en ciclos y reloj ``TscClock``;
    no usa ``usleep`` ni contadores de sondeo.
    """
    var ctx_ptr = Pointer[_CancelCtx, MutUnsafeUntrackedOrigin](
        unsafe_from_address=Int(opaque)
    )
    var target = ctx_ptr[].target.copy()
    var flag_addr = ctx_ptr[].flag_addr
    var budget_cycles = ctx_ptr[].budget_cycles
    var clock = ctx_ptr[].clock
    var reactor = Reactor()
    var finished = reactor.wait_flag(
        flag_addr, budget_cycles, clock, allow_park=True
    )
    if not finished:
        match target:
            case .sqlite(c):
                try:
                    c[].interrupt()
                except:
                    pass
            case .postgres(c):
                _ = c[].cancel()
            case .none():
                pass
    return opaque


def _spawn_timeout(ctx_addr: Int) raises DbError -> ThreadHandle:
    """Arranca el hilo temporizador para ``ctx_addr``."""
    try:
        return ThreadHandle.spawn[_timeout_thread](opaque_ptr(ctx_addr))
    except e:
        raise DbError(
            DbErrorKind.connection,
            "dbbridge: no se pudo crear el hilo de timeout: " + String(e),
        )


def _should_retry(policy: RetryPolicy, err: DbError) -> Bool:
    """Decide si un error admite reintento según la política (T-207)."""
    if err.is_retryable():
        return True
    if policy.retry_connection and err.is_connection_error():
        return True
    return False


def _backoff_sleep(policy: RetryPolicy, attempt: Int):
    """Espera de backoff acotada antes del siguiente intento."""
    var ns = policy.delay_ns(attempt)
    if ns == 0:
        return
    var reactor = Reactor()
    reactor.park_ns(ns)


struct Transaction(Movable):
    """Transacción portable sobre el motor activo.

    Si se destruye sin ``commit()`` ni ``rollback()``, el guard del driver
    subyacente revierte la transacción.
    """

    var _impl: _TxImpl
    var _backend: Backend

    def __init__(out self, var impl: _TxImpl, backend: Backend):
        """Envuelve una transacción de driver.

        Args:
            impl: Transacción concreta del motor.
            backend: Motor al que pertenece.
        """
        self._impl = impl^
        self._backend = backend

    def backend(self) -> Backend:
        """Motor de la transacción.

        Returns:
            Motor activo.
        """
        return self._backend

    def is_active(self) -> Bool:
        """Indica si la transacción sigue abierta.

        Returns:
            ``True`` mientras la transacción no se haya confirmado ni revertido.
        """
        match self._impl:
            case .sqlite(tx):
                return sqlite_tx_is_active(tx)
            case .postgres(tx):
                return postgres_tx_is_active(tx)
            case .mysql(tx):
                return mysql_tx_is_active(tx)

    def execute(
        mut self, sql: StringSpan, params: Params = Params()
    ) raises DbError -> Int64:
        """Ejecuta una sentencia dentro de la transacción.

        Args:
            sql: SQL con marcadores ``?``.
            params: Parámetros posicionales.

        Returns:
            Filas afectadas.

        Raises:
            DbError: Si la transacción no está activa o SQL falla.
        """
        match self._impl:
            case .sqlite(tx):
                var (affected, _) = sqlite_tx_execute(tx, sql, params)
                return affected
            case .postgres(tx):
                var (affected, _) = postgres_tx_execute(tx, sql, params)
                return affected
            case .mysql(tx):
                var (affected, _) = mysql_tx_execute(tx, sql, params)
                return affected

    def query(
        mut self, sql: StringSpan, params: Params = Params()
    ) raises DbError -> Result:
        """Ejecuta una consulta dentro de la transacción.

        Args:
            sql: SQL con marcadores ``?``.
            params: Parámetros posicionales.

        Returns:
            Resultado materializado.

        Raises:
            DbError: Si la transacción no está activa o SQL falla.
        """
        match self._impl:
            case .sqlite(tx):
                return sqlite_tx_query(tx, sql, params)
            case .postgres(tx):
                return postgres_tx_query(tx, sql, params)
            case .mysql(tx):
                return mysql_tx_query(tx, sql, params)

    def commit(mut self) raises DbError:
        """Confirma la transacción.

        Raises:
            DbError: Si la transacción no está activa o el motor rechaza COMMIT.
        """
        match self._impl:
            case .sqlite(tx):
                sqlite_tx_commit(tx)
            case .postgres(tx):
                postgres_tx_commit(tx)
            case .mysql(tx):
                mysql_tx_commit(tx)

    def rollback(mut self) raises DbError:
        """Revierte la transacción.

        Raises:
            DbError: Si la transacción no está activa o el motor rechaza ROLLBACK.
        """
        match self._impl:
            case .sqlite(tx):
                sqlite_tx_rollback(tx)
            case .postgres(tx):
                postgres_tx_rollback(tx)
            case .mysql(tx):
                mysql_tx_rollback(tx)

    def savepoint(mut self, name: StringSpan) raises DbError:
        """Crea un savepoint con nombre ``name``.

        Args:
            name: Identificador del savepoint (``[A-Za-z0-9_]+``).

        Raises:
            DbError: Si la transacción está inactiva o el nombre es inválido.
        """
        match self._impl:
            case .sqlite(tx):
                sqlite_tx_savepoint(tx, name)
            case .postgres(tx):
                postgres_tx_savepoint(tx, name)
            case .mysql(tx):
                mysql_tx_savepoint(tx, name)

    def rollback_to(mut self, name: StringSpan) raises DbError:
        """Revierte hasta el savepoint ``name``.

        Args:
            name: Identificador del savepoint.

        Raises:
            DbError: Si la transacción está inactiva, el savepoint no existe
                o el motor rechaza la orden.
        """
        match self._impl:
            case .sqlite(tx):
                sqlite_tx_rollback_to(tx, name)
            case .postgres(tx):
                postgres_tx_rollback_to(tx, name)
            case .mysql(tx):
                mysql_tx_rollback_to(tx, name)

    def release(mut self, name: StringSpan) raises DbError:
        """Libera el savepoint ``name``.

        Args:
            name: Identificador del savepoint.

        Raises:
            DbError: Si la transacción está inactiva, el savepoint no existe
                o el motor rechaza la orden.
        """
        match self._impl:
            case .sqlite(tx):
                sqlite_tx_release(tx, name)
            case .postgres(tx):
                postgres_tx_release(tx, name)
            case .mysql(tx):
                mysql_tx_release(tx, name)

    def __enter__(deinit self) -> Self:
        """Transfiere el guard a un bloque ``with``.

        Returns:
            La propia transacción movida al bloque.
        """
        return self^


struct ConnectionStats(Copyable, Movable):
    """Contadores acumulados de una conexión portable.

    Attributes:
        statements: Sentencias ejecutadas con ``execute``/``insert``/
            ``update``/``delete``.
        queries: Consultas ejecutadas con ``query``/``select``.
        rows_returned: Filas materializadas por las consultas (antes de aplicar
            ``QueryOptions.max_rows``).
        errors: Errores capturados en ``execute`` o ``query``.
    """

    var statements: Int64
    var queries: Int64
    var rows_returned: Int64
    var errors: Int64

    def __init__(
        out self,
        statements: Int64 = 0,
        queries: Int64 = 0,
        rows_returned: Int64 = 0,
        errors: Int64 = 0,
    ):
        """Crea una instantánea de contadores.

        Args:
            statements: Sentencias ejecutadas.
            queries: Consultas ejecutadas.
            rows_returned: Filas materializadas.
            errors: Errores capturados.
        """
        self.statements = statements
        self.queries = queries
        self.rows_returned = rows_returned
        self.errors = errors


struct Connection(Movable):
    """Conexión portable a SQLite, PostgreSQL o MariaDB/MySQL."""

    var _impl: _ConnImpl
    var _backend: Backend
    var _last_error: Optional[DbError]
    var _last_insert_id: Optional[Int64]
    var _statements: Int64
    var _queries: Int64
    var _rows_returned: Int64
    var _errors: Int64
    var _metrics: DbMetrics
    var _metrics_enabled: Bool
    var _retry: RetryPolicy

    def __init__(out self, var impl: _ConnImpl, backend: Backend):
        """Envuelve una conexión de driver.

        Args:
            impl: Conexión concreta del motor.
            backend: Motor al que pertenece.
        """
        self._impl = impl^
        self._backend = backend
        self._last_error = None
        self._last_insert_id = None
        self._statements = 0
        self._queries = 0
        self._rows_returned = 0
        self._errors = 0
        self._metrics = DbMetrics()
        self._metrics_enabled = False
        self._retry = RetryPolicy()

    def set_retry_policy(mut self, policy: RetryPolicy) -> None:
        """Configura la política de reintentos de ``execute``/``query``.

        Args:
            policy: Política acotada; por defecto sin reintentos.
        """
        self._retry = policy.copy()

    def retry_policy(self) -> RetryPolicy:
        """Devuelve la política de reintentos vigente."""
        return self._retry.copy()

    def enable_metrics(mut self, enabled: Bool = True) -> None:
        """Activa o desactiva la instrumentación de latencias.

        Args:
            enabled: ``True`` para registrar latencias de cada operación.
        """
        self._metrics_enabled = enabled

    def metrics(self) -> DbMetrics:
        """Devuelve una instantánea del histograma de latencias."""
        return self._metrics.copy()

    def reset_metrics(mut self) -> None:
        """Vacía el histograma de latencias."""
        self._metrics = DbMetrics()

    @inline(.always)
    def _finish_timing(mut self, start_tsc: UInt64) -> None:
        """Registra la latencia transcurrida si las métricas están activas."""
        if self._metrics_enabled:
            self._metrics.record_ns(db_clock().delta_ns(start_tsc, read_tsc()))

    def backend(self) -> Backend:
        """Motor activo de la conexión.

        Returns:
            Motor con el que se abrió la conexión.
        """
        return self._backend

    def execute(
        mut self, sql: StringSpan, params: Params = Params()
    ) raises DbError -> Int64:
        """Ejecuta una sentencia y devuelve las filas afectadas.

        Args:
            sql: Sentencia SQL con marcadores ``?``.
            params: Parámetros posicionales.

        Returns:
            Filas afectadas por la sentencia.

        Raises:
            DbError: Si la sentencia es inválida o el motor la rechaza.
        """
        var attempt = 1
        while True:
            var start_tsc = UInt64(0)
            if self._metrics_enabled:
                start_tsc = read_tsc()
            try:
                var affected: Int64
                match self._impl:
                    case .sqlite(c):
                        var (a, ins) = sqlite_execute(c, sql, params)
                        self._last_insert_id = ins
                        affected = a
                    case .postgres(c):
                        var (a, ins) = postgres_execute(c, sql, params)
                        self._last_insert_id = ins
                        affected = a
                    case .mysql(c):
                        var (a, ins) = mysql_execute(c, sql, params)
                        self._last_insert_id = ins
                        affected = a
                self._statements += 1
                self._finish_timing(start_tsc)
                return affected
            except e:
                self._errors += 1
                self._finish_timing(start_tsc)
                self._last_error = Optional(e.copy())
                if attempt < self._retry.max_attempts and _should_retry(
                    self._retry, e
                ):
                    _backoff_sleep(self._retry, attempt)
                    attempt += 1
                    continue
                raise e.copy()

    def query(
        mut self, sql: StringSpan, params: Params = Params()
    ) raises DbError -> Result:
        """Ejecuta una consulta y devuelve las filas materializadas.

        Args:
            sql: Sentencia SQL con marcadores ``?``.
            params: Parámetros posicionales.

        Returns:
            Resultado materializado.

        Raises:
            DbError: Si la consulta falla.
        """
        var attempt = 1
        while True:
            var start_tsc = UInt64(0)
            if self._metrics_enabled:
                start_tsc = read_tsc()
            try:
                var res: Result
                match self._impl:
                    case .sqlite(c):
                        res = sqlite_query(c, sql, params)
                    case .postgres(c):
                        res = postgres_query(c, sql, params)
                    case .mysql(c):
                        res = mysql_query(c, sql, params)
                self._queries += 1
                self._rows_returned += Int64(res.row_count())
                self._finish_timing(start_tsc)
                return res^
            except e:
                self._errors += 1
                self._finish_timing(start_tsc)
                self._last_error = Optional(e.copy())
                if attempt < self._retry.max_attempts and _should_retry(
                    self._retry, e
                ):
                    _backoff_sleep(self._retry, attempt)
                    attempt += 1
                    continue
                raise e.copy()

    def _timeout_target(self) -> _CancelTarget:
        """Devuelve la conexión concreta para el temporizador de timeout."""
        match self._impl:
            case .sqlite(c):
                return _CancelTarget.sqlite(c)
            case .postgres(c):
                return _CancelTarget.postgres(c)
            case .mysql(_):
                return _CancelTarget.none()

    def query(
        mut self, sql: StringSpan, params: Params, options: QueryOptions
    ) raises DbError -> Result:
        """Ejecuta una consulta y aplica las opciones portables.

        ``timeout_ms`` usa un hilo temporizador que interrumpe la consulta
        (SQLite) o la cancela (PostgreSQL) al vencer el plazo. En MariaDB se
        ignora y se ejecuta sin plazo.

        Args:
            sql: Sentencia SQL con marcadores ``?``.
            params: Parámetros posicionales.
            options: Opciones de materialización (``max_rows``, ``timeout_ms``).

        Returns:
            Resultado materializado, acotado según ``options``.

        Raises:
            DbError: Si la consulta falla o se cancela por timeout.
        """
        if options.timeout_ms <= 0:
            var res = self.query(sql, params)
            if options.max_rows <= 0 or res.row_count() <= options.max_rows:
                return res^
            return res.limit_rows(options.max_rows)

        var target = self._timeout_target()
        if case .none() = target:
            var res = self.query(sql, params)
            if options.max_rows <= 0 or res.row_count() <= options.max_rows:
                return res^
            return res.limit_rows(options.max_rows)

        var flag = List[UInt32](length=1, fill=UInt32(0))
        var flag_addr = Int(flag.unsafe_ptr())
        var finished = Event.from_atomic_addr(flag_addr)
        var clock = db_clock()
        var budget_cycles = clock.ns_to_cycles(
            UInt64(options.timeout_ms) * UInt64(1_000_000)
        )
        var ctx = _CancelCtx(target.copy(), budget_cycles, flag_addr, clock)
        var ctx_addr = Int(Pointer(to=ctx))
        var handle = _spawn_timeout(ctx_addr)
        var res_opt: Optional[Result] = None
        var err_opt: Optional[DbError] = None
        try:
            res_opt = Optional(self.query(sql, params))
        except e:
            err_opt = Optional(e.copy())
        finished.record()
        try:
            handle.join()
        except:
            pass
        _ = ctx
        _ = flag
        if case .some(err) = err_opt:
            raise err.copy()
        var res = res_opt.value().copy()
        if options.max_rows <= 0 or res.row_count() <= options.max_rows:
            return res^
        return res.limit_rows(options.max_rows)

    def insert(
        mut self, sql: StringSpan, params: Params = Params()
    ) raises DbError -> Int64:
        """Operación CRUD de inserción (alias de ``execute``).

        Args:
            sql: Sentencia INSERT con marcadores ``?``.
            params: Parámetros posicionales.

        Returns:
            Filas afectadas.

        Raises:
            DbError: Si la sentencia falla.
        """
        return self.execute(sql, params)

    def update(
        mut self, sql: StringSpan, params: Params = Params()
    ) raises DbError -> Int64:
        """Operación CRUD de actualización (alias de ``execute``).

        Args:
            sql: Sentencia UPDATE con marcadores ``?``.
            params: Parámetros posicionales.

        Returns:
            Filas afectadas.

        Raises:
            DbError: Si la sentencia falla.
        """
        return self.execute(sql, params)

    def delete(
        mut self, sql: StringSpan, params: Params = Params()
    ) raises DbError -> Int64:
        """Operación CRUD de borrado (alias de ``execute``).

        Args:
            sql: Sentencia DELETE con marcadores ``?``.
            params: Parámetros posicionales.

        Returns:
            Filas afectadas.

        Raises:
            DbError: Si la sentencia falla.
        """
        return self.execute(sql, params)

    def select(
        mut self, sql: StringSpan, params: Params = Params()
    ) raises DbError -> Result:
        """Operación CRUD de lectura (alias de ``query``).

        Args:
            sql: Consulta SELECT con marcadores ``?``.
            params: Parámetros posicionales.

        Returns:
            Resultado materializado.

        Raises:
            DbError: Si la consulta falla.
        """
        return self.query(sql, params)

    def select(
        mut self, sql: StringSpan, params: Params, options: QueryOptions
    ) raises DbError -> Result:
        """Operación CRUD de lectura con opciones portables.

        Args:
            sql: Consulta SELECT con marcadores ``?``.
            params: Parámetros posicionales.
            options: Opciones de materialización (p. ej. ``max_rows``).

        Returns:
            Resultado materializado, acotado según ``options``.

        Raises:
            DbError: Si la consulta falla.
        """
        return self.query(sql, params, options)

    def execute_many(
        mut self, sql: StringSpan, batch: List[Params]
    ) raises DbError -> Int64:
        """Ejecuta ``sql`` una vez por cada fila de parámetros (lote portable).

        Reutiliza la caché de sentencias preparadas de cada motor en las
        ejecuciones repetidas, por lo que se comporta como un ``batch`` sin
        cambiar la semántica de errores: el primer fallo se propaga.

        Args:
            sql: Sentencia SQL con marcadores ``?``.
            batch: Lista de juegos de parámetros, uno por ejecución.

        Returns:
            Suma de filas afectadas por todas las ejecuciones.

        Raises:
            DbError: Si alguna ejecución falla.
        """
        var total: Int64 = 0
        for i in range(len(batch)):
            total += self.execute(sql, batch[i])
        return total

    def stats(self) -> ConnectionStats:
        """Devuelve una instantánea de los contadores de la conexión.

        Returns:
            Contadores acumulados de sentencias, consultas, filas y errores.
        """
        return ConnectionStats(
            self._statements,
            self._queries,
            self._rows_returned,
            self._errors,
        )

    def last_insert_id(self) -> Optional[Int64]:
        """Último identificador insertado, si el motor lo expone.

        SQLite y MariaDB/MySQL lo exponen; en PostgreSQL devuelve ``None``
        (use ``INSERT ... RETURNING``).

        Returns:
            Último id insertado o ``None``.
        """
        return self._last_insert_id

    def last_error(self) -> Optional[DbError]:
        """Último error estructurado de esta conexión, si existió.

        Returns:
            Copia del último ``DbError`` o ``None``.
        """
        if case .some(err) = self._last_error:
            return Optional(err.copy())
        return None

    def ping(self) -> Bool:
        """Comprueba si la conexión sigue utilizable.

        Returns:
            ``True`` si el motor responde; nunca lanza.
        """
        match self._impl:
            case .sqlite(c):
                try:
                    _ = c[].execute("SELECT 1")
                    return True
                except:
                    return False
            case .postgres(c):
                return c[].ping()
            case .mysql(c):
                return c[].ping()

    def is_open(self) -> Bool:
        """Indica si la conexión está abierta.

        Returns:
            ``True`` si el handle nativo sigue vivo.
        """
        match self._impl:
            case .sqlite(c):
                return not c[].is_closed()
            case .postgres(c):
                return c[].is_open()
            case .mysql(c):
                return c[].is_open()

    def close(mut self) -> None:
        """Cierra la conexión de forma idempotente."""
        match self._impl:
            case .sqlite(c):
                c[].close()
            case .postgres(c):
                c[].close()
            case .mysql(c):
                c[].close()

    def server_version(self) raises DbError -> String:
        """Devuelve la versión del motor o de la biblioteca cliente.

        Returns:
            Versión como texto.

        Raises:
            DbError: Si la conexión está cerrada o el motor falla.
        """
        match self._impl:
            case .sqlite(_):
                return sqlite_version()
            case .postgres(c):
                try:
                    return String(c[].server_version())
                except e:
                    raise _map_postgres_error(e)
            case .mysql(c):
                try:
                    return String(c[].server_version())
                except e:
                    raise _map_mariadb_error(e)

    def begin(mut self) raises DbError -> Transaction:
        """Inicia una transacción con aislamiento ``READ COMMITTED``.

        Returns:
            Transacción activa con RAII de rollback.

        Raises:
            DbError: Si no se puede iniciar la transacción.
        """
        return self.begin_with(IsolationLevel.read_committed)

    def begin_with(
        mut self, level: IsolationLevel
    ) raises DbError -> Transaction:
        """Inicia una transacción con el nivel de aislamiento indicado.

        SQLite acepta el nivel como mejor esfuerzo (su aislamiento es
        serializable por diseño).

        Args:
            level: Nivel de aislamiento portable.

        Returns:
            Transacción activa con RAII de rollback.

        Raises:
            DbError: Si no se puede iniciar la transacción.
        """
        match self._impl:
            case .sqlite(c):
                return Transaction(
                    _TxImpl.sqlite(sqlite_begin(c, level)), self._backend
                )
            case .postgres(c):
                return Transaction(
                    _TxImpl.postgres(postgres_begin(c, level)), self._backend
                )
            case .mysql(c):
                return Transaction(
                    _TxImpl.mysql(mysql_begin(c, level)), self._backend
                )

    def tables(mut self) raises DbError -> List[String]:
        """Lista las tablas visibles en la base (metadatos).

        Returns:
            Nombres de tabla ordenados.

        Raises:
            DbError: Si la consulta de metadatos falla.
        """
        match self._backend:
            case .sqlite:
                var res = self.query(
                    "SELECT name FROM sqlite_master WHERE type = 'table' "
                    "AND name NOT LIKE 'sqlite_%' ORDER BY name"
                )
                return _first_column(res)
            case .postgres:
                var res = self.query(
                    "SELECT table_name FROM information_schema.tables "
                    "WHERE table_schema = 'public' ORDER BY table_name"
                )
                return _first_column(res)
            case .mysql:
                var res = self.query(
                    "SELECT table_name FROM information_schema.tables "
                    "WHERE table_schema = DATABASE() ORDER BY table_name"
                )
                return _first_column(res)

    def table_columns(
        mut self, table: StringSpan
    ) raises DbError -> List[String]:
        """Lista las columnas de ``table`` (metadatos).

        Args:
            table: Nombre de la tabla.

        Returns:
            Nombres de columna en orden de definición.

        Raises:
            DbError: Si la consulta de metadatos falla.
        """
        match self._backend:
            case .sqlite:
                var quoted = quote_identifier(.sqlite, table)
                var res = self.query("PRAGMA table_info(" + quoted + ")")
                var idx = 1
                if case .some(i) = res.column_index("name"):
                    idx = i
                return _column_values(res, idx)
            case .postgres:
                var res = self.query(
                    (
                        "SELECT column_name FROM information_schema.columns "
                        "WHERE table_schema = 'public' AND table_name = ? "
                        "ORDER BY ordinal_position"
                    ),
                    Params().text(table),
                )
                return _first_column(res)
            case .mysql:
                var res = self.query(
                    (
                        "SELECT column_name FROM information_schema.columns "
                        "WHERE table_schema = DATABASE() AND table_name = ? "
                        "ORDER BY ordinal_position"
                    ),
                    Params().text(table),
                )
                return _first_column(res)


def _first_column(res: Result) raises DbError -> List[String]:
    """Extrae la primera columna de ``res`` como textos."""
    var out = List[String]()
    for i in range(res.row_count()):
        out.append(res.row(i).text(0))
    return out^


def _column_values(res: Result, col: Int) raises DbError -> List[String]:
    """Extrae la columna ``col`` de ``res`` como textos."""
    var out = List[String]()
    for i in range(res.row_count()):
        out.append(res.row(i).text(col))
    return out^


def resolve_backend(config: EngineConfig) raises DbError -> Backend:
    """Determina el motor a usar: explícito, DSN, entorno o autodetección.

    Args:
        config: Configuración de conexión.

    Returns:
        Motor seleccionado.

    Raises:
        DbError: Si no hay ningún motor disponible.
    """
    if case .some(b) = config.backend:
        return b
    if config.dsn.byte_length() > 0:
        if case .some(b) = detect_backend_from_dsn(StringSpan(config.dsn)):
            return b
    if case .some(b) = backend_from_env():
        return b
    var avail = available_backends()
    if len(avail) > 0:
        return avail[0]
    raise DbError(
        DbErrorKind.unknown,
        "dbbridge: no hay motores de base de datos disponibles",
    )


def connect(config: EngineConfig) raises DbError -> Connection:
    """Abre una conexión usando la selección explícita o automática.

    Args:
        config: Configuración (motor explícito o ``None`` para autodetectar).

    Returns:
        Conexión lista para usar.

    Raises:
        DbError: Si el motor no está disponible o la conexión falla.
    """
    var backend = resolve_backend(config)
    match backend:
        case .sqlite:
            return Connection(_ConnImpl.sqlite(sqlite_open(config)), backend)
        case .postgres:
            return Connection(
                _ConnImpl.postgres(postgres_open(config)), backend
            )
        case .mysql:
            return Connection(_ConnImpl.mysql(mysql_open(config)), backend)


def connect(backend: Backend, dsn: String) raises DbError -> Connection:
    """Abre una conexión con motor explícito y DSN.

    Args:
        backend: Motor a usar.
        dsn: URI o ruta de conexión.

    Returns:
        Conexión lista para usar.

    Raises:
        DbError: Si la conexión falla.
    """
    return connect(EngineConfig(backend=backend, dsn=dsn))


def connect(dsn: String) raises DbError -> Connection:
    """Abre una conexión infiriendo el motor por el esquema del DSN.

    Args:
        dsn: URI o ruta de conexión.

    Returns:
        Conexión lista para usar.

    Raises:
        DbError: Si no hay motor disponible o la conexión falla.
    """
    return connect(EngineConfig.auto(StringSpan(dsn)))
