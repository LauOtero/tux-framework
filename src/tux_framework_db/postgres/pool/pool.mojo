"""`postgres.pool` — conexiones compartidas de forma segura entre hilos.

Un `ConnectionPool` mantiene un pequeño conjunto de sesiones abiertas y las
entrega de una en una. Está construido para un **servicio de larga vida**: un
pool para toda la vida del proceso, varios hilos tomando conexiones de él y
conexiones recicladas por debajo, de modo que un failover o un reinicio
nocturno se sobrevive sin reiniciar el tuyo.

```mojo
from postgres.pool import ConnectionPool, PoolConfig

var cfg = PoolConfig(max_size=8, acquire_timeout_ms=2000)
var pool = ConnectionPool("postgresql://localhost/app?connect_timeout=5", cfg)

with pool.lease() as lease:
    var res = lease.connection().query("SELECT id FROM t WHERE id = $1",
                                       Params().int64(1))
    for row in res:
        print(row.int64("id"))
```

Este módulo **no** se reexporta desde `postgres`. Impórtalo por nombre, como
arriba: arrastra el tin `threads` para su mutex y su variable de condición, y
un llamador de un solo hilo no debería tener que cargar con eso.

## La única invariante

`Connection` comparte su `PGconn` con cada `connection.Statement`,
`connection.Transaction`, `copy.CopyIn` y `copy.CopyOut` creados a partir de
él, de modo que un manejador puede mantener la sesión abierta después de que el
valor `Connection` desaparezca. Eso es deliberado, está documentado y es
exactamente lo que hace delicado el pooling: libpq prohíbe que dos hilos toquen
un mismo `PGconn`, y romper esa regla corrompe el flujo del protocolo en
silencio en lugar de fallar con un crash.

Así que la invariante del pool es:

> **Una conexión vuelve al pool solo cuando nada más la está sosteniendo.**

`Lease` la hace cumplir en lugar de pedirla. Cuando el lease termina, lee
`Connection._shares`; cualquier valor por encima de uno significa que algún
manejador sobrevivió al bloque, y la conexión se **cierra en lugar de
devolverse al pool** y se cuenta en `PoolStats.escaped`. El escapee recibe
entonces SQLSTATE ``08006`` en su siguiente llamada, lo cual es ruidoso, local
e inmediato.

La promesa del pool tiene por tanto la misma forma que la de
`connection.Transaction`: *el modo de fallo de perder la pista es "has perdido
una conexión", nunca "dos hilos comparten una".*

## Acota el lease con `with`

```mojo
with pool.lease() as lease:
    _ = lease.connection().execute("...")
```

Salir del bloque termina el lease, sea como sea que se salga: por el final, por
`return` o por un raise. Mojo destruye un valor después de su último *uso* en
lugar de al final de su ámbito, así que un lease guardado en un `var` normal
también termina antes de lo que sugiere la indentación; `with` es lo que hace
visible la extensión, y es la forma soportada.

Se espera que una transacción empiece y termine dentro de un mismo lease. Eso
tampoco es un pacto de confianza: un `connection.Transaction` que siga vivo
cuando el lease termina *es* un share, así que la conexión se descarta en lugar
de entregarse con un bloque abierto.

## Qué ocurre al devolver

En orden, y solo cuando nada se ha escapado:

1. Si `PQtransactionStatus` no es idle, ``ROLLBACK``. Un lease que dejó un
   bloque abierto, o lo dejó fallido, no filtra eso al siguiente llamador.
2. Con `PoolConfig.on_return` puesto en `ON_RETURN_DISCARD_ALL`, ``DISCARD
   ALL``. Es opt-in, porque es más seguro *y* tira las sentencias preparadas
   que un servicio que reemite las mismas consultas está pagando por mantener.
3. Si la sesión es más antigua que `PoolConfig.max_lifetime_ms`, o ya no está
   viva, se descarta en lugar de devolverse al pool.

## Qué ocurre al hacer checkout

Se toma primero la conexión idle devuelta más recientemente, y luego se
comprueba: expirada por `PoolConfig.max_lifetime_ms` o
`PoolConfig.max_idle_ms`, o ya no viva. Una conexión que falla la comprobación
se **recicla en el sitio** con `Connection.reset` -- una reconexión bloqueante
sobre un `PGconn` ya asignado -- y solo se cierra del todo si eso también
falla.

La comprobación de liveness es `Connection.is_alive`: una lectura no bloqueante
de lo que el servidor ya ha enviado, sin ida y vuelta. No es `Connection.ping`,
que es un ``SELECT 1`` por checkout, y deliberadamente *no* es
`Connection.is_open`, que no puede ver esto en absoluto: `PQstatus` informa de
una opinión cacheada, y un backend matado con ``pg_terminate_backend`` sigue
leyéndose como `CONNECTION_OK` hasta que falla un comando sobre él.

Ninguna comprobación local puede ser cierta; una conexión puede morir en el
microsegundo después de pasarla. El punto no es la certeza, es que una conexión
*conocida* como muerta nunca se entregue, y que una conexión que muere en manos
de un llamador se descarte al volver en lugar de volver al pool.

## Crecimiento, espera y recolección

El pool crece de forma perezosa hasta `PoolConfig.max_size`. `PoolConfig.min_idle`
se abre en la construcción y se mantiene caliente; todo lo que está por encima
se abre cuando alguien espera de verdad por ello, porque abrir bloquea y
preabrir todo el pool convertiría una errata en el conninfo en un fallo lento
de arranque.

Un llamador que encuentra todas las conexiones ocupadas bloquea en un
``pthread_cond_t`` real -- sin spin, sin poll -- hasta que una vuelve o hasta
que pasa `PoolConfig.acquire_timeout_ms`, momento en el que
`ConnectionPool.lease` lanza SQLSTATE ``53300``.

**La recolección es perezosa, más un `ConnectionPool.reap` explícito.** Las
conexiones idle caducan cuando se recogen la próxima vez, y
`ConnectionPool.reap` hace el mismo barrido bajo demanda, cerrando lo que esté
por encima de `PoolConfig.max_idle_ms` (nunca por debajo de
`PoolConfig.min_idle`) y reabriendo hasta `PoolConfig.min_idle`. Deliberadamente
no hay hilo recolector: un hilo dentro de una biblioteca le debe a su llamador
un ciclo de vida -- cuándo arranca, cómo se detiene, qué pasa si el pool se
destruye mientras duerme -- y un hilo separado esperando en una variable de
condición a punto de ser destruida es precisamente el use-after-free que este
módulo existe para descartar. Un servicio que no debe fijar backends durante
la noche ya tiene un temporizador; `ConnectionPool.reap` es una llamada sobre
él, y es el mismo código que ejecuta el camino de checkout.

## Hilos

`ConnectionPool` es el dueño. `ConnectionPool.ref` entrega un `PoolRef`, que es
copiable, comparte el mismo estado y es lo que viaja al contexto de un hilo
trabajador. Cada `PoolRef` y cada `Lease` vivo sostiene un share del estado del
pool, así que el estado no puede destruirse debajo de un hilo que todavía lo
está usando.

**Un lease puede sobrevivir al valor del pool**, y lo hace habitualmente: Mojo
destruye un valor en su último *uso*, así que un `ConnectionPool` cuya última
mención es `pool.lease()` desaparece antes del lease que produjo, dejando a ese
lease sosteniendo el último share. Devolver la conexión significa entonces
devolverla a un pool que nadie más puede ver, lo cual está bien y es para lo
que sirve el share -- pero también significa que el mutex del pool lo destruye
el lease que lo está usando, así que cada sección crítica de este módulo vive
en una función que toma el estado como argumento *prestado*. Un argumento
prestado no puede destruirse durante la llamada, que es lo que mantiene vivo
el mutex a través de su propio unlock; véase `_put_back`.

`ConnectionPool.__init__` comprueba `PQisthreadsafe` y se niega a construir un
pool sobre un libpq compilado sin seguridad de hilos, porque nada aquí -- ni
en ningún otro sitio -- es seguro sobre uno.
"""

