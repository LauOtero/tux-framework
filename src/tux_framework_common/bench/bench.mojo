"""Arnés de benchmarks autoalojado para Mojo 1.3: descubrimiento, calibración,
muestreo por iteración o batched, informe JSON/CSV y verificación de estabilidad.
"""

from std.benchmark.compiler import keep
from std.ffi import external_call
from std.math import sqrt, round
from std.reflection import get_function_name
from std.sys import (
    argv, exit, has_accelerator, num_logical_cores,
    num_performance_cores, num_physical_cores, CompilationTarget,
)
from std.time import perf_counter_ns


# ── Métricas ────────────────────────────────────────────────────────────────

@fieldwise_init
struct Metric(Copyable, Movable):
    """Unidad de la tasa y del conteo por iteración."""
    var name: String
    var unit: String
    var base_unit: String

    @staticmethod
    @inline(.always)
    def bytes() -> Self: return Self("bytes", "GB/s", "B/s")
    @staticmethod
    @inline(.always)
    def elements() -> Self: return Self("elements", "GElems/s", "Elems/s")
    @staticmethod
    @inline(.always)
    def flops() -> Self: return Self("flops", "GFLOPS/s", "FLOPS/s")


# ── Máquina ─────────────────────────────────────────────────────────────────

@inline(.nodebug)
def _cstr(s: StringSpan) -> List[UInt8]:
    var out = List[UInt8]()
    for b in String(s).as_bytes(): out.append(b)
    out.append(0)
    return out^

def _sysctl_str(name: StringSpan) -> String:
    var key = _cstr(name)
    var size = List[UInt64](length=1, fill=UInt64(512))
    var buf = List[UInt8](length=512, fill=UInt8(0))
    if external_call["sysctlbyname", Int32](
        key.unsafe_ptr(), buf.unsafe_ptr(), size.unsafe_ptr(), Int(0), Int(0)
    ) != 0: return String("")
    var out = String("")
    for i in range(Int(size[0])):
        if buf[i] == 0: break
        out += chr(Int(buf[i]))
    return out^

def _sysctl_u64(name: StringSpan) -> Int:
    var key = _cstr(name)
    var size = List[UInt64](length=1, fill=UInt64(8))
    var val = List[UInt64](length=1, fill=UInt64(0))
    if external_call["sysctlbyname", Int32](
        key.unsafe_ptr(), val.unsafe_ptr(), size.unsafe_ptr(), Int(0), Int(0)
    ) != 0: return 0
    return Int(val[0])

def _proc_field(path: StringSpan, key: StringSpan) -> String:
    try:
        with open(String(path), "r") as f:
            for line in f.read().split("\n"):
                var colon = line.find(":").or_else(-1)
                if colon < 0: continue
                if String(line[byte = 0 : colon]).strip() == String(key):
                    return String(String(line[byte=colon + 1 :]).strip())
    except: pass
    return String("")

