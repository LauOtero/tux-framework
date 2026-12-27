"""Reloj calibrado Q32.32, histograma WCET e aislamiento de proceso (tux_framework.rt).

- `TscClock`: conversión TSC→ns sin coma flotante mediante multiplicador
  Q32.32 (`ns = (cycles * mult_q32) >> 32`), calibrado en arranque a partir de
  la frecuencia real del contador (`TscClock.calibrate`) o construido desde una
  frecuencia conocida (`TscClock.from_freq`).
- `LatencyHistogram`: 4096 cubetas de 25 ns en pila (0 malloc), con p50, p99,
  p99.9 y WCET.
- `mlock_all` / `pin_to_cpu` / `pin_to_cpus`: wrappers FFI de `mlockall` y
  `sched_setaffinity` (un núcleo o un conjunto de CPUs/hermanos SMT) con
  códigos de error tipados.
"""

from std.collections import Array
from std.ffi import c_int, c_size_t, external_call
from std.memory import ImmPointer, unsafe_stack_allocation
from std.sys import inlined_assembly
from std.sys.info import CompilationTarget
from std.time import perf_counter_ns

from contracts.errors import HalError, HalErrorKind

comptime BUCKET_NS: UInt64 = 25
comptime HIST_BUCKETS: Int = 4096
comptime HEARTBEAT_TIMEOUT_NS: UInt64 = 2_000_000
comptime MCL_CURRENT: Int32 = 1
comptime MCL_FUTURE: Int32 = 2
comptime AFFINITY_MASK_BYTES: Int = 128
comptime _IS_MACOS = CompilationTarget.is_macos()


def read_tsc() -> UInt64:
    """Lee el contador de ciclos (rdtsc en x86; `perf_counter_ns` en el resto).

    En plataformas no x86 el valor devuelto está en nanosegundos; construir
    entonces `TscClock.from_freq(1_000_000_000)`.
    """
    comptime if CompilationTarget.is_x86():
        var out = unsafe_stack_allocation[2, UInt32]()
        inlined_assembly[
            "rdtsc\n\t"
            "movl %eax, ($0)\n\t"
            "movl %edx, 4($0)",
            NoneType,
            constraints="r,~{eax},~{edx}",
            has_side_effect=True,
        ](out)
        return UInt64(out.unsafe_load(0)) | (
            UInt64(out.unsafe_load(1)) << UInt64(32)
        )
    else:
        return UInt64(perf_counter_ns())