from std.memory import ArcPointer

from tux_framework.threads import CondVar, Mutex, MutexRef

from tux_framework_db.dbbridge.core.metrics import db_now_ms

from ..core._ffi import PQTRANS_IDLE, libpq
from ..session.connection import Connection
from ..types.sqlstate import (
    CONNECTION_DOES_NOT_EXIST,
    SQLCLIENT_UNABLE_TO_ESTABLISH,
    PostgresError,
    TOO_MANY_CONNECTIONS,
)


# ===----------------------------------------------------------------------===#
# Con qué se limpia una conexión devuelta
# ===----------------------------------------------------------------------===#

comptime ON_RETURN_ROLLBACK: Int = 0
"""Hace rollback de un bloque abierto y devuelve la conexión al pool. Es lo
por defecto.

Barato -- un ``ROLLBACK`` solo cuando `PQtransactionStatus` dice que hace falta,
así que el caso común de un lease limpio no cuesta nada -- y conserva las
sentencias preparadas, tablas temporales y GUCs de sesión, que es por lo que un
servicio que reemite las mismas consultas está pagando."""

comptime ON_RETURN_DISCARD_ALL: Int = 1
"""Emite ``DISCARD ALL`` en cada devolución, además del rollback.

Más seguro y más caro: reinicia la sesión a su estado recién conectada, lo que
también tira toda sentencia preparada, tabla temporal, cursor, ``SET`` de
sesión y advisory lock. Merece la pena cuando no se puede confiar en que los
leases dejen la sesión en paz; no merece la pena en otro caso."""


# ===----------------------------------------------------------------------===#
# Pequeños ayudantes de tiempo
# ===----------------------------------------------------------------------===#


def _now_ms() -> Int:
    """Un reloj monotónico en milisegundos, para edades y deadlines.

    Delega en el `dbbridge.core.metrics.db_now_ms` compartido (`TscClock`
    calibrado una vez por proceso).

    Returns:
        Milisegundos desde un punto fijo arbitrario. Monotónico, así que a
        diferencia del tiempo de pared no puede ir hacia atrás cuando se
        corrige el reloj de la máquina -- lo cual importa para un pool que
        decide qué cerrar restando dos de estos.
    """
    return db_now_ms()


# ===----------------------------------------------------------------------===#
# Configuración y estadísticas
# ===----------------------------------------------------------------------===#


struct PoolConfig(Copyable, ImplicitlyCopyable, Movable):
    """Cuánto crece el pool, cuánto espera un llamador y cuándo reciclar.

    Cada valor por defecto está elegido para un servicio de larga vida en lugar
    de un script: un pool pequeño, una espera acotada y conexiones que caducan
    solas para que un servidor reiniciado debajo del proceso se recupere en
    lugar de acumularse.

    Ejemplo:

    ```mojo
    var cfg = PoolConfig(
        max_size=16,
        min_idle=2,
        acquire_timeout_ms=2000,
        max_lifetime_ms=900_000,
    )
    ```
    """

    var max_size: Int
    """El máximo de conexiones que pueden existir a la vez, idle y ocupadas
    juntas.

    Un llamador que las encuentra todas ocupadas espera. Esto es un techo sobre
    lo que el *servidor* tiene que cargar desde este proceso, así que pertenece
    junto al propio ``max_connections`` del servidor y no junto al número de
    hilos."""

    var min_idle: Int
    """Conexiones abiertas en la construcción y mantenidas calientes.

    Se abren de forma ávida, así que un conninfo incorrecto hace fallar
    `ConnectionPool.__init__` en lugar de la primera consulta -- y con el valor
    por defecto de ``0`` no se abre nada de antemano, así que una errata
    tampoco se convierte en un fallo lento de arranque. `ConnectionPool.reap`
    nunca cierra por debajo de esto, y vuelve a subir hasta ello."""

    var acquire_timeout_ms: Int
    """Cuánto espera `ConnectionPool.lease` a una conexión antes de lanzar.

    Cero o negativo espera para siempre, lo cual un servicio no debería hacer:
    un pool que bloquea sin límite convierte una base de datos lenta en un
    proceso colgado sin error que registrar."""

    var max_lifetime_ms: Int
    """Retira una conexión este tiempo después de abrirla. ``0`` lo desactiva.

    Treinta minutos por defecto. Esto es lo que permite a un pool seguir un
    failover o un reinicio rodante: sin ello, un proceso mantiene las mismas
    sesiones hasta que algo las mata, y se entera consulta a consulta."""

    var max_idle_ms: Int
    """Cierra una conexión que lleva este tiempo idle. ``0`` lo desactiva.

    Diez minutos por defecto, y nunca por debajo de `PoolConfig.min_idle`. Se
    aplica cuando una conexión se recoge la próxima vez, y en
    `ConnectionPool.reap`."""

    var on_return: Int
    """`ON_RETURN_ROLLBACK` o `ON_RETURN_DISCARD_ALL`; véanse ambos."""

    var validate_on_checkout: Bool
    """Comprueba `Connection.is_alive` antes de entregar una conexión.

    Activo por defecto y barato -- sin ida y vuelta. Desactivarlo ahorra una
    lectura no bloqueante de socket por checkout y renuncia a la capacidad del
    pool de notar un backend muerto antes que un llamador."""

    def __init__(
        out self,
        max_size: Int = 10,
        min_idle: Int = 0,
        acquire_timeout_ms: Int = 5000,
        max_lifetime_ms: Int = 1_800_000,
        max_idle_ms: Int = 600_000,
        on_return: Int = ON_RETURN_ROLLBACK,
        validate_on_checkout: Bool = True,
    ):
        """Construye una configuración, tomando los valores por defecto para lo
        que no fijes.

        Args:
            max_size: Véase `PoolConfig.max_size`; diez por defecto.
            min_idle: Véase `PoolConfig.min_idle`; ninguno por defecto, así que
                no se abre nada hasta que se arrienda algo.
            acquire_timeout_ms: Véase `PoolConfig.acquire_timeout_ms`; cinco
                segundos por defecto.
            max_lifetime_ms: Véase `PoolConfig.max_lifetime_ms`; treinta
                minutos por defecto.
            max_idle_ms: Véase `PoolConfig.max_idle_ms`; diez minutos por
                defecto.
            on_return: Véase `PoolConfig.on_return`; `ON_RETURN_ROLLBACK` por
                defecto.
            validate_on_checkout: Véase `PoolConfig.validate_on_checkout`;
                activo por defecto.
        """
        self.max_size = max_size
        self.min_idle = min_idle
        self.acquire_timeout_ms = acquire_timeout_ms
        self.max_lifetime_ms = max_lifetime_ms
        self.max_idle_ms = max_idle_ms
        self.on_return = on_return
        self.validate_on_checkout = validate_on_checkout


