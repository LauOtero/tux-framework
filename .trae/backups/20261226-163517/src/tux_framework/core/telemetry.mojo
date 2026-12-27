"""Telemetría de coste cero (F2).

Los contadores se compilan solo cuando `-Dtux_framework_TELEMETRY=true`
(`ENABLE_TELEMETRY`). Sin el flag, los `Array` tienen longitud 0 y
`Telemetry` ocupa 0 bytes en `Runtime`; `begin_cycles`/`elapsed_cycles` se
pliegan a cero y no se emite código de medición ni contadores.

Métricas capturadas: llamadas por `(OpId, Tier, BackendId)`, degradaciones
acelerador→CPU, ciclos TSC acumulados (`rdtsc` en x86, `perf_counter_ns` en
otras arquitecturas) y bytes procesados.
"""

from std.collections import Array
from std.sys import inlined_assembly
from std.sys.defines import get_defined_bool
from std.sys.info import CompilationTarget
from std.memory import unsafe_stack_allocation
from std.time import perf_counter_ns

from contracts.domain import BackendId
from tux_framework.dispatch.table import OpId, Tier

comptime ENABLE_TELEMETRY = get_defined_bool["tux_framework_TELEMETRY", False]()
comptime MAX_TELEMETRY_BUCKETS = 6 * 3 * 17
comptime TELEMETRY_BUCKETS = (
    MAX_TELEMETRY_BUCKETS if ENABLE_TELEMETRY else 0
)
comptime TELEMETRY_OPS = 6 if ENABLE_TELEMETRY else 0
comptime TELEMETRY_META = 3 if ENABLE_TELEMETRY else 0


@inline(.always)
def _op_index(op: OpId) -> Int:
    match op:
        case .map_f32:
            return 0
        case .reduce_f32:
            return 1
        case .crc32c:
            return 2
        case .crc:
            return 3
        case .infer:
            return 4
        case .generic:
            return 5


@inline(.always)
def _tier_index(tier: Tier) -> Int:
    match tier:
        case .software:
            return 0
        case .cpu_simd:
            return 1
        case .accelerator:
            return 2


@inline(.always)
def _backend_index(backend: BackendId) -> Int:
    match backend:
        case .software:
            return 0
        case .cpu_simd:
            return 1
        case .cuda:
            return 2
        case .rocm:
            return 3
        case .level_zero:
            return 4
        case .metal:
            return 5
        case .vaapi:
            return 6
        case .video_toolbox:
            return 7
        case .rkmpp:
            return 8
        case .v4l2_stateless:
            return 9
        case .cedrus:
            return 10
        case .nvdec:
            return 11
        case .cann:
            return 12
        case .sophon:
            return 13
        case .opencl:
            return 14
        case .xrt:
            return 15
        case .unknown:
            return 16


@inline(.always)
def _bucket(op: OpId, tier: Tier, backend: BackendId) -> Int:
    return (
        _op_index(op) * 51 + _tier_index(tier) * 17 + _backend_index(backend)
    )


def _read_cycles() -> UInt64:
    """Lee el contador de ciclos TSC en x86 (perf_counter_ns en el resto)."""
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


@inline(.always)
def begin_cycles() -> UInt64:
    """Marca de inicio de medición (0 y sin código si está desactivada)."""
    comptime if ENABLE_TELEMETRY:
        return _read_cycles()
    return UInt64(0)


@inline(.always)
def elapsed_cycles(start: UInt64) -> UInt64:
    """Ciclos transcurridos desde `start` (0 si desactivada)."""
    comptime if ENABLE_TELEMETRY:
        var now = _read_cycles()
        if now >= start:
            return now - start
        return UInt64(0)
    return UInt64(0)


@fieldwise_init
struct TelemetrySnapshot(Copyable, Movable):
    """Instantánea de contadores de telemetría (arrays fijos copiados)."""

    var calls: Array[UInt64, TELEMETRY_BUCKETS]
    var fallbacks: Array[UInt64, TELEMETRY_OPS]
    # meta[0]=ciclos, meta[1]=bytes, meta[2]=llamadas totales
    var meta: Array[UInt64, TELEMETRY_META]

    def calls_for(self, op: OpId, tier: Tier, backend: BackendId) -> UInt64:
        comptime if ENABLE_TELEMETRY:
            return self.calls[_bucket(op, tier, backend)]
        return UInt64(0)

    def total_calls(self) -> UInt64:
        comptime if ENABLE_TELEMETRY:
            return self.meta[2]
        return UInt64(0)

    def total_fallbacks(self) -> UInt64:
        comptime if ENABLE_TELEMETRY:
            var total: UInt64 = 0
            for i in range(TELEMETRY_OPS):
                total += self.fallbacks[i]
            return total
        return UInt64(0)

    def total_cycles(self) -> UInt64:
        comptime if ENABLE_TELEMETRY:
            return self.meta[0]
        return UInt64(0)

    def total_bytes(self) -> UInt64:
        comptime if ENABLE_TELEMETRY:
            return self.meta[1]
        return UInt64(0)

    def format(self) -> String:
        comptime if ENABLE_TELEMETRY:
            return (
                "telemetry: activada calls={} fallbacks={} bytes={} cycles={}\n"
            ).format(
                self.total_calls(),
                self.total_fallbacks(),
                self.total_bytes(),
                self.total_cycles(),
            )
        return String(
            "telemetry: desactivada (compilar con -Dtux_framework_TELEMETRY=true)\n"
        )


struct Telemetry(Copyable, Movable):
    """Contadores contiguos en `Array` fijo (0 bytes si está desactivada)."""

    var _calls: Array[UInt64, TELEMETRY_BUCKETS]
    var _fallbacks: Array[UInt64, TELEMETRY_OPS]
    var _meta: Array[UInt64, TELEMETRY_META]

    def __init__(out self):
        self._calls = Array[UInt64, TELEMETRY_BUCKETS](fill=UInt64(0))
        self._fallbacks = Array[UInt64, TELEMETRY_OPS](fill=UInt64(0))
        self._meta = Array[UInt64, TELEMETRY_META](fill=UInt64(0))

    @inline(.always)
    def enabled(self) -> Bool:
        return ENABLE_TELEMETRY

    @inline(.always)
    def record(
        mut self,
        op: OpId,
        tier: Tier,
        backend: BackendId,
        bytes: Int,
        cycles: UInt64,
        fallback: Bool,
    ):
        comptime if ENABLE_TELEMETRY:
            self._calls[_bucket(op, tier, backend)] += 1
            if fallback:
                self._fallbacks[_op_index(op)] += 1
            self._meta[0] += cycles
            if bytes > 0:
                self._meta[1] += UInt64(bytes)
            self._meta[2] += 1
        else:
            _ = op
            _ = tier
            _ = backend
            _ = bytes
            _ = cycles
            _ = fallback

    def snapshot(self) -> TelemetrySnapshot:
        return TelemetrySnapshot(
            self._calls.copy(),
            self._fallbacks.copy(),
            self._meta.copy(),
        )

    def reset(mut self):
        comptime if ENABLE_TELEMETRY:
            for i in range(TELEMETRY_BUCKETS):
                self._calls[i] = 0
            for i in range(TELEMETRY_OPS):
                self._fallbacks[i] = 0
            for i in range(TELEMETRY_META):
                self._meta[i] = 0

    def format(self) -> String:
        return self.snapshot().format()
