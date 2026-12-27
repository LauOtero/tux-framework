"""Métricas de latencia de DBBridge sobre ``rt/fastclock``.

``DbMetrics`` envuelve ``LatencyHistogram`` (buckets fijos, sin asignación en
caliente) para exponer p50/p99/WCET/mediana de sentencias y consultas. La
instrumentación de ``Connection`` está desactivada por defecto: cuando
``enabled`` es ``False`` solo cuesta una rama booleana y no llama al reloj.
"""

from std.ffi import _Global

from tux_framework.rt.fastclock import LatencyHistogram, TscClock, read_tsc


@fieldwise_init
struct _ClockBox(Movable):
    """Contenedor de un ``TscClock`` calibrado para ``_Global``."""

    var clock: TscClock


def _make_clock() -> _ClockBox:
    return _ClockBox(TscClock.calibrate())


comptime _CLOCK = _Global["dbbridge_process_clock", _make_clock]


def db_clock() -> TscClock:
    """Reloj TSC calibrado una sola vez por proceso para DBBridge.

    Returns:
        Reloj calibrado; si la calibración falla devuelve un reloj de respaldo
        de 1 Hz (monotónico, sin división por cero).
    """
    try:
        return _CLOCK.get_or_create_ptr()[].clock
    except:
        return TscClock.from_freq(UInt64(1))


def db_now_ms() -> Int:
    """Reloj monótono en milisegundos basado en ``TscClock``.

    Returns:
        Milisegundos desde un punto fijo arbitrario.
    """
    var clock = db_clock()
    return Int(clock.cycles_to_ns(read_tsc()) // UInt64(1_000_000))


struct DbMetrics(Copyable, Movable):
    """Histograma de latencias de operaciones DB (nanosegundos)."""

    var histogram: LatencyHistogram
    var count: UInt64

    def __init__(out self):
        """Crea un histograma vacío."""
        self.histogram = LatencyHistogram()
        self.count = 0

    @inline(.always)
    def record_ns(mut self, latency_ns: UInt64) -> None:
        """Registra una muestra de latencia en nanosegundos."""
        self.histogram.record(latency_ns)
        self.count += 1

    def p50_ns(self) -> UInt64:
        """Percentil 50 de latencia en ns (0 si no hay muestras)."""
        if self.count == 0:
            return 0
        return self.histogram.p50_ns()

    def p99_ns(self) -> UInt64:
        """Percentil 99 de latencia en ns (0 si no hay muestras)."""
        if self.count == 0:
            return 0
        return self.histogram.p99_ns()

    def wcet_ns(self) -> UInt64:
        """Peor latencia observada en ns (0 si no hay muestras)."""
        if self.count == 0:
            return 0
        return self.histogram.wcet_ns()

    def mean_ns(self) -> UInt64:
        """Latencia media en ns (0 si no hay muestras)."""
        if self.count == 0:
            return 0
        return self.histogram.mean_ns()