@fieldwise_init
struct PoolStats(Copyable, ImplicitlyCopyable, Movable, Writable):
    """Una instantánea de lo que el pool ha estado haciendo. Barata; toma el
    lock.

    Los contadores son acumulativos desde que se construyó el pool;
    `PoolStats.idle` y `PoolStats.busy` son instantáneos.
    """

    var idle: Int
    """Conexiones en el pool ahora mismo, listas para entregar."""
    var busy: Int
    """Conexiones en checkout ahora mismo, más huecos reservados por un
    llamador que está en mitad de abrir una."""
    var opened: Int
    """Conexiones abiertas, en total -- en la construcción, al crecer, y por
    `ConnectionPool.reap` rellenando de nuevo hasta `PoolConfig.min_idle`."""
    var recycled: Int
    """Conexiones reconectadas en el sitio por `Connection.reset` tras fallar
    una validación de checkout. Un contador que sube es un servidor que está
    tirando sesiones, no un bug del pool."""
    var discarded: Int
    """Conexiones cerradas en lugar de devolverse al pool: expiradas, muertas
    sin posibilidad de reciclaje, escapadas, o devueltas tras
    `ConnectionPool.close`. Incluye `PoolStats.escaped`."""
    var escaped: Int
    """Leases que terminaron con algo todavía sosteniendo la conexión.

    Cada uno de estos es un `connection.Statement`, `connection.Transaction`,
    `copy.CopyIn` o `copy.CopyOut` que sobrevivió a su bloque `with`. La
    conexión se cerró en lugar de devolverse al pool -- véase el docstring del
    módulo -- así que un contador distinto de cero es un **bug en el código
    llamador** que el pool contuvo en lugar de absorber. Debería ser cero."""
    var waits: Int
    """Veces que un llamador bloqueó porque todas las conexiones estaban
    ocupadas.

    Se cuenta por cada viaje por la espera, así que un llamador despertado y
    luego saltado -- véase `ConnectionPool.lease` sobre la imparcialidad --
    cuenta más de una vez. Léelo junto a `PoolStats.timeouts` como señal de
    presión, no como cuenta de llamadores."""
    var timeouts: Int
    """Veces que ese bloque agotó `PoolConfig.acquire_timeout_ms` y
    `ConnectionPool.lease` lanzó ``53300``."""

    def write_to(self, mut writer: Some[Writer]):
        """Renderiza como una sola línea, para un log.

        Args:
            writer: El sumidero en el que escribir.
        """
        writer.write(
            "PoolStats(idle=",
            self.idle,
            ", busy=",
            self.busy,
            ", opened=",
            self.opened,
            ", recycled=",
            self.recycled,
            ", discarded=",
            self.discarded,
            ", escaped=",
            self.escaped,
            ", waits=",
            self.waits,
            ", timeouts=",
            self.timeouts,
            ")",
        )


# ===----------------------------------------------------------------------===#
# El estado compartido
# ===----------------------------------------------------------------------===#


struct _Pooled(Movable):
    """Una conexión idle y las dos edades por las que el pool la retira."""

    var conn: Connection
    """La conexión, propiedad del pool mientras está aquí."""
    var opened_at_ms: Int
    """Cuándo empezó la *sesión* -- lo reinicia un `Connection.reset`, porque
    esa es una sesión nueva aunque el handle sea el mismo."""
    var idle_since_ms: Int
    """Cuándo se devolvió por última vez."""

    def __init__(
        out self, var conn: Connection, opened_at_ms: Int, idle_since_ms: Int
    ):
        """Toma la propiedad de una conexión idle.

        Args:
            conn: La conexión.
            opened_at_ms: De `_now_ms` cuando empezó la sesión.
            idle_since_ms: De `_now_ms` cuando se devolvió.
        """
        self.conn = conn^
        self.opened_at_ms = opened_at_ms
        self.idle_since_ms = idle_since_ms

    def take(deinit self) -> Connection:
        """Cede la conexión, destruyendo la entrada.

        Un método consumidor en lugar de un simple ``entry.conn^`` en el punto
        de llamada: Mojo se niega a mover un campo fuera de un struct propio y
        dejar el resto para que se destruya, así que la entrada tiene que
        terminar aquí.

        Returns:
            La conexión, movida.
        """
        return self.conn^