@fieldwise_init
struct Host(Copyable, Movable):
    """Máquina donde se midió: CPU, SO, arquitectura, núcleos y memoria."""
    var cpu: String
    var os: String
    var arch: String
    var physical_cores: Int
    var logical_cores: Int
    var performance_cores: Int
    var memory_bytes: Int
    var accelerator: Bool

    @staticmethod
    def detect() -> Self:
        var cpu = String(""); var memory = 0
        comptime if CompilationTarget.is_macos():
            cpu = _sysctl_str("machdep.cpu.brand_string")
            memory = _sysctl_u64("hw.memsize")
        elif CompilationTarget.is_linux():
            cpu = _proc_field("/proc/cpuinfo", "model name")
            var kb = _proc_field("/proc/meminfo", "MemTotal")
            var digits = String("")
            for ch in kb:
                if ch >= "0" and ch <= "9": digits += ch
                else: break
            if len(digits.codepoints()) > 0:
                try: memory = Int(digits) * 1024
                except: memory = 0
        var os = String("unknown")
        comptime if CompilationTarget.is_macos(): os = String("macos")
        elif CompilationTarget.is_linux(): os = String("linux")
        var arch = String("unknown")
        comptime if CompilationTarget.is_x86(): arch = String("x86_64")
        elif CompilationTarget.has_neon(): arch = String("arm64")
        return Self(
            cpu^, os^, arch^, num_physical_cores(), num_logical_cores(),
            num_performance_cores(), memory, has_accelerator(),
        )

    @inline(.always)
    def summary(self) -> String:
        var out = self.cpu if len(self.cpu.codepoints()) > 0 else String("unknown cpu")
        out += String(" | ", self.os, "/", self.arch, " | ", self.physical_cores, " cores")
        if self.performance_cores != self.physical_cores:
            out += String(" (", self.performance_cores, " performance)")
        if self.memory_bytes > 0:
            out += String(" | ", self.memory_bytes // (1024 * 1024 * 1024), " GiB")
        return out^

    @inline(.always)
    def as_json(self) -> String:
        return String(
            '{"cpu": "', self.cpu, '", "os": "', self.os, '", "arch": "', self.arch,
            '", "physical_cores": ', self.physical_cores,
            ', "logical_cores": ', self.logical_cores,
            ', "performance_cores": ', self.performance_cores,
            ', "memory_bytes": ', self.memory_bytes,
            ', "accelerator": ', "true" if self.accelerator else "false", "}",
        )


# ── Reloj ───────────────────────────────────────────────────────────────────

def _timer_resolution_ns() -> Float64:
    comptime N = 512
    var t0 = perf_counter_ns()
    for _ in range(N): keep(perf_counter_ns())
    var call_ns = Float64(perf_counter_ns() - t0) / Float64(N)
    comptime TICKS = 32
    comptime SPIN_LIMIT = 1_000_000
    var ticks = List[Float64](capacity=TICKS)
    for _ in range(TICKS):
        var start = perf_counter_ns(); var now = start; var spins = 0
        while now == start and spins < SPIN_LIMIT:
            now = perf_counter_ns(); spins += 1
        if now != start: ticks.append(Float64(now - start))
    var tick_ns = _percentile(ticks, 0.5)
    var floor = call_ns if call_ns > tick_ns else tick_ns
    return floor if floor > 0.0 else 1.0

@inline(.nodebug)
def _next_rand(mut state: UInt64) -> UInt64:
    state ^= state >> 12
    state ^= state << 25
    state ^= state >> 27
    return state * UInt64(0x2545F4914F6CDD1D)


# ── Referencia de velocidad ─────────────────────────────────────────────────

comptime _REFERENCE_INNER = 1024
comptime _REFERENCE_TARGET_NS = 1_000_000.0
comptime _REFERENCE_MAX_REPS = 1 << 22
comptime _REFERENCE_SETTLE_MIN_NS = 250_000_000.0
comptime _REFERENCE_SETTLE_CAP_NS = 1_000_000_000.0

def _reference_kernel(reps: Int) -> UInt64:
    var acc = UInt64(0x2545F4914F6CDD1D)
    for _ in range(reps):
        for i in range(_REFERENCE_INNER):
            acc = acc * UInt64(6364136223846793005) + UInt64(i) + UInt64(1)
    return acc

def _reference_once(reps: Int) -> Float64:
    var t0 = perf_counter_ns()
    var acc = _reference_kernel(reps)
    var dt = Float64(perf_counter_ns() - t0)
    keep(acc)
    return dt

def _grow_reference_reps(var reps: Int) -> Int:
    if reps < 1: reps = 1
    while reps < _REFERENCE_MAX_REPS:
        var dt = _reference_once(reps)
        if dt >= _REFERENCE_TARGET_NS: break
        if dt <= 0.0: reps = min(reps * 8, _REFERENCE_MAX_REPS)
        else:
            var scaled = Float64(reps) * _REFERENCE_TARGET_NS / dt * 1.2
            reps = min(max(Int(scaled), reps + 1), _REFERENCE_MAX_REPS)
    return reps

def _reference_ns(reps: Int) -> Float64:
    var best = _reference_once(reps)
    for _ in range(2):
        var dt = _reference_once(reps)
        if dt < best: best = dt
    return best

def _calibrate_reference() -> Int:
    var reps = _grow_reference_reps(1)
    var start = perf_counter_ns(); var best = _reference_ns(reps); var flat = 0
    while True:
        var elapsed = Float64(perf_counter_ns() - start)
        if elapsed >= _REFERENCE_SETTLE_CAP_NS: break
        if flat >= 2 and elapsed >= _REFERENCE_SETTLE_MIN_NS: break
        var now = _reference_ns(reps)
        if now < best: best = now; flat = 0
        elif now <= best * 1.01: flat += 1
        else: flat = 0
    return _grow_reference_reps(reps)


# ── Benchmark ───────────────────────────────────────────────────────────────

struct Benchmark:
    """Cronometra un closure y registra el total. `sample_each` activa el
    muestreo por iteración."""
    var num_iters: Int
    var elapsed: Int
    var metric: Optional[Metric]
    var count: Int
    var sample_each: Bool
    var max_samples: Int
    var samples_ns: List[Float64]
    var samples_seen: Int
    var _rng: UInt64

    def __init__(
        out self, num_iters: Int, *, sample_each: Bool = False,
        max_samples: Int = 0, seed: UInt64 = 0x9E3779B97F4A7C15,
    ):
        self.num_iters = num_iters; self.elapsed = 0
        self.metric = None; self.count = 0
        self.sample_each = sample_each; self.max_samples = max_samples
        self.samples_ns = List[Float64](); self.samples_seen = 0
        self._rng = seed if seed != 0 else UInt64(0x9E3779B97F4A7C15)

    @inline(.always)
    def throughput(mut self, var metric: Metric, count: Int):
        self.metric = metric^; self.count = count

    @inline(.always)
    def _offer(mut self, sample_ns: Float64):
        self.samples_seen += 1
        var ptr = self.samples_ns.unsafe_ptr()
        if len(self.samples_ns) < self.max_samples:
            self.samples_ns.append(sample_ns); return
        var j = Int(_next_rand(self._rng) % UInt64(self.samples_seen))
        if j < self.max_samples: ptr[j] = sample_ns

    def warmup[F: def() raises -> None](mut self, f: F, reps: Int) raises:
        for _ in range(reps): f()

    def iter[F: def() raises -> None](mut self, f: F) raises:
        if not self.sample_each:
            var t0 = perf_counter_ns()
            for _ in range(self.num_iters): f()
            self.elapsed = perf_counter_ns() - t0; return
        var total = 0
        for _ in range(self.num_iters):
            var t0 = perf_counter_ns(); f()
            var dt = perf_counter_ns() - t0; total += dt
            self._offer(Float64(dt))
        self.elapsed = total


# ── Resultado ───────────────────────────────────────────────────────────────

struct BenchResult(Copyable, Movable):
    """Estadísticas de un benchmark. En modo per-iteration se calculan sobre
    `samples_ns`; en batched, sobre `runs_ns`."""
    var name: String
    var iters: Int
    var runs_ns: List[Float64]
    var metric: Optional[Metric]
    var count: Int
    var samples_ns: List[Float64]
    var per_iteration: Bool
    var samples_seen: Int
    var reference_ns: Float64
    var reference_ratio: Float64

    def __init__(out self, var name: String, iters: Int, var runs_ns: List[Float64],
                 var metric: Optional[Metric], count: Int):
        self.name = name^; self.iters = iters; self.runs_ns = runs_ns^
        self.metric = metric^; self.count = count
        self.samples_ns = List[Float64](); self.per_iteration = False
        self.samples_seen = 0; self.reference_ns = 0.0; self.reference_ratio = 1.0

    @staticmethod
    def sampled(var name: String, iters: Int, var runs_ns: List[Float64],
               var metric: Optional[Metric], count: Int,
               var samples_ns: List[Float64], samples_seen: Int) -> Self:
        var r = Self(name^, iters, runs_ns^, metric^, count)
        r.samples_ns = samples_ns^; r.per_iteration = True; r.samples_seen = samples_seen
        return r^

    @inline(.always)
    def sampling(self) -> String:
        return String("per-iteration") if self.per_iteration else String("batched")

    @inline(.always)
    def num_samples(self) -> Int: return len(self.samples_ns)

    @inline(.always)
    def subsampled(self) -> Bool:
        return self.per_iteration and self.samples_seen > len(self.samples_ns)

    @inline(.always)
    def has_percentiles(self) -> Bool:
        return self.per_iteration and len(self.samples_ns) > 0

    @inline(.always)
    def headline_ns(self) -> Float64:
        var p50 = self.p50_ns()
        return p50.value() if p50 else self.mean_ns()

    @inline(.always)
    def contended(self, tolerance: Float64) -> Bool:
        return self.reference_ns > 0.0 and self.reference_ratio > 1.0 + tolerance

    @inline(.always)
    def mean_ns(self) -> Float64:
        return _mean(self.samples_ns) if self.per_iteration else _mean(self.runs_ns)

    @inline(.always)
    def min_ns(self) -> Float64:
        return _min(self.samples_ns) if self.per_iteration else _min(self.runs_ns)

    @inline(.always)
    def max_ns(self) -> Float64:
        return _max(self.samples_ns) if self.per_iteration else _max(self.runs_ns)

    @inline(.always)
    def median_ns(self) -> Float64:
        return (_percentile(self.samples_ns, 0.5) if self.per_iteration
                else _percentile(self.runs_ns, 0.5))

    @inline(.always)
    def stddev_ns(self) -> Float64:
        return _stddev(self.samples_ns) if self.per_iteration else _stddev(self.runs_ns)

    @inline(.always)
    def total_ns(self) -> Float64:
        return _sum(self.samples_ns) if self.per_iteration else _sum(self.runs_ns)

    @inline(.always)
    def cv(self) -> Float64:
        var m = self.mean_ns()
        return 0.0 if m <= 0.0 else self.stddev_ns() / m

    @inline(.always)
    def percentile_ns(self, q: Float64) -> Optional[Float64]:
        if not self.has_percentiles(): return None
        return _percentile(self.samples_ns, q)

    @inline(.always)
    def p50_ns(self) -> Optional[Float64]: return self.percentile_ns(0.5)
    @inline(.always)
    def p90_ns(self) -> Optional[Float64]: return self.percentile_ns(0.9)
    @inline(.always)
    def p99_ns(self) -> Optional[Float64]: return self.percentile_ns(0.99)
    @inline(.always)
    def p99_9_ns(self) -> Optional[Float64]: return self.percentile_ns(0.999)
    @inline(.always)
    def p99_99_ns(self) -> Optional[Float64]: return self.percentile_ns(0.9999)

    @inline(.always)
    def samples(self) -> List[Float64]: return self.samples_ns

    @inline(.always)
    def outliers_iqr(self, k: Float64 = 1.5) -> Int:
        if not self.has_percentiles(): return 0
        var q1 = _percentile(self.samples_ns, 0.25)
        var q3 = _percentile(self.samples_ns, 0.75)
        var iqr = q3 - q1
        if iqr <= 0.0: return 0
        var lo = q1 - k * iqr; var hi = q3 + k * iqr; var c = 0
        for i in range(len(self.samples_ns)):
            if self.samples_ns[i] < lo or self.samples_ns[i] > hi: c += 1
        return c

    @inline(.always)
    def rate(self) -> Float64:
        var m = self.mean_ns()
        return 0.0 if self.count == 0 or m <= 0.0 else Float64(self.count) / m

    @staticmethod
    @inline(.always)
    def to_csv_header() -> String:
        return String(
            "name,iters,sampling,mean_ns,min_ns,max_ns,median_ns,stddev_ns,"
            "p50_ns,p90_ns,p99_ns,p99_9_ns,p99_99_ns,cv,total_ns,"
            "outliers_iqr,rate,count,metric"
        )

    def to_csv_row(self) -> String:
        var p50 = self.p50_ns(); var p90 = self.p90_ns()
        var p99 = self.p99_ns(); var p99_9 = self.p99_9_ns()
        var p99_99 = self.p99_99_ns()
        var metric_name = self.metric.value().name if self.metric else String("")
        var out = String(
            self.name, ",", self.iters, ",", self.sampling(), ",",
            self.mean_ns(), ",", self.min_ns(), ",", self.max_ns(), ",",
            self.median_ns(), ",", self.stddev_ns(), ",",
        )
        out += (String(p50.value()) if p50 else String("")) + String(",")
        out += (String(p90.value()) if p90 else String("")) + String(",")
        out += (String(p99.value()) if p99 else String("")) + String(",")
        out += (String(p99_9.value()) if p99_9 else String("")) + String(",")
        out += (String(p99_99.value()) if p99_99 else String("")) + String(",")
        out += String(self.cv(), ",", self.total_ns(), ",",
                      self.outliers_iqr(), ",", self.rate(), ",", self.count, ",",
                      metric_name)
        return out^


# ── Estadística vectorizada ─────────────────────────────────────────────────

@inline(.nodebug)
def _sum(values: List[Float64]) -> Float64:
    var n = len(values)
    if n == 0: return 0.0
    var ptr = values.unsafe_ptr()
    comptime W = simd_width_of[DType.float64]()
    var acc = SIMD[DType.float64, W](0.0)
    var i = 0
    while i + W <= n:
        acc += ptr.load[width=W, alignment=1](i)
        i += W
    var total = acc.reduce_add()
    while i < n:
        total += ptr[i]; i += 1
    return total

@inline(.nodebug)
def _mean(values: List[Float64]) -> Float64:
    if len(values) == 0: return 0.0
    return _sum(values) / Float64(len(values))

@inline(.nodebug)
def _min(values: List[Float64]) -> Float64:
    if len(values) == 0: return 0.0
    var lo = values[0]; var ptr = values.unsafe_ptr()
    for i in range(1, len(values)):
        if ptr[i] < lo: lo = ptr[i]
    return lo

@inline(.nodebug)
def _max(values: List[Float64]) -> Float64:
    if len(values) == 0: return 0.0
    var hi = values[0]; var ptr = values.unsafe_ptr()
    for i in range(1, len(values)):
        if ptr[i] > hi: hi = ptr[i]
    return hi

@inline(.nodebug)
def _stddev(values: List[Float64]) -> Float64:
    var n = len(values)
    if n < 2: return 0.0
    var m = _mean(values); var ptr = values.unsafe_ptr()
    var acc = Float64(0)
    for i in range(n):
        var d = ptr[i] - m; acc += d * d
    return sqrt(acc / Float64(n - 1))

@inline(.nodebug)
def _percentile(values: List[Float64], q: Float64) -> Float64:
    var n = len(values)
    if n == 0: return 0.0
    var qq = q
    if qq < 0.0: qq = 0.0
    if qq > 1.0: qq = 1.0
    var s = _sorted(values)
    if n == 1: return s[0]
    var h = qq * Float64(n - 1); var lo = Int(h)
    if lo >= n - 1: return s[n - 1]
    return s[lo] + (s[lo + 1] - s[lo]) * (h - Float64(lo))

@inline(.always)
def _sift_down(mut a: List[Float64], var root: Int, size: Int):
    while True:
        var child = 2 * root + 1
        if child >= size: return
        if child + 1 < size and a[child + 1] > a[child]: child += 1
        if a[root] >= a[child]: return
        var swap = a[root]; a[root] = a[child]; a[child] = swap; root = child

comptime _INSERTION_SORT_MAX = 48

def _sorted(values: List[Float64]) -> List[Float64]:
    var out = values.copy(); var n = len(out)
    if n <= _INSERTION_SORT_MAX:
        for i in range(1, n):
            var v = out[i]; var j = i - 1
            while j >= 0 and out[j] > v:
                out[j + 1] = out[j]; j -= 1
            out[j + 1] = v
        return out^
    for start in range(n // 2 - 1, -1, -1): _sift_down(out, start, n)
    for end in range(n - 1, 0, -1):
        var swap = out[0]; out[0] = out[end]; out[end] = swap
        _sift_down(out, 0, end)
    return out^


# ── Carga del sistema ───────────────────────────────────────────────────────

def _load_average() -> Float64:
    comptime if CompilationTarget.is_macos():
        var key = _cstr("vm.loadavg")
        var size = List[UInt64](length=1, fill=UInt64(32))
        var buf = List[UInt32](length=8, fill=UInt32(0))
        if external_call["sysctlbyname", Int32](
            key.unsafe_ptr(), buf.unsafe_ptr(), size.unsafe_ptr(), Int(0), Int(0)
        ) != 0 or Int(size[0]) < 20 or buf[4] == 0: return -1.0
        return Float64(Int(buf[0])) / Float64(Int(buf[4]))
    elif CompilationTarget.is_linux():
        return _proc_load_average()
    return -1.0

def _proc_load_average() -> Float64:
    try:
        with open("/proc/loadavg", "r") as f:
            var text = f.read()
            var space = text.find(" ").or_else(-1)
            if space <= 0: return -1.0
            return Float64(String(text[byte=0:space]))
    except: return -1.0


# ── Estabilidad ─────────────────────────────────────────────────────────────

struct Stability(Copyable, Movable):
    """Evidencia de la corrida: sondas de referencia, recheck y carga media."""
    var probes_ns: List[Float64]
    var results_ns: List[Float64]
    var rechecked: Bool
    var recheck_name: String
    var recheck_before_ns: Float64
    var recheck_after_ns: Float64
    var load: Float64
    var load_budget: Float64
    var tolerance: Float64

    def __init__(out self, tolerance: Float64 = 0.05, load_budget: Float64 = 0.0):
        self.probes_ns = List[Float64](); self.results_ns = List[Float64]()
        self.rechecked = False; self.recheck_name = String("")
        self.recheck_before_ns = 0.0; self.recheck_after_ns = 0.0
        self.load = -1.0; self.load_budget = load_budget; self.tolerance = tolerance

    @inline(.always)
    def observe(mut self, reference_ns: Float64):
        if reference_ns > 0.0: self.probes_ns.append(reference_ns)

    @inline(.always)
    def observe_result(mut self, reference_ns: Float64):
        self.results_ns.append(reference_ns)

    @inline(.always)
    def observe_load(mut self, load: Float64):
        if load > self.load: self.load = load

    def record_recheck(mut self, var name: String, before_ns: Float64, after_ns: Float64):
        self.rechecked = True; self.recheck_name = name^
        self.recheck_before_ns = before_ns; self.recheck_after_ns = after_ns

    @inline(.always)
    def measured(self) -> Bool: return len(self.probes_ns) > 0
    @inline(.always)
    def baseline_ns(self) -> Float64: return _percentile(self.probes_ns, 0.5)
    @inline(.always)
    def best_ns(self) -> Float64: return _min(self.probes_ns)
    @inline(.always)
    def worst_ns(self) -> Float64: return _max(self.probes_ns)

    @inline(.always)
    def ratio(self, reference_ns: Float64) -> Float64:
        var base = self.baseline_ns()
        if base <= 0.0 or reference_ns <= 0.0: return 1.0
        return reference_ns / base

    @inline(.always)
    def spread(self) -> Float64:
        if not self.measured() or self.best_ns() <= 0.0: return 0.0
        return self.worst_ns() / self.best_ns() - 1.0

    @inline(.always)
    def slowest_ratio(self) -> Float64:
        var worst = 1.0
        for i in range(len(self.results_ns)):
            var r = self.ratio(self.results_ns[i])
            if r > worst: worst = r
        return worst

    @inline(.always)
    def steady(self) -> Bool:
        if not self.measured(): return True
        return self.slowest_ratio() <= 1.0 + self.tolerance

    @inline(.always)
    def recheck_delta(self) -> Float64:
        if not self.rechecked or self.recheck_before_ns <= 0.0: return 0.0
        var d = self.recheck_after_ns / self.recheck_before_ns - 1.0
        return d if d >= 0.0 else -d

    @inline(.always)
    def reproducible(self) -> Bool:
        if not self.rechecked: return True
        return self.recheck_delta() <= self.tolerance

    @inline(.always)
    def quiet(self) -> Bool:
        if self.load < 0.0 or self.load_budget <= 0.0: return True
        return self.load <= self.load_budget

    @inline(.always)
    def ok(self) -> Bool:
        return self.steady() and self.reproducible() and self.quiet()

    def as_json(self) -> String:
        return String(
            '{"ok": ', "true" if self.ok() else "false",
            ', "tolerance": ', self.tolerance,
            ', "reference_probes": ', len(self.probes_ns),
            ', "reference_baseline_ns": ', self.baseline_ns(),
            ', "reference_best_ns": ', self.best_ns(),
            ', "reference_worst_ns": ', self.worst_ns(),
            ', "reference_spread": ', self.spread(),
            ', "slowest_ratio": ', self.slowest_ratio(),
            ', "steady": ', "true" if self.steady() else "false",
            ', "rechecked": ', "true" if self.rechecked else "false",
            ', "recheck_name": "', self.recheck_name,
            '", "recheck_before_ns": ', self.recheck_before_ns,
            ', "recheck_after_ns": ', self.recheck_after_ns,
            ', "recheck_delta": ', self.recheck_delta(),
            ', "reproducible": ', "true" if self.reproducible() else "false",
            ', "load_average": ', self.load,
            ', "load_budget": ', self.load_budget,
            ', "quiet": ', "true" if self.quiet() else "false", "}",
        )


# ── Registro ────────────────────────────────────────────────────────────────

@fieldwise_init
struct _Bench(Copyable):
    comptime bench_type = def(mut Benchmark) thin raises
    var bench_fn: Self.bench_type
    var name: String


# ── Suite ───────────────────────────────────────────────────────────────────

comptime _RESERVOIR_SEED = UInt64(0x9E3779B97F4A7C15)

struct BenchSuite(Movable):
    """Descubre, filtra, ejecuta y reporta benchmarks."""
    var benches: List[_Bench]
    var only: List[String]
    var skip: List[String]
    var list_only: Bool
    var json: Bool
    var csv: Bool
    var out_path: String
    var out_csv_path: String
    var min_runtime_secs: Float64
    var num_warmup_iters: Int
    var num_repetitions: Int
    var max_iters: Int
    var max_samples: Int
    var resolution_factor: Int
    var force_batched: Bool
    var timer_resolution_ns: Float64
    var recheck: Bool
    var strict: Bool
    var stability_tolerance: Float64
    var reference_reps: Int

    def __init__(
        out self, *, min_runtime_secs: Float64 = 1.0, num_warmup_iters: Int = 2,
        num_repetitions: Int = 5, max_iters: Int = 100_000_000,
        max_samples: Int = 20_000, resolution_factor: Int = 100,
        recheck: Bool = True, stability_tolerance: Float64 = 0.05,
    ):
        self.benches = List[_Bench](); self.only = List[String]()
        self.skip = List[String](); self.list_only = False
        self.json = False; self.csv = False
        self.out_path = String(""); self.out_csv_path = String("")
        self.min_runtime_secs = min_runtime_secs
        self.num_warmup_iters = num_warmup_iters
        self.num_repetitions = num_repetitions
        self.max_iters = max_iters; self.max_samples = max_samples
        self.resolution_factor = resolution_factor; self.force_batched = False
        self.timer_resolution_ns = _timer_resolution_ns()
        self.recheck = recheck; self.strict = False
        self.stability_tolerance = stability_tolerance; self.reference_reps = 0

    @inline(.always)
    def register[f: _Bench.bench_type](mut self):
        self.benches.append(_Bench(f, String(get_function_name[f]())))

    def _discover[funcs: Tuple, /](mut self) raises:
        comptime for idx in range(len(funcs)):
            comptime func = funcs[idx]
            comptime if get_function_name[func]().startswith("bench_"):
                self.register[rebind[_Bench.bench_type](func)]()

    @staticmethod
    def run[funcs: Tuple, /](
        *, min_runtime_secs: Float64 = 1.0, num_warmup_iters: Int = 2,
        num_repetitions: Int = 5, max_iters: Int = 100_000_000,
        max_samples: Int = 20_000, resolution_factor: Int = 100,
        recheck: Bool = True, stability_tolerance: Float64 = 0.05,
    ) raises:
        var suite = Self(
            min_runtime_secs=min_runtime_secs, num_warmup_iters=num_warmup_iters,
            num_repetitions=num_repetitions, max_iters=max_iters,
            max_samples=max_samples, resolution_factor=resolution_factor,
            recheck=recheck, stability_tolerance=stability_tolerance,
        )
        suite._discover[funcs]()
        suite.execute()

    def _parse_args(mut self) raises:
        var args = List[StaticString](argv()); var i = 1; var mode = String("")
        while i < len(args):
            var arg = String(args[i])
            match arg:
                case "--list": self.list_only = True; mode = String("")
                case "--json": self.json = True; mode = String("")
                case "--csv": self.csv = True; mode = String("")
                case "--batched": self.force_batched = True; mode = String("")
                case "--strict": self.strict = True; mode = String("")
                case "--no-recheck": self.recheck = False; mode = String("")
                case "--recheck": self.recheck = True; mode = String("")
                case "--out":
                    if i + 1 >= len(args): raise Error("--out necesita ruta")
                    self.out_path = String(args[i + 1]); i += 1; mode = String("")
                case "--out-csv":
                    if i + 1 >= len(args): raise Error("--out-csv necesita ruta")
                    self.out_csv_path = String(args[i + 1]); i += 1; mode = String("")
                case "--repeat":
                    if i + 1 >= len(args): raise Error("--repeat necesita entero")
                    self.num_repetitions = Int(String(args[i + 1])); i += 1; mode = String("")
                case "--target":
                    if i + 1 >= len(args): raise Error("--target necesita número")
                    self.min_runtime_secs = Float64(String(args[i + 1])); i += 1; mode = String("")
                case "--only": mode = String("only")
                case "--skip": mode = String("skip")
                case a if a.startswith("--"): raise Error("bandera desconocida: ", arg)
                case _ if mode == "only": self.only.append(arg)
                case _ if mode == "skip": self.skip.append(arg)
                case _: raise Error("argumento inesperado: ", arg)
            i += 1
        for name in self.only:
            if not self._known(name): raise Error("--only desconocido: ", name)
        for name in self.skip:
            if not self._known(name): raise Error("--skip desconocido: ", name)

    @inline(.always)
    def _known(self, name: String) -> Bool:
        for b in self.benches:
            if b.name == name: return True
        return False

    def _load_budget(self, host: Host) -> Float64:
        var cores = Float64(host.physical_cores)
        if cores <= 0.0: return 0.0
        var budget = cores * 0.5
        return budget if budget > 2.0 else 2.0

    @inline(.always)
    def _index_of(self, name: String) -> Int:
        for i in range(len(self.benches)):
            if self.benches[i].name == name: return i
        return -1

    @inline(.always)
    def _selected(self, name: String) -> Bool:
        for s in self.skip:
            if s == name: return False
        if len(self.only) == 0: return True
        for o in self.only:
            if o == name: return True
        return False

    @inline(.always)
    def _config_json(self) -> String:
        return String(
            '{"min_runtime_secs": ', self.min_runtime_secs,
            ', "num_warmup_iters": ', self.num_warmup_iters,
            ', "num_repetitions": ', self.num_repetitions,
            ', "max_iters": ', self.max_iters,
            ', "max_samples": ', self.max_samples,
            ', "resolution_factor": ', self.resolution_factor,
            ', "timer_resolution_ns": ', self.timer_resolution_ns,
            ', "force_batched": ', "true" if self.force_batched else "false",
            ', "recheck": ', "true" if self.recheck else "false",
            ', "stability_tolerance": ', self.stability_tolerance,
            ', "reference_reps": ', self.reference_reps, "}",
        )

    @inline(.always)
    def _samples_per_iteration(self, per_iter_ns: Float64) -> Bool:
        if self.force_batched or self.max_samples <= 0: return False
        return per_iter_ns >= Float64(self.resolution_factor) * self.timer_resolution_ns

    def _run_one(self, b: _Bench) raises -> BenchResult:
        var target_ns = Int(self.min_runtime_secs * 1e9)
        if target_ns <= 0: target_ns = 100_000_000
        var probe = Benchmark(1); b.bench_fn(probe)
        var metric = probe.metric.copy(); var count = probe.count
        for _ in range(self.num_warmup_iters):
            var warm = Benchmark(1); b.bench_fn(warm)
        var num_iters = 1; var per_iter_ns: Float64
        while True:
            var cal = Benchmark(num_iters); b.bench_fn(cal)
            per_iter_ns = Float64(cal.elapsed) / Float64(num_iters)
            if cal.elapsed >= target_ns or num_iters >= self.max_iters: break
            if cal.elapsed <= 0: num_iters = min(num_iters * 10, self.max_iters)
            else:
                var scaled = Float64(target_ns) * Float64(num_iters) / Float64(cal.elapsed) * 1.2
                num_iters = min(max(Int(scaled), num_iters + 1), self.max_iters)
        var per_iteration = self._samples_per_iteration(per_iter_ns)
        var budget = 0
        if per_iteration and self.num_repetitions > 0:
            budget = self.max_samples // self.num_repetitions
            if budget < 1: budget = 1
        return self._repetitions(
            b, num_iters, per_iteration, budget, self.num_repetitions, metric^, count,
        )

    def _repetitions(
        self, b: _Bench, num_iters: Int, per_iteration: Bool, budget: Int,
        num_repetitions: Int, var metric: Optional[Metric], count: Int,
    ) raises -> BenchResult:
        var runs_ns = List[Float64](capacity=num_repetitions)
        var samples = List[Float64](); var seen = 0
        for rep_index in range(num_repetitions):
            var rep = Benchmark(
                num_iters, sample_each=per_iteration, max_samples=budget,
                seed=_RESERVOIR_SEED + UInt64(rep_index),
            )
            b.bench_fn(rep)
            runs_ns.append(Float64(rep.elapsed) / Float64(num_iters))
            var sptr = rep.samples_ns.unsafe_ptr()
            for i in range(len(rep.samples_ns)): samples.append(sptr[i])
            seen += rep.samples_seen
        if per_iteration and len(samples) > 0:
            return BenchResult.sampled(
                String(b.name), num_iters, runs_ns^, metric^, count, samples^, seen,
            )
        return BenchResult(String(b.name), num_iters, runs_ns^, metric^, count)

    def _recheck_one(self, b: _Bench, first: BenchResult) raises -> Float64:
        var budget = 0
        if first.per_iteration and self.num_repetitions > 0:
            budget = self.max_samples // self.num_repetitions
            if budget < 1: budget = 1
        var again = self._repetitions(
            b, first.iters, first.per_iteration, budget, 1,
            first.metric.copy(), first.count,
        )
        return again.headline_ns()

    def execute(mut self) raises:
        self._parse_args()
        if self.list_only:
            var names = List[String]()
            for b in self.benches: names.append(String(b.name))
            print(_json_string_array(names)); return
        var host = Host.detect()
        self.reference_reps = _calibrate_reference()
        var stability = Stability(
            tolerance=self.stability_tolerance,
            load_budget=self._load_budget(host),
        )
        stability.observe_load(_load_average())
        var references = List[Float64](); var results = List[BenchResult]()
        for b in self.benches:
            if not self._selected(b.name): continue
            if not self.json and not self.csv: print("running", b.name, "...")
            var before = _reference_ns(self.reference_reps)
            references.append(before); stability.observe(before)
            results.append(self._run_one(b))
        var after_last = _reference_ns(self.reference_reps)
        references.append(after_last); stability.observe(after_last)
        for i in range(len(results)):
            var bracketing = references[i]
            if references[i + 1] > bracketing: bracketing = references[i + 1]
            results[i].reference_ns = bracketing
            results[i].reference_ratio = stability.ratio(bracketing)
            stability.observe_result(bracketing)
        if self.recheck and len(results) > 0:
            var idx = self._index_of(results[0].name)
            if idx >= 0:
                if not self.json and not self.csv: print("re-checking", results[0].name, "...")
                var again = self._recheck_one(self.benches[idx], results[0])
                stability.record_recheck(String(results[0].name), results[0].headline_ns(), again)
        stability.observe_load(_load_average())
        if self.json:
            var payload = _json_report(host, self._config_json(), results, stability)
            print(payload)
            if self.out_path.byte_length() > 0:
                with open(self.out_path, "w") as f:
                    f.write(payload); f.write("\n")
        if self.csv:
            var csv_text = _csv_report(results); print(csv_text)
            if self.out_csv_path.byte_length() > 0:
                with open(self.out_csv_path, "w") as f:
                    f.write(csv_text); f.write("\n")
        if not self.json and not self.csv:
            print(host.summary())
            print("clock:", _format_ns(self.timer_resolution_ns), "resolution; per-iteration above",
                  _format_ns(Float64(self.resolution_factor) * self.timer_resolution_ns), "per iteration")
            print(_table(results)); print(_stability_report(stability, results))
        if not self.json and self.out_path.byte_length() > 0:
            var payload = _json_report(host, self._config_json(), results, stability)
            with open(self.out_path, "w") as f:
                f.write(payload); f.write("\n")
            if not self.csv: print("wrote", self.out_path)
        if self.strict and not stability.ok(): exit(1)


# ── Salida ──────────────────────────────────────────────────────────────────

@inline(.always)
def _json_string_array(names: List[String]) -> String:
    var out = String("[")
    for i in range(len(names)):
        if i > 0: out += ", "
        out += '"' + names[i] + '"'
    out += "]"; return out^

@inline(.always)
def _csv_report(results: List[BenchResult]) -> String:
    var out = BenchResult.to_csv_header() + String("\n")
    for i in range(len(results)):
        out += results[i].to_csv_row() + String("\n")
    return out^

def _stability_report(stability: Stability, results: List[BenchResult]) -> String:
    if not stability.measured() and not stability.rechecked:
        return String("machine: not checked")
    if stability.ok():
        var out = String("machine: steady")
        if stability.measured():
            out += String(" — reference work within ",
                          _round(stability.spread() * 100.0, 1), "% across the run")
        if stability.load >= 0.0:
            out += String("; load average ", _round(stability.load, 2))
        if stability.rechecked:
            out += String("; ", stability.recheck_name, " re-timed within ",
                          _round(stability.recheck_delta() * 100.0, 1), "%")
        return out^
    var out = String("machine: NOT STEADY — these numbers are not comparable")
    if not stability.quiet():
        out += String("\n  WARNING: carga media ", _round(stability.load, 2),
                      " en máquina con presupuesto ", _round(stability.load_budget, 2),
                      ". Algo más estaba corriendo; todo puede estar inflado uniformemente.")
    if not stability.steady():
        out += String("\n  WARNING: referencia ",
                      _round((stability.slowest_ratio() - 1.0) * 100.0, 1),
                      "% más lenta en parte de la corrida (",
                      _format_ns(stability.baseline_ns()), " típico, ",
                      _format_ns(stability.worst_ns()), " peor). Filas infladas:")
        var named = String("")
        for i in range(len(results)):
            ref r = results[i]
            if not r.contended(stability.tolerance): continue
            if named.byte_length() > 0: named += ", "
            named += String(r.name, " (+",
                            _round((r.reference_ratio - 1.0) * 100.0, 1), "%)")
        if named.byte_length() > 0: out += String(" ", named)
    if not stability.reproducible():
        out += String("\n  WARNING: ", stability.recheck_name, " re-cronometrado ",
                      _round(stability.recheck_delta() * 100.0, 1),
                      "% lejos (", _format_ns(stability.recheck_before_ns), " → ",
                      _format_ns(stability.recheck_after_ns), "). No reproducible.")
    out += String("\n  Re-ejecuta en máquina ociosa; `--strict` falla si no es confiable.")
    return out^

@inline(.never)
def _json_report(host: Host, config: String, results: List[BenchResult],
                stability: Stability) -> String:
    return String(
        '{"host": ', host.as_json(), ', "config": ', config,
        ', "stability": ', stability.as_json(),
        ', "results": ', _json_results(results), "}",
    )

@inline(.never)
def _json_results(results: List[BenchResult]) -> String:
    var out = String("[\n")
    for i in range(len(results)):
        ref r = results[i]
        out += '  {"name": "' + r.name + '"'
        out += ', "unit": "ns"'
        out += ", " + '"iters": ' + String(r.iters)
        out += ", " + '"reps": ' + String(len(r.runs_ns))
        out += ", " + '"sampling": "' + r.sampling() + '"'
        out += ", " + '"mean_ns": ' + String(r.mean_ns())
        out += ", " + '"min_ns": ' + String(r.min_ns())
        out += ", " + '"max_ns": ' + String(r.max_ns())
        out += ", " + '"median_ns": ' + String(r.median_ns())
        out += ", " + '"stddev_ns": ' + String(r.stddev_ns())
        out += ", " + '"total_ns": ' + String(r.total_ns())
        out += ", " + '"cv": ' + String(r.cv())
        if r.has_percentiles():
            out += ", " + '"p50_ns": ' + String(r.p50_ns().value())
            out += ", " + '"p90_ns": ' + String(r.p90_ns().value())
            out += ", " + '"p99_ns": ' + String(r.p99_ns().value())
            out += ", " + '"p99_9_ns": ' + String(r.p99_9_ns().value())
            out += ", " + '"p99_99_ns": ' + String(r.p99_99_ns().value())
            out += ", " + '"outliers_iqr": ' + String(r.outliers_iqr())
            out += ", " + '"samples": ' + String(r.num_samples())
            out += ", " + '"samples_seen": ' + String(r.samples_seen)
        if r.reference_ns > 0.0:
            out += ", " + '"reference_ns": ' + String(r.reference_ns)
            out += ", " + '"reference_ratio": ' + String(r.reference_ratio)
        out += ", " + '"runs_ns": ['
        for j in range(len(r.runs_ns)):
            if j > 0: out += ", "
            out += String(r.runs_ns[j])
        out += "]"
        if r.metric:
            ref m = r.metric.value()
            out += ", " + '"throughput_metric": "' + m.name + '"'
            out += ", " + '"throughput_unit": "' + m.unit + '"'
            out += ", " + '"throughput_count": ' + String(r.count)
            out += ", " + '"throughput": ' + String(r.rate())
        out += "}"
        if i < len(results) - 1: out += ","
        out += "\n"
    out += "]"; return out^

@inline(.always)
def _format_ns(ns: Float64) -> String:
    if ns < 1_000.0: return _round2(ns) + " ns"
    if ns < 1_000_000.0: return _round2(ns / 1_000.0) + " us"
    if ns < 1_000_000_000.0: return _round2(ns / 1_000_000.0) + " ms"
    return _round2(ns / 1_000_000_000.0) + " s"

@inline(.always)
def _scaled_rate(giga_per_s: Float64, base_unit: String) -> String:
    var per_s = giga_per_s * 1.0e9
    if per_s >= 1.0e9: return _rate_str(per_s / 1.0e9) + String(" G", base_unit)
    if per_s >= 1.0e6: return _rate_str(per_s / 1.0e6) + String(" M", base_unit)
    if per_s >= 1.0e3: return _rate_str(per_s / 1.0e3) + String(" K", base_unit)
    return _rate_str(per_s) + String(" ", base_unit)

@inline(.always)
def _rate_str(v: Float64) -> String:
    if v >= 1.0: return _round(v, 2)
    if v >= 0.1: return _round(v, 3)
    return _round(v, 4)

@inline(.always)
def _round2(v: Float64) -> String: return _round(v, 2)

@inline(.always)
def _round(v: Float64, places: Int) -> String:
    var factor = Float64(1)
    for _ in range(places): factor *= 10.0
    var scaled = round(v * factor) / factor
    var s = String(scaled); var dot = s.find(".").or_else(-1)
    if dot < 0: s += "."; dot = s.byte_length() - 1
    var frac = s.byte_length() - dot - 1
    if frac > places: return String(s[byte = 0 : dot + places + 1])
    while frac < places: s += "0"; frac += 1
    return s^

@inline(.always)
def _pad(var s: String, width: Int) -> String:
    while s.byte_length() < width: s += " "
    return s^

@inline(.always)
def _sampling_cell(r: BenchResult) -> String:
    var cell = String(r.iters, " x ", len(r.runs_ns))
    if not r.per_iteration: return cell + " batched"
    cell += " per-iter"
    if r.subsampled():
        cell += String(" (", r.num_samples(), " of ", r.samples_seen, " kept)")
    return cell^

@inline(.never)
def _table(results: List[BenchResult]) -> String:
    comptime NCOL = 7
    var headers = List[String]()
    headers.append(String("benchmark")); headers.append(String("p50"))
    headers.append(String("p90")); headers.append(String("mean"))
    headers.append(String("min - max")); headers.append(String("iters x reps"))
    headers.append(String("rate"))
    var rows = List[List[String]]()
    for i in range(len(results)):
        ref r = results[i]; var row = List[String]()
        row.append(String(r.name))
        var p50 = r.p50_ns(); var p90 = r.p90_ns()
        row.append(_format_ns(p50.value()) if p50 else String("n/a"))
        row.append(_format_ns(p90.value()) if p90 else String("n/a"))
        row.append(_format_ns(r.mean_ns()))
        row.append(_format_ns(r.min_ns()) + " - " + _format_ns(r.max_ns()))
        row.append(_sampling_cell(r))
        row.append(_scaled_rate(r.rate(), r.metric.value().base_unit) if r.metric else String("-"))
        rows.append(row^)
    var widths = List[Int]()
    for c in range(NCOL):
        var w = headers[c].byte_length()
        for i in range(len(rows)):
            if rows[i][c].byte_length() > w: w = rows[i][c].byte_length()
        widths.append(w)
    var out = String("|")
    for c in range(NCOL): out += " " + _pad(headers[c].copy(), widths[c]) + " |"
    out += "\n|"
    for c in range(NCOL): out += " " + _dashes(widths[c]) + " |"
    for i in range(len(rows)):
        out += "\n|"
        for c in range(NCOL): out += " " + _pad(rows[i][c].copy(), widths[c]) + " |"
    return out^

@inline(.always)
def _dashes(n: Int) -> String:
    var out = String("")
    for _ in range(n): out += "-"
    return out^