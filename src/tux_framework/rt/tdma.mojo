"""Primitivas genéricas de regulación temporal (`tux_framework.rt`).

Aporta dos bloques reutilizables por cualquier consumidor con requisitos de
determinismo temporal, sin asignación dinámica ni dependencias de hardware:

- `TokenBucket`: cubeta de fichas para control de tasa (bytes o eventos) con
  recarga perezosa y aritmética entera (sin coma flotante).
- `TdmaCycle`: ciclo periódico con ventanas contiguas (planificación TDMA),
  cálculo de fase sin división en la ruta caliente y selección de ventana.
"""

from std.collections import Array
from std.format import Writable, Writer

from contracts.errors import HalError, HalErrorKind

comptime MAX_TDMA_WINDOWS: Int = 4


@fieldwise_init
struct TokenBucket(Copyable, Movable, ImplicitlyCopyable, Writable):
    """Cubeta de fichas determinista con recarga perezosa.

    Invariante: `0 <= tokens <= burst`. `last_refill_ns` es la última marca de
    recarga; `0` significa sin recarga previa (la primera recarga recorta a
    `burst`).
    """

    var rate_per_sec: UInt64
    var burst: UInt64
    var tokens: UInt64
    var last_refill_ns: UInt64

    @staticmethod
    def create(rate_per_sec: UInt64, burst: UInt64) -> TokenBucket:
        """Crea una cubeta llena con la tasa y ráfaga indicadas."""
        return TokenBucket(
            rate_per_sec=rate_per_sec,
            burst=burst,
            tokens=burst,
            last_refill_ns=UInt64(0),
        )

    @staticmethod
    def create_by_rate(
        rate_per_sec: UInt64, burst: UInt64, now_ns: UInt64
    ) -> TokenBucket:
        """Crea una cubeta llena anclada a `now_ns`."""
        return TokenBucket(
            rate_per_sec=rate_per_sec,
            burst=burst,
            tokens=burst,
            last_refill_ns=now_ns,
        )

    def refill(mut self, now_ns: UInt64):
        """Recarga fichas por el tiempo transcurrido (satura en `burst`)."""
        guard now_ns >= self.last_refill_ns else:
            self.last_refill_ns = now_ns
            return
        var elapsed = now_ns - self.last_refill_ns
        guard elapsed > UInt64(0) else:
            return
        var add = (
            UInt128(elapsed) * UInt128(self.rate_per_sec)
        ) // UInt128(1_000_000_000)
        var total = UInt128(self.tokens) + add
        if total >= UInt128(self.burst):
            self.tokens = self.burst
        else:
            self.tokens = UInt64(total)
        self.last_refill_ns = now_ns

    def try_consume(mut self, amount: UInt64, now_ns: UInt64) -> Bool:
        """Recarga y consume `amount` fichas si hay disponibles."""
        self.refill(now_ns)
        if amount == UInt64(0):
            return True
        if self.tokens >= amount:
            self.tokens -= amount
            return True
        return False

    def available(self) -> UInt64:
        """Fichas disponibles actualmente (sin recargar)."""
        return self.tokens

    def occupancy_percent(self) -> UInt64:
        """Ocupación de la ráfaga en porcentaje (0 vacía, 100 si agotada)."""
        if self.burst == UInt64(0):
            return UInt64(0)
        var used = UInt64(0)
        if self.tokens <= self.burst:
            used = self.burst - self.tokens
        return (used * UInt64(100)) // self.burst

    def reset(mut self, now_ns: UInt64 = UInt64(0)):
        """Devuelve la cubeta al estado lleno anclado a `now_ns`."""
        self.tokens = self.burst
        self.last_refill_ns = now_ns

    def write_to(self, mut writer: Some[Writer]):
        writer.write(
            t"bucket(rate={self.rate_per_sec}/s burst={self.burst}"
            t" tokens={self.tokens} last={self.last_refill_ns})"
        )


struct TdmaCycle(Copyable, Movable):
    """Ciclo TDMA con ventanas contiguas (hasta 4) y fase sin división."""

    var cycle_ns: UInt64
    var windows: Array[UInt64, MAX_TDMA_WINDOWS]
    var window_count: Int
    var recip: UInt64

    def __init__(out self, cycle_ns: UInt64):
        """Crea un ciclo con una única ventana que cubre todo el período."""
        var cyc = cycle_ns
        if cyc == UInt64(0):
            cyc = UInt64(1_000_000)
        self.cycle_ns = cyc
        self.windows = Array[UInt64, MAX_TDMA_WINDOWS](fill=UInt64(0))
        self.windows[0] = cyc
        self.window_count = 1
        self.recip = (UInt64(0xFFFFFFFFFFFFFFFF) // cyc) + UInt64(1)

    def set_windows(
        mut self,
        windows: ImmPointer[UInt64, _],
        count: Int,
    ) raises HalError:
        """Valida y fija las ventanas (la suma debe igualar `cycle_ns`)."""
        if count < 1 or count > MAX_TDMA_WINDOWS:
            raise HalError(
                kind=HalErrorKind.invalid_argument,
                detail="número de ventanas TDMA fuera de rango",
                device=-1,
            )
        var total = UInt64(0)
        for i in range(count):
            total += windows.unsafe_load(i)
        if total != self.cycle_ns:
            raise HalError(
                kind=HalErrorKind.invalid_argument,
                detail="la suma de ventanas TDMA no coincide con cycle_ns",
                device=-1,
            )
        for i in range(MAX_TDMA_WINDOWS):
            if i < count:
                self.windows[i] = windows.unsafe_load(i)
            else:
                self.windows[i] = UInt64(0)
        self.window_count = count

    def phase_ns(self, now_ns: UInt64) -> UInt64:
        """Fase dentro del ciclo actual en nanosegundos."""
        var q = UInt64(
            (UInt128(now_ns) * UInt128(self.recip)) >> UInt128(64)
        )
        var base = q * self.cycle_ns
        if base > now_ns:
            q -= UInt64(1)
            base = q * self.cycle_ns
        var phase = now_ns - base
        if phase >= self.cycle_ns:
            phase = phase % self.cycle_ns
        return phase

    def window_at(self, now_ns: UInt64) -> Int:
        """Índice de la ventana activa para `now_ns`."""
        var phase = self.phase_ns(now_ns)
        var acc = UInt64(0)
        for i in range(self.window_count):
            acc += self.windows[i]
            if phase < acc:
                return i
        return self.window_count - 1

    def window_remaining_ns(self, now_ns: UInt64) -> UInt64:
        """Nanosegundos restantes de la ventana activa."""
        var phase = self.phase_ns(now_ns)
        var acc = UInt64(0)
        for i in range(self.window_count):
            acc += self.windows[i]
            if phase < acc:
                return acc - phase
        return UInt64(0)

    def write_to(self, mut writer: Some[Writer]):
        writer.write(
            t"tdma(cycle={self.cycle_ns} windows={self.window_count})"
        )