struct _PoolState(Movable):
    """Todo lo compartido entre el pool, sus refs y sus leases vivos.

    Vive en un `std.memory.ArcPointer`, así que sobrevive a cada `PoolRef` y a
    cada `Lease` sin importar en qué orden se destruyan -- que es el punto,
    porque un `Lease` devolviendo una conexión a un pool ya destruido es
    exactamente el tipo de corrupción silenciosa que este módulo existe para
    prevenir.

    Cada campo por debajo de `_PoolState.mutex` está protegido por él.
    `_PoolState.idle` se usa empezando por la devuelta más recientemente, así
    que un pool ocupado sigue reutilizando sus conexiones calientes y las
    frías caducan por delante.
    """

    var mutex: Mutex
    """Protege todo lo que hay debajo. La dirección de su blob es estable, así
    que las vistas `threads.mutex.MutexRef` sobre él son seguras de pasar."""
    var cond: CondVar
    """Se señala cada vez que se devuelve o descarta una conexión o se cierra
    el pool -- es decir, cada vez que el predicado de un esperador podría haber
    cambiado."""
    var conninfo: String
    """De dónde se abre cada conexión de este pool."""
    var config: PoolConfig
    """Escrito una vez, en `_PoolState.__init__`, antes de que este estado sea
    alcanzable desde cualquier otro hilo -- así que es el único campo de aquí
    que puede leerse sin el mutex, que es lo que permite que las partes lentas
    de un checkout y de una devolución ocurran fuera de la sección crítica."""

    var idle: List[_Pooled]
    """Conexiones idle, la más antigua primero."""
    var busy: Int
    """En checkout, más huecos reservados por un llamador que está abriendo
    una."""
    var closed: Bool
    """Lo pone `ConnectionPool.close`; hace que todo lease posterior lance."""

    var opened: Int
    var recycled: Int
    var discarded: Int
    var escaped: Int
    var waits: Int
    var timeouts: Int

    def __init__(out self, conninfo: String, config: PoolConfig) raises:
        """Construye el estado sin ninguna conexión todavía.

        Args:
            conninfo: La cadena conninfo o URI de libpq.
            config: La configuración del pool.

        Raises:
            Error: Si el mutex o la variable de condición no se pudieron crear.
        """
        self.mutex = Mutex()
        self.cond = CondVar()
        self.conninfo = conninfo
        self.config = config
        self.idle = List[_Pooled]()
        self.busy = 0
        self.closed = False
        self.opened = 0
        self.recycled = 0
        self.discarded = 0
        self.escaped = 0
        self.waits = 0
        self.timeouts = 0


def _lock(state: ArcPointer[_PoolState]) -> MutexRef:
    """Toma el mutex del pool y devuelve una vista para liberarlo.

    Args:
        state: El estado compartido del pool.

    Returns:
        Un `threads.mutex.MutexRef` sobre el mutex ya tomado. Deliberadamente
        no es un guard de ámbito: Mojo destruye un valor en su último *uso*,
        así que un guard cuyo destructor hiciera unlock liberaría el mutex en
        la primera línea de la sección crítica en lugar de la última. Llama a
        `MutexRef.unlock`.

    Note:
        **Cada sección crítica debe ser una función que tome `state`
        prestado**, como esta, y todas las de aquí lo son. La vista devuelta
        apunta al bloque del heap del estado, así que si el llamador resultara
        tener el último share del estado y ese share llegara a *su* último uso
        a mitad de la sección crítica, el estado -- mutex incluido -- se
        liberaría antes del unlock. Un argumento prestado no puede destruirse
        durante la llamada, que es lo que lo descarta; véase `_put_back`, donde
        esto mordió de verdad.
    """
    var view = MutexRef.at(state[].mutex.address())
    view.lock()
    return view


def _timed_out_error() -> PostgresError:
    """El error que `ConnectionPool.lease` lanza cuando la espera se agota.

    Returns:
        Un `sqlstate.PostgresError` con SQLSTATE
        `sqlstate.TOO_MANY_CONNECTIONS` (53300).
    """
    return PostgresError(
        severity="ERROR",
        sqlstate=String(TOO_MANY_CONNECTIONS),
        message=(
            "ninguna conexión del pool quedó disponible antes de que"
            " acquire_timeout_ms pasara; todas las conexiones están en"
            " checkout"
        ),
    )


def _closed_pool_error() -> PostgresError:
    """El error que lanza todo lease una vez cerrado el pool.

    Returns:
        Un `sqlstate.PostgresError` con SQLSTATE
        `sqlstate.CONNECTION_DOES_NOT_EXIST` (08003).
    """
    return PostgresError(
        severity="FATAL",
        sqlstate=String(CONNECTION_DOES_NOT_EXIST),
        message="el pool de conexiones está cerrado",
    )


def _open_one(state: ArcPointer[_PoolState]) raises -> Connection:
    """Abre una conexión. Bloquea; no debe llamarse con el mutex tomado.

    Args:
        state: El estado compartido del pool, para el conninfo.

    Returns:
        La conexión nueva.

    Raises:
        Error: Un `sqlstate.PostgresError` con SQLSTATE 08001 si no se pudo
            establecer.
    """
    var n = state[].conninfo.byte_length()
    if n < 8 or n > 500:
        raise PostgresError(
            severity="ERROR",
            sqlstate=String(SQLCLIENT_UNABLE_TO_ESTABLISH),
            message="longitud de conninfo fuera de rango (8..500): " + String(n),
        ).to_error()
    var ci = state[].conninfo.copy()
    if ci.byte_length() != n:
        raise PostgresError(
            severity="ERROR",
            sqlstate=String(SQLCLIENT_UNABLE_TO_ESTABLISH),
            message="discrepancia de longitud en la copia del conninfo",
        ).to_error()
    return Connection(ci)


def _expired(state: ArcPointer[_PoolState], entry: _Pooled, now: Int) -> Bool:
    """Si una entrada idle es demasiado vieja para entregarla.

    Args:
        state: El estado compartido del pool, para los límites.
        entry: La conexión idle.
        now: De `_now_ms`.

    Returns:
        True si está por encima de `PoolConfig.max_lifetime_ms` o de
        `PoolConfig.max_idle_ms`. Un límite de ``0`` o menos está desactivado.
    """
    var life = state[].config.max_lifetime_ms
    if life > 0 and now - entry.opened_at_ms >= life:
        return True
    var idle = state[].config.max_idle_ms
    if idle > 0 and now - entry.idle_since_ms >= idle:
        return True
    return False