@fieldwise_init
struct TscClock(Copyable, Movable, ImplicitlyCopyable):
    """Conversión TSC → ns en punto fijo Q32.32 (sin float en ruta caliente)."""

    var tsc_freq_hz: UInt64
    var mult_q32: UInt64

    @staticmethod
    def from_freq(tsc_freq_hz: UInt64) -> TscClock:
        """Calcula `mult_q32 = round(1e9 * 2^32 / freq)` una sola vez."""
        if tsc_freq_hz == 0:
            return TscClock(tsc_freq_hz=0, mult_q32=0)
        var num: UInt128 = UInt128(1_000_000_000) << 32
        var mult = UInt64(num / UInt128(tsc_freq_hz))
        return TscClock(tsc_freq_hz=tsc_freq_hz, mult_q32=mult)

    @staticmethod
    def calibrate(window_ns: Int = 1_000_000) -> TscClock:
        """Calibra la frecuencia del contador contra `perf_counter_ns`.

        Mide en una ventana acotada (1 ms por defecto; ejecutar en arranque,
        nunca en tiempo real). En x86 el contador es TSC; en el resto
        `read_tsc` ya devuelve nanosegundos (frecuencia efectiva 1 GHz).
        """
        var w: UInt64 = UInt64(window_ns)
        if w < UInt64(10_000):
            w = UInt64(10_000)
        var t0: UInt64 = UInt64(Int(perf_counter_ns()))
        var c0 = read_tsc()
        var t1 = t0
        while t1 - t0 < w:
            t1 = UInt64(Int(perf_counter_ns()))
        var c1 = read_tsc()
        var dt = t1 - t0
        if dt == UInt64(0) or c1 <= c0:
            return TscClock.from_freq(0)
        var freq = ((c1 - c0) * UInt64(1_000_000_000)) // dt
        return TscClock.from_freq(freq)

    def cycles_to_ns(self, cycles: UInt64) -> UInt64:
        """Convierte una diferencia de ciclos a nanosegundos (2 operaciones)."""
        if self.mult_q32 == 0:
            return cycles
        var prod: UInt128 = UInt128(cycles) * UInt128(self.mult_q32)
        # Redondeo al entero más cercano en ns.
        return UInt64((prod + (UInt128(1) << 31)) >> 32)

    def delta_ns(self, start_tsc: UInt64, end_tsc: UInt64) -> UInt64:
        """Nanosegundos transcurridos entre dos lecturas TSC."""
        guard end_tsc >= start_tsc else:
            return UInt64(0)
        return self.cycles_to_ns(end_tsc - start_tsc)

    def ns_to_cycles(self, ns: UInt64) -> UInt64:
        """Convierte nanosegundos a ciclos del contador (Q32.32 inverso)."""
        if self.tsc_freq_hz == 0:
            return ns
        var prod: UInt128 = UInt128(ns) * UInt128(self.tsc_freq_hz)
        return UInt64(prod // UInt128(1_000_000_000))


def heartbeat_expired(
    last_ns: UInt64, now_ns: UInt64, timeout_ns: UInt64 = HEARTBEAT_TIMEOUT_NS
) -> Bool:
    """True si el heartbeat llevo a cabo más de `timeout_ns` (default 2000 µs)."""
    guard now_ns >= last_ns else:
        return False
    return (now_ns - last_ns) > timeout_ns


comptime SPIKE_THRESHOLD_NS: UInt64 = 10_000
"""Umbral de pico (> 10 µs) monitorizado por `LatencyHistogram`."""

comptime _BUCKET_RECIP: UInt64 = (0xFFFFFFFFFFFFFFFF // BUCKET_NS) + 1


@align(64)
struct LatencyHistogram(Copyable, Movable):
    """Histograma estático de latencia con resolución de 25 ns (0 malloc)."""

    var counts: Array[UInt32, HIST_BUCKETS]
    var samples: UInt32
    var overflow: UInt32
    var spikes: UInt32
    var min_ns: UInt64
    var max_ns: UInt64
    var total_ns: UInt64
    var sum_sq_ns: UInt64

    def __init__(out self):
        self.counts = Array[UInt32, HIST_BUCKETS](fill=UInt32(0))
        self.samples = 0
        self.overflow = 0
        self.spikes = 0
        self.min_ns = 0xFFFFFFFFFFFFFFFF
        self.max_ns = 0
        self.total_ns = 0
        self.sum_sq_ns = 0

    def record(mut self, latency_ns: UInt64):
        """Registra una muestra; índice por recíproco (sin `idiv`)."""
        # floor(n / 25) == (n * recip) >> 64 para todo n < 2^63.
        var idx = Int((UInt128(latency_ns) * UInt128(_BUCKET_RECIP)) >> 64)
        if idx >= HIST_BUCKETS:
            idx = HIST_BUCKETS - 1
            self.overflow += 1
        self.counts[idx] += 1
        self.samples += 1
        self.total_ns += latency_ns
        self.sum_sq_ns += latency_ns * latency_ns
        if latency_ns < self.min_ns:
            self.min_ns = latency_ns
        if latency_ns > self.max_ns:
            self.max_ns = latency_ns
        if latency_ns > SPIKE_THRESHOLD_NS:
            self.spikes += 1

    def min_ns_observed(self) -> UInt64:
        """Menor latencia registrada (0 si no hay muestras)."""
        if self.samples == 0:
            return UInt64(0)
        return self.min_ns

    def mean_ns(self) -> UInt64:
        if self.samples == 0:
            return UInt64(0)
        return self.total_ns // UInt64(self.samples)

    def stddev_ns(self) -> UInt64:
        """Desviación estándar poblacional aproximada en ns (0 si sin muestras)."""
        if self.samples == 0:
            return UInt64(0)
        var n = UInt128(self.samples)
        var mean_sq = (UInt128(self.total_ns) * UInt128(self.total_ns)) // n
        var ex2 = UInt128(self.sum_sq_ns)
        if ex2 <= mean_sq:
            return UInt64(0)
        var diff = ex2 - mean_sq
        var variance = diff // n
        # Raíz entera por bisección (coste acotado, sin float).
        var lo = UInt128(0)
        var hi = variance
        while lo < hi:
            var mid = (lo + hi + UInt128(1)) >> 1
            if mid * mid <= variance:
                lo = mid
            else:
                hi = mid - 1
        return UInt64(lo)

    def spike_count(self) -> UInt32:
        """Número de muestras que excedieron `SPIKE_THRESHOLD_NS` (10 µs)."""
        return self.spikes

    def percentile_permille(self, permille: Int) -> UInt64:
        """Percentil en permil (0..1000) redondeado al borde superior de cubeta."""
        if self.samples == 0 or permille <= 0:
            return 0
        var target = (Int(self.samples) * permille + 999) // 1000
        if target < 1:
            target = 1
        var acc = 0
        for i in range(HIST_BUCKETS):
            acc += Int(self.counts[i])
            if acc >= target:
                return UInt64(i + 1) * BUCKET_NS
        return UInt64(HIST_BUCKETS) * BUCKET_NS

    def p50_ns(self) -> UInt64:
        return self.percentile_permille(500)

    def p99_ns(self) -> UInt64:
        return self.percentile_permille(990)

    def p999_ns(self) -> UInt64:
        return self.percentile_permille(999)

    def wcet_ns(self) -> UInt64:
        """Peor latencia observada (no el borde de cubeta)."""
        return self.max_ns


@fieldwise_init
struct Watchdog(Copyable, Movable, ImplicitlyCopyable):
    """Watchdog software determinista sobre reloj monotónico en ns."""

    var timeout_ns: UInt64
    var last_ns: UInt64
    var armed: Bool

    @staticmethod
    def create(timeout_ns: UInt64) -> Watchdog:
        return Watchdog(timeout_ns=timeout_ns, last_ns=0, armed=False)

    def kick(mut self, now_ns: UInt64):
        self.last_ns = now_ns
        self.armed = True

    def elapsed_ns(self, now_ns: UInt64) -> UInt64:
        guard self.armed and now_ns >= self.last_ns else:
            return UInt64(0)
        return now_ns - self.last_ns

    def expired(self, now_ns: UInt64) -> Bool:
        guard self.armed else:
            return False
        return heartbeat_expired(self.last_ns, now_ns, self.timeout_ns)


def mlock_all(flags: Int32 = MCL_CURRENT | MCL_FUTURE) -> Int32:
    """Bloquea la memoria del proceso en RAM física (`mlockall`).

    Devuelve 0 en éxito o el código de error del sistema (errno) sin abortar.
    En macOS, donde `mlockall` no existe, devuelve -1 (degradación segura).
    """
    comptime if _IS_MACOS:
        return Int32(-1)
    else:
        return Int32(external_call["mlockall", c_int](c_int(flags)))


def affinity_cpu_mask(cpu: Int) -> Array[UInt8, AFFINITY_MASK_BYTES]:
    """Construye la máscara `cpu_set_t` (1024 bits) con sólo `cpu` activo."""
    var mask = Array[UInt8, AFFINITY_MASK_BYTES](fill=UInt8(0))
    if cpu >= 0 and cpu < AFFINITY_MASK_BYTES * 8:
        mask[cpu // 8] = UInt8(1 << UInt8(cpu % 8))
    return mask^


def affinity_mask_for_cpus(
    cpus: ImmPointer[UInt32, _], count: Int
) -> Array[UInt8, AFFINITY_MASK_BYTES]:
    """Construye la máscara `cpu_set_t` con los `count` CPUs indicados.

    Las CPUs fuera de `[0, 1024)` se ignoran; usar `pin_to_cpus` para validar.
    """
    var mask = Array[UInt8, AFFINITY_MASK_BYTES](fill=UInt8(0))
    var limit = AFFINITY_MASK_BYTES * 8
    for i in range(count):
        var cpu = Int(cpus.unsafe_load(i))
        if cpu >= 0 and cpu < limit:
            mask[cpu // 8] |= UInt8(1 << UInt8(cpu % 8))
    return mask^


def _apply_affinity_mask(
    mask: Array[UInt8, AFFINITY_MASK_BYTES]
) raises HalError:
    comptime if _IS_MACOS:
        raise HalError(
            kind=HalErrorKind.not_supported,
            detail="sched_setaffinity no disponible en macOS",
            device=-1,
        )
    var rc = external_call["sched_setaffinity", c_int, num_fixed_args=3](
        c_int(0),
        c_size_t(AFFINITY_MASK_BYTES),
        UInt64(Int(mask.unsafe_ptr())),
    )
    guard rc == 0 else:
        raise HalError(
            kind=HalErrorKind.device_fault,
            detail="sched_setaffinity falló",
            device=-1,
        )


def pin_to_cpu(cpu: Int) raises HalError:
    """Fija el hilo llamador al núcleo `cpu` con `sched_setaffinity`.

    En macOS no existe afinidad de CPU por hilo: lanza `not_supported` para que
    la capa RT degrade a tiempo real blando.
    """
    guard cpu >= 0 and cpu < AFFINITY_MASK_BYTES * 8 else:
        raise HalError(
            kind=HalErrorKind.invalid_argument,
            detail="cpu fuera de [0, 1024)",
            device=-1,
        )
    var mask = affinity_cpu_mask(cpu)
    _apply_affinity_mask(mask)


def pin_to_cpus(cpus: ImmPointer[UInt32, _], count: Int) raises HalError:
    """Fija el hilo llamador al conjunto de `count` CPUs (p. ej. hermanos SMT).

    Todos los índices deben estar en `[0, 1024)`; `count <= 0` es inválido.
    En macOS lanza `not_supported` para degradar de forma segura.
    """
    guard count > 0 else:
        raise HalError(
            kind=HalErrorKind.invalid_argument,
            detail="conjunto de CPUs vacío",
            device=-1,
        )
    var limit = AFFINITY_MASK_BYTES * 8
    for i in range(count):
        var cpu = Int(cpus.unsafe_load(i))
        guard cpu >= 0 and cpu < limit else:
            raise HalError(
                kind=HalErrorKind.invalid_argument,
                detail="cpu fuera de [0, 1024)",
                device=-1,
            )
    var mask = affinity_mask_for_cpus(cpus, count)
    _apply_affinity_mask(mask)