def _clean_for_reuse(mut conn: Connection, on_return: Int) -> Bool:
    """Deja la sesión como el siguiente lease debería encontrarla.

    Args:
        conn: La conexión que vuelve.
        on_return: `ON_RETURN_ROLLBACK` o `ON_RETURN_DISCARD_ALL`.

    Returns:
        True si la sesión está limpia y es reutilizable. False significa que la
        conexión no sirve para el pool -- el llamador la descarta. Nunca lanza:
        una conexión que no se puede limpiar es una respuesta, no un error.
    """
    try:
        # Solo cuando hay algo que revertir: el caso común de un lease que
        # ejecutó sentencias simples no paga nada aquí.
        if conn.transaction_status() != PQTRANS_IDLE:
            _ = conn.execute("ROLLBACK")
        if on_return == ON_RETURN_DISCARD_ALL:
            _ = conn.execute("DISCARD ALL")
        return conn.is_open()
    except:
        return False


def _release_slot(
    state: ArcPointer[_PoolState], discarded: Bool, escaped: Bool = False
):
    """Devuelve un hueco de busy sin conexión en él, y despierta a un esperador.

    Args:
        state: El estado compartido del pool. Prestado, lo cual es esencial --
            véase `_put_back`.
        discarded: Si se destruyó una conexión para llegar aquí, para
            `PoolStats.discarded`.
        escaped: Si se destruyó porque algo sobrevivió al lease, para
            `PoolStats.escaped`.
    """
    var view = _lock(state)
    state[].busy -= 1
    if discarded:
        state[].discarded += 1
    if escaped:
        state[].escaped += 1
    state[].cond.signal()
    view.unlock()


def _put_back(
    state: ArcPointer[_PoolState],
    var conn: Connection,
    opened_at_ms: Int,
    now: Int,
    reusable: Bool,
):
    """Devuelve `conn` al pool, o la cierra, y libera su hueco de busy.

    **`state` se toma prestado a propósito, y toda la sección crítica vive en
    esta función por esa razón.** Un `Lease` puede sostener el *último* share
    del estado del pool -- Mojo destruye un valor en su último uso, así que un
    `ConnectionPool` cuya última mención es `pool.lease()` desaparece antes
    del lease que produjo. Escrito en línea dentro de `Lease.__deinit__`, el
    share propietario estaría entonces también en *su* último uso a mitad de la
    sección crítica, y el estado -- con su `pthread_mutex_t` -- se destruiría y
    liberaría antes del unlock correspondiente, que entonces escribiría en heap
    liberado. Eso es un use-after-free que corrompe en silencio y solo aflora
    en una asignación posterior y no relacionada.

    Un argumento prestado no puede destruirse durante la llamada, así que el
    mutex tiene garantizado sobrevivir a su propio unlock. Esta es la misma
    garantía en la que se apoya la forma tipada de `threads.parallel_for`, por
    la misma razón.

    Args:
        state: El estado compartido del pool, prestado.
        conn: La conexión que vuelve. Movida en todos los caminos, así que no
            hay drop flag y no hay posibilidad de que se cierre bajo el lock.
        opened_at_ms: Cuándo empezó su sesión.
        now: De `_now_ms`.
        reusable: Si sirve para entregarla de nuevo.

    """
    var doomed = List[_Pooled]()
    var view = _lock(state)
    state[].busy -= 1
    if reusable and not state[].closed:
        state[].idle.append(_Pooled(conn^, opened_at_ms, now))
    else:
        state[].discarded += 1
        doomed.append(_Pooled(conn^, opened_at_ms, now))
    state[].cond.signal()
    view.unlock()
    # Cerrada fuera del lock: `PQfinish` es una syscall, y nada más puede
    # alcanzar esta conexión ya.
    _ = doomed^


# ===----------------------------------------------------------------------===#
# Lease
# ===----------------------------------------------------------------------===#


struct Lease(Movable):
    """Una conexión, en checkout, durante la extensión de un bloque `with`.

    Lo produce `ConnectionPool.lease`. Llega a la conexión a través de
    `Lease.connection`:

    ```mojo
    with pool.lease() as lease:
        var res = lease.connection().query("SELECT 1")
        print(res.num_rows())
    ```

    **El lease termina cuando se destruye este valor**, lo cual para un bloque
    `with` es cuando termina el bloque -- por el final, por `return` o por un
    raise -- y para un `var` normal es en su último *uso*, que normalmente es
    antes de lo que parece. Prefiere `with`; es la forma que hace que la
    extensión coincida con la indentación.

    Terminar el lease hace una de dos cosas. Si nada más está sosteniendo la
    conexión, la sesión se limpia -- con rollback si se dejó un bloque abierto
    -- y vuelve al pool. Si algo *sí* la está sosteniendo -- un
    `connection.Statement`, un `connection.Transaction`, un `copy.CopyIn` o un
    `copy.CopyOut` que sobrevivió al bloque -- la conexión se **cierra**, y
    `PoolStats.escaped` lo registra.

    Esa segunda rama es toda la razón de existir de este tipo. Esos manejadores
    comparten el `PGconn` a propósito, de modo que uno de ellos puede
    sobrevivir al valor `Connection`; devuelta al pool y entregada a un segundo
    hilo, esa compartición se convierte en dos hilos sobre un `PGconn`, que
    libpq prohíbe y que corrompe el flujo del protocolo sin fallar. Cerrar
    cuesta una conexión y se reporta. Devolverla al pool costaría corrección y
    no diría nada.

    No copiable: un lease es uso exclusivo, y dos de ellos no lo serían.
    """

    var _state: ArcPointer[_PoolState]
    """Un share del estado del pool, para que el pool no pueda destruirse
    mientras este lease todavía tiene una conexión que devolver."""
    var _conn: Connection
    """La conexión, en propiedad durante la extensión del lease."""
    var _opened_at_ms: Int
    """Cuándo empezó esta sesión, transportado para que la edad sobreviva un
    ida y vuelta por un llamador."""

    def __init__(
        out self,
        state: ArcPointer[_PoolState],
        var conn: Connection,
        opened_at_ms: Int,
    ):
        """Toma una conexión en checkout. `ConnectionPool.lease` construye
        estos.

        Args:
            state: El estado compartido del pool.
            conn: La conexión, ya contada en `PoolStats.busy`.
            opened_at_ms: De `_now_ms`, cuando empezó la sesión.
        """
        self._state = state
        self._conn = conn^
        self._opened_at_ms = opened_at_ms

    def __enter__(deinit self) -> Self:
        """Entrega el lease a ``with pool.lease() as lease:``.

        El lease se transfiere al bloque en lugar de prestarse, así que se
        destruye -- y la conexión por tanto se devuelve o se descarta -- cuando
        termina el bloque, como sea que termine.

        Returns:
            Este lease, movido.
        """
        return self^

    def __deinit__(deinit self):
        """Termina el lease: devuelve la conexión o la descarta.

        La comprobación de refcount está aquí y no en un `__exit__`, porque
        Mojo se niega a un tipo que tenga a la vez un `__enter__` consumidor y
        un `__exit__` -- y un `__enter__` consumidor es lo que hace que `with`
        transfiera el guard al bloque. `connection.Transaction` tiene la misma
        forma por la misma razón. También es la más fuerte de las dos: un
        `Lease` que ni siquiera llega a un bloque `with` termina igualmente
        aquí.
        """
        var shares = self._conn._shares()
        var state = self._state

        if shares != 1:
            # Algo sobrevivió al lease y sigue sosteniendo este PGconn.
            # Ciérrala: el escapee recibe 08006 en su siguiente llamada, que es
            # un error diagnosticable, mientras que devolverla al pool sería
            # una carrera silenciosa.
            self._conn.close()
            _release_slot(state, discarded=True, escaped=True)
            return

        # Limpiar habla con el servidor, así que ocurre con el mutex liberado.
        # `config` se escribe una vez, antes de compartir el estado, así que
        # leerlo aquí no necesita lock; `closed` no, y se lee dentro de uno.
        var now = _now_ms()
        var life = state[].config.max_lifetime_ms
        var too_old = life > 0 and now - self._opened_at_ms >= life
        var clean = not too_old and _clean_for_reuse(
            self._conn, state[].config.on_return
        )
        _put_back(state, self._conn^, self._opened_at_ms, now, clean)

    def connection(mut self) -> ref[origin_of(self._conn)] Connection:
        """La conexión arrendada.

        Returns:
            Una referencia mutable a ella, válida mientras lo sea el lease.
            Cualquier cosa hecha a partir de ella -- un `connection.Statement`,
            un `connection.Transaction`, un `copy.CopyIn` o un `copy.CopyOut` --
            no debe sobrevivir al lease; uno que lo haga cuesta la conexión.
            Un `result.Result` no es una de esas cosas: es dueño de sus filas
            y es libre de sobrevivir al lease.
        """
        return self._conn

    def backend_pid(self) -> Int:
        """El backend que sirve a este lease, para logging y para tests.

        Returns:
            El PID del proceso en el servidor; véase `Connection.backend_pid`.
        """
        return self._conn.backend_pid()


# ===----------------------------------------------------------------------===#
# PoolRef
# ===----------------------------------------------------------------------===#


@fieldwise_init
struct PoolRef(Copyable, ImplicitlyCopyable, Movable):
    """Un handle copiable sobre un pool, para los hilos que lo comparten.

    Un hilo trabajador llega a su pool a través de uno de estos -- ponlo en el
    struct de contexto que `threads.parallel_for` o `threads.pool.TypedPool`
    pasan por ahí, y cada trabajador arrienda del mismo pool:

    ```mojo
    @fieldwise_init
    struct Ctx(Copyable, Movable):
        var pool: PoolRef

    def worker(i: Int, mut ctx: Ctx) -> None:
        try:
            with ctx.pool.lease() as lease:
                _ = lease.connection().execute("SELECT 1")
        except:
            pass

    parallel_for[worker](64, ctx, num_workers=8)
    ```

    Sostiene un share del estado del pool, así que el estado sigue vivo
    mientras cualquier hilo pueda alcanzarlo todavía. Lo que *no* lleva es la
    propiedad del ciclo de vida del pool: `ConnectionPool.close` sigue siendo
    decisión del dueño.
    """

    var _state: ArcPointer[_PoolState]
    """El estado compartido; véase `_PoolState`."""

    def lease(self) raises -> Lease:
        """Toma una conexión en checkout. Véase `ConnectionPool.lease`.

        Returns:
            El `Lease`.

        Raises:
            Error: Un `sqlstate.PostgresError`; véase `ConnectionPool.lease`.
        """
        return _lease(self._state)

    def stats(self) -> PoolStats:
        """Una instantánea de los contadores del pool. Véase
        `ConnectionPool.stats`.

        Returns:
            El `PoolStats`.
        """
        return _stats(self._state)

    def reap(self):
        """Caduca conexiones idle. Véase `ConnectionPool.reap`."""
        _reap(self._state)


# ===----------------------------------------------------------------------===#
# ConnectionPool
# ===----------------------------------------------------------------------===#


struct ConnectionPool(Movable):
    """Un pool de conexiones, seguro de arrendar desde varios hilos.

    Construye uno por proceso y consérvalo durante toda la vida del proceso;
    véase el docstring del módulo para la invariante que hace cumplir y cómo.

    Ejemplo:

    ```mojo
    from postgres.pool import ConnectionPool, PoolConfig

    var pool = ConnectionPool(
        "postgresql://localhost/app?connect_timeout=5",
        PoolConfig(max_size=8, min_idle=1, acquire_timeout_ms=2000),
    )

    with pool.lease() as lease:
        _ = lease.connection().execute("DELETE FROM sessions WHERE expired")
    ```

    No copiable -- `ConnectionPool.ref` es cómo se hace un segundo tenedor, y
    deliberadamente no es un dueño.
    """

    var _state: ArcPointer[_PoolState]
    """El estado compartido; véase `_PoolState`."""

    def __init__(
        out self, conninfo: String, config: PoolConfig = PoolConfig()
    ) raises:
        """Construye un pool sobre `conninfo`, abriendo `PoolConfig.min_idle`
        ahora.

        Args:
            conninfo: Una URI o cadena de palabras clave de libpq, exactamente
                como la toma `connection.Connection`. **Fija
                ``connect_timeout``**: un pool cuyas aperturas pueden bloquear
                durante el timeout TCP del sistema bloquea a todos los
                esperadores detrás de ellas.
            config: La configuración del pool.

        Raises:
            Error: Si libpq se compiló sin seguridad de hilos -- un pool no es
                seguro sobre tal build y esto se niega a fingir lo contrario --
                si `PoolConfig.max_size` es menor que uno o
                `PoolConfig.min_idle` está por encima de él, o si una de las
                `PoolConfig.min_idle` conexiones no se pudo abrir. Abrirlas de
                forma ávida es lo que convierte un conninfo incorrecto en un
                fallo aquí en lugar de un fallo en el hilo que resulte
                arrendar primero.
        """
        if not libpq().PQisthreadsafe():
            raise Error(
                "postgres: este libpq se compiló sin seguridad de hilos"
                " (PQisthreadsafe() es false), así que no se puede hacer"
                " seguro un pool de conexiones sobre él. Instala un libpq"
                " thread-safe -- todo build desde PostgreSQL 10, incluido el"
                " de conda-forge, lo es."
            )
        if config.max_size < 1:
            raise Error(
                "postgres: PoolConfig.max_size debe ser al menos 1, se recibió ",
                config.max_size,
            )
        if config.min_idle < 0 or config.min_idle > config.max_size:
            raise Error(
                (
                    "postgres: PoolConfig.min_idle debe estar entre 0 y"
                    " max_size ("
                ),
                config.max_size,
                "), se recibió ",
                config.min_idle,
            )

        if conninfo.byte_length() < 8 or conninfo.byte_length() > 500:
            raise PostgresError(
                severity="ERROR",
                sqlstate=String(SQLCLIENT_UNABLE_TO_ESTABLISH),
                message=(
                    "longitud de conninfo fuera de rango (8..500): "
                    + String(conninfo.byte_length())
                ),
            ).to_error()
        self._state = ArcPointer(_PoolState(conninfo, config))
        if self._state[].conninfo.byte_length() != conninfo.byte_length():
            raise PostgresError(
                severity="ERROR",
                sqlstate=String(SQLCLIENT_UNABLE_TO_ESTABLISH),
                message="discrepancia de longitud en la copia del conninfo",
            ).to_error()

        var now = _now_ms()
        for _ in range(config.min_idle):
            var conn = _open_one(self._state)
            self._state[].idle.append(_Pooled(conn^, now, now))
            self._state[].opened += 1

    def ref(self) -> PoolRef:
        """Un handle copiable sobre este pool, para el contexto de un hilo
        trabajador.

        Returns:
            El `PoolRef`. Comparte el estado de este pool y lo mantiene vivo,
            pero no es un dueño: solo este `ConnectionPool` cierra el pool.
        """
        return PoolRef(self._state)

    def lease(self) raises -> Lease:
        """Toma una conexión en checkout, bloqueando hasta que haya una libre.

        Toma la conexión idle devuelta más recientemente, o abre una nueva si
        el pool está por debajo de `PoolConfig.max_size`, o bloquea en la
        variable de condición del pool hasta que alguien devuelva una. Una
        conexión idle que haya expirado o ya no esté viva se recicla con
        `Connection.reset` antes de entregarla, y se cierra si eso falla.

        Los esperadores no hacen cola. Una conexión que vuelve despierta a uno
        de ellos, y un hilo que llega en ese momento puede tomarla primero --
        así que un esperador puede ser saltado, y `PoolConfig.acquire_timeout_ms`
        y no su lugar en la cola es lo que acota cuánto espera. Es el
        compromiso habitual de un pool (una cola justa cuesta un handoff por
        devolución y mata el throughput bajo carga), y merece la pena saberlo
        antes de leer un histograma de latencias con una cola larga.

        Returns:
            El `Lease`. Úsalo en un bloque `with`; véase `Lease` para lo que
            pasa cuando termina el bloque.

        Raises:
            Error: Un `sqlstate.PostgresError` con SQLSTATE ``53300`` si pasó
                `PoolConfig.acquire_timeout_ms` con todas las conexiones
                ocupadas; ``08003`` si `ConnectionPool.close` ha corrido; o
                ``08001`` si se necesitaba una conexión nueva y no se pudo
                abrir.
        """
        return _lease(self._state)

    def stats(self) -> PoolStats:
        """Una instantánea de los contadores del pool.

        Toma el lock, así que es consistente consigo misma; es una instantánea
        de todos modos, y otro hilo puede haberla cambiado antes de que la
        leas.

        Returns:
            El `PoolStats`. `PoolStats.escaped` por encima de cero es el que
            dispara alertas: significa que el código llamador dejó que un
            manejador sobreviviera a su lease.
        """
        return _stats(self._state)

    def reap(self):
        """Cierra conexiones idle que han caducado, y rellena de nuevo.

        Cierra toda conexión idle por encima de `PoolConfig.max_idle_ms` o de
        `PoolConfig.max_lifetime_ms`, sin bajar nunca de `PoolConfig.min_idle`,
        y luego abre lo que haga falta para volver *a* `PoolConfig.min_idle`.
        Seguro de llamar desde cualquier hilo, en cualquier momento, tantas
        veces como quieras.

        Este es el tick de mantenimiento del pool, y deliberadamente es tuyo
        llamarlo en lugar de un hilo propio del pool; el docstring del módulo
        dice por qué. Un servicio que arrienda al menos de vez en cuando no lo
        necesita -- el mismo envejecimiento ocurre en el checkout -- pero uno
        que se queda callado toda la noche sí, o mantiene sus backends hasta
        la mañana.

        Nunca lanza: una conexión que no se pudo reabrir deja el pool más
        pequeño, y el siguiente `ConnectionPool.lease` lo intentará de nuevo.
        """
        _reap(self._state)

    def close(self):
        """Cierra toda conexión idle y rechaza todo lease posterior.
        Idempotente.

        Seguro de llamar con leases vivos, y no los toca: una conexión que otro
        hilo está usando es de ese hilo, y meterse en ella es exactamente la
        carrera que este módulo existe para prevenir. Cada lease vivo encuentra
        el pool cerrado cuando termina y cierra su conexión en lugar de
        devolverla al pool, así que el pool se vacía según van volviendo sus
        leases. `PoolStats.busy` es cuántos siguen fuera.

        Los esperadores bloqueados en `ConnectionPool.lease` se despiertan y
        lanzan ``08003``.
        """
        var view = _lock(self._state)
        self._state[].closed = True
        var doomed = List[_Pooled]()
        while len(self._state[].idle) > 0:
            doomed.append(self._state[].idle.pop())
        self._state[].discarded += len(doomed)
        self._state[].cond.broadcast()
        view.unlock()
        # Cerradas fuera del lock: PQfinish es una syscall, y nada más puede
        # alcanzarlas -- están fuera de la lista idle y nadie las tiene.
        _ = doomed^


# ===----------------------------------------------------------------------===#
# La implementación que el pool y sus refs comparten
# ===----------------------------------------------------------------------===#


def _stats(state: ArcPointer[_PoolState]) -> PoolStats:
    """Lee todos los contadores bajo el lock.

    Args:
        state: El estado compartido del pool.

    Returns:
        Una instantánea consistente.
    """
    var view = _lock(state)
    var out = PoolStats(
        idle=len(state[].idle),
        busy=state[].busy,
        opened=state[].opened,
        recycled=state[].recycled,
        discarded=state[].discarded,
        escaped=state[].escaped,
        waits=state[].waits,
        timeouts=state[].timeouts,
    )
    view.unlock()
    return out


def _lease(state: ArcPointer[_PoolState]) raises -> Lease:
    """Toma una conexión en checkout. Véase `ConnectionPool.lease`.

    El bucle termina: cada vuelta o devuelve, o lanza, o elimina una conexión
    del pool para siempre, o bloquea hasta el deadline. Un servidor que está
    rechazando conexiones, por tanto, hace fallar al llamador en lugar de
    girar sobre él.

    Args:
        state: El estado compartido del pool.

    Returns:
        El lease.

    Raises:
        Error: Un `sqlstate.PostgresError`; véase `ConnectionPool.lease`.
    """
    var timeout_ms = state[].config.acquire_timeout_ms
    var deadline = _now_ms() + timeout_ms if timeout_ms > 0 else 0

    var view = _lock(state)
    while True:
        if state[].closed:
            view.unlock()
            raise _closed_pool_error().to_error()

        if len(state[].idle) > 0:
            # La devuelta más recientemente primero: las conexiones calientes
            # siguen calientes y las frías se acumulan por delante, donde las
            # encuentra el recolector.
            var entry = state[].idle.pop()
            state[].busy += 1
            view.unlock()
            var checked = _check_out(state, entry^)
            if checked:
                return checked.take()
            # Esa estaba más allá del reciclaje y se ha cerrado y contado; prueba
            # otra vez desde el principio.
            view = _lock(state)
            continue

        if len(state[].idle) + state[].busy < state[].config.max_size:
            state[].busy += 1
            view.unlock()
            var conn: Connection
            try:
                # Abrir bloquea, así que ocurre con el mutex liberado; el hueco
                # de busy de arriba es lo que impide que el pool se pase de
                # max_size mientras varios llamadores abren a la vez.
                conn = _open_one(state)
            except e:
                _release_slot(state, discarded=False)
                raise e
            var opened_at = _now_ms()
            var counted = _lock(state)
            state[].opened += 1
            counted.unlock()
            return Lease(state, conn^, opened_at)

        if timeout_ms > 0 and _now_ms() >= deadline:
            state[].timeouts += 1
            view.unlock()
            raise _timed_out_error().to_error()

        state[].waits += 1
        var remaining = deadline - _now_ms() if timeout_ms > 0 else 0
        if timeout_ms > 0 and remaining < 1:
            remaining = 1
        state[].cond.timed_wait(view, remaining)
        # El mutex vuelve a estar tomado aquí; el bucle re-evalúa cada
        # predicado, que es lo que hace inofensivo un wakeup espurio.


def _check_out(
    state: ArcPointer[_PoolState], var entry: _Pooled
) -> Optional[Lease]:
    """Valida una conexión idle y la convierte en lease, o la descarta.

    El hueco de busy ya está reservado por el llamador. En caso de fallo se
    libera el hueco y se destruye la conexión, así que el llamador puede
    simplemente volver a iterar.

    Args:
        state: El estado compartido del pool.
        entry: La conexión idle, ya fuera de la lista idle.

    Returns:
        El lease, o `None` si la conexión estaba más allá de toda salvación.
    """
    var now = _now_ms()
    var stale = _expired(state, entry, now)
    var opened_at = entry.opened_at_ms
    # Sacado de la entrada desde el principio: mover un campo fuera de un
    # struct propio en algunas ramas y no en otras es lo que Mojo se niega a
    # hacer, y un local se mueve libremente.
    var conn = entry^.take()
    var dead = state[].config.validate_on_checkout and not conn.is_alive()

    if not stale and not dead:
        return Optional(Lease(state, conn^, opened_at))

    # Reciclar en el sitio en lugar de pagar por un PGconn nuevo: PQreset
    # reutiliza el handle y el conninfo ya parseado. Nada más sostiene esta
    # conexión -- vino de la lista idle -- así que la nueva sesión no puede
    # sorprender a un manejador que sobrevivió a un lease. (El camino de escape
    # nunca resetea, precisamente porque ahí tal manejador existe.)
    if conn.reset():
        var counted = _lock(state)
        state[].recycled += 1
        counted.unlock()
        return Optional(Lease(state, conn^, _now_ms()))

    _release_slot(state, discarded=True)
    return None


def _reap(state: ArcPointer[_PoolState]):
    """Caduca conexiones idle y rellena de nuevo hasta `PoolConfig.min_idle`.

    Args:
        state: El estado compartido del pool.
    """
    var now = _now_ms()
    var doomed = List[_Pooled]()
    var deficit = 0

    var view = _lock(state)
    if not state[].closed:
        var min_idle = state[].config.min_idle
        # La lista idle está ordenada de más antigua a más nueva, así que todo
        # lo recolectable está por delante; para en el primer superviviente.
        while len(state[].idle) > min_idle:
            if not _expired(state, state[].idle[0], now):
                break
            doomed.append(state[].idle.pop(0))
        state[].discarded += len(doomed)
        var have = len(state[].idle) + state[].busy
        if have < min_idle:
            deficit = min_idle - have
    view.unlock()
    _ = doomed^

    for _ in range(deficit):
        try:
            var conn = _open_one(state)
            var opened_at = _now_ms()
            var counted = _lock(state)
            if state[].closed:
                counted.unlock()
                return
            state[].idle.append(_Pooled(conn^, opened_at, opened_at))
            state[].opened += 1
            state[].cond.signal()
            counted.unlock()
        except:
            # El servidor no está aceptando conexiones. Deja el pool corto; el
            # siguiente lease lo intentará de nuevo y reportará el fallo a
            # alguien que pueda actuar sobre él.
            return
