"""Benchmark de CRC-32C: hardware vs software (throughput y ciclos/op).

Mide:
  - `hardware` : instrucción CRC32 (SSE4.2 / ARM CRC32) con multistream.
  - `slicing8` : tablas precomputadas en rodata (8 KiB).
  - `table`    : tabla de 256 entradas construida en pila por llamada.
  - `bitwise`  : ruta bitwise sin ramas (tiempo constante estricto).

Cada configuración ejecuta `trials` muestras, reporta mínimo, mediana y p99
de nanosegundos y de ciclos TSC (`llvm.readcyclecounter`) por operación, y
deriva GB/s y bytes/ciclo. Para ciclos de núcleo reales puede ejecutarse el
binario bajo `perf stat -e cycles:u` en un entorno sin ruido.
"""

from std.benchmark import keep
from std.sys.intrinsics import llvm_intrinsic
from std.testing import assert_equal
from std.time import perf_counter_ns

import tux_framework.api.hal as hal
from tux_framework.crc.catalog import CrcAlgorithm, crc_name, crc_params
from tux_framework.crc.engine import crc_compute, crc_compute_table
from tux_framework.crc.hw import CrcPlan, crc_compute_alg_plan
from tux_framework.crc.hw import crc_compute_plan
from tux_framework.crc.params import CrcParams
from tux_framework.sys.fs import read_text_or_empty


@fieldwise_init
struct _Sample(Copyable, Movable):
    """Muestra de una repetición (ns y ciclos TSC totales)."""

    var ns: Int
    var cycles: Int


@fieldwise_init
struct BenchStats(Copyable, Movable):
    """Estadísticas por operación de una implementación."""

    var ns_min: Float64
    var ns_med: Float64
    var ns_p99: Float64
    var cyc_min: Float64
    var cyc_med: Float64


@inline(.always)
def _cycles() -> UInt64:
    return llvm_intrinsic[
        "llvm.readcyclecounter", UInt64, has_side_effect=True
    ]()


def _sort_in_place(mut samples: List[Int]):
    for i in range(1, len(samples)):
        var key = samples[i]
        var j = i - 1
        while j >= 0 and samples[j] > key:
            samples[j + 1] = samples[j]
            j -= 1
        samples[j + 1] = key


def _make_pattern(n: Int) -> List[UInt8]:
    var buf = List[UInt8](length=n, fill=0)
    for i in range(n):
        buf[i] = UInt8((i * 131 + 7) & 0xFF)
    return buf^


def _cpu_model() -> String:
    var text = read_text_or_empty("/proc/cpuinfo")
    for raw in text.split("\n"):
        var line = String(raw.strip())
        if line.startswith("model name"):
            var parts = line.split(":")
            if len(parts) >= 2:
                return String(parts[1].strip())
    return String("desconocido")


def _sample(impl: Int, params: CrcParams, buf: List[UInt8], n: Int, plan: CrcPlan, reps: Int) raises -> _Sample:
    """Ejecuta `reps` operaciones y devuelve (ns, ciclos TSC)."""
    var sink = UInt64(0)
    var t0 = Int(perf_counter_ns())
    var c0 = _cycles()
    if impl == 0:
        for _ in range(reps):
            var r = crc_compute_plan(plan, params, buf.unsafe_ptr(), n)
            keep(r)
            sink ^= r
    elif impl == 1:
        for _ in range(reps):
            var r = crc_compute_table(params, buf.unsafe_ptr(), n)
            keep(r)
            sink ^= r
    elif impl == 2:
        for _ in range(reps):
            var r = crc_compute(params, buf.unsafe_ptr(), n)
            keep(r)
            sink ^= r
    else:
        for _ in range(reps):
            var r = crc_compute_plan(plan, params, buf.unsafe_ptr(), n)
            keep(r)
            sink ^= r
    var c1 = _cycles()
    var t1 = Int(perf_counter_ns())
    # Evitar que el acumulador desaparezca.
    assert_equal(sink == UInt64(0xDEADBEEF), False)
    return _Sample(ns=t1 - t0, cycles=Int(c1 - c0))


def _warmup(impl: Int, params: CrcParams, buf: List[UInt8], n: Int, plan: CrcPlan):
    var sink = UInt64(0)
    for _ in range(3):
        var r: UInt64
        if impl == 0:
            r = crc_compute_plan(plan, params, buf.unsafe_ptr(), n)
        elif impl == 1:
            r = crc_compute_table(params, buf.unsafe_ptr(), n)
        elif impl == 2:
            r = crc_compute(params, buf.unsafe_ptr(), n)
        else:
            r = crc_compute_plan(plan, params, buf.unsafe_ptr(), n)
        keep(r)
        sink ^= r
    _ = sink


def _bench(
    impl: Int,
    params: CrcParams,
    buf: List[UInt8],
    n: Int,
    plan: CrcPlan,
    reps: Int,
    trials: Int,
) raises -> BenchStats:
    _warmup(impl, params, buf, n, plan)
    var ns_samples = List[Int]()
    var cyc_samples = List[Int]()
    for _ in range(trials):
        var sample = _sample(impl, params, buf, n, plan, reps)
        ns_samples.append(sample.ns)
        cyc_samples.append(sample.cycles)
    _sort_in_place(ns_samples)
    _sort_in_place(cyc_samples)
    var f_reps = Float64(reps)
    return BenchStats(
        ns_min=Float64(ns_samples[0]) / f_reps,
        ns_med=Float64(ns_samples[trials // 2]) / f_reps,
        ns_p99=Float64(ns_samples[(trials * 99) // 100]) / f_reps,
        cyc_min=Float64(cyc_samples[0]) / f_reps,
        cyc_med=Float64(cyc_samples[trials // 2]) / f_reps,
    )


def _print_row(label: String, n: Int, st: BenchStats):
    var gbps = Float64(n) / st.ns_med
    var bytes_cycle = Float64(n) / st.cyc_med
    print(
        "  {} min={} med={} p99={} ns/op | cyc_min={} cyc_med={} | {} GB/s | {} B/cyc".format(
            label,
            st.ns_min,
            st.ns_med,
            st.ns_p99,
            st.cyc_min,
            st.cyc_med,
            gbps,
            bytes_cycle,
        )
    )


def _sample_alg(
    plan: CrcPlan,
    alg: CrcAlgorithm,
    buf: List[UInt8],
    n: Int,
    reps: Int,
) raises -> _Sample:
    var sink = UInt64(0)
    var t0 = Int(perf_counter_ns())
    var c0 = _cycles()
    for _ in range(reps):
        var r = crc_compute_alg_plan(plan, alg, buf.unsafe_ptr(), n)
        keep(r)
        sink ^= r
    var c1 = _cycles()
    var t1 = Int(perf_counter_ns())
    assert_equal(sink == UInt64(0xDEADBEEF), False)
    return _Sample(ns=t1 - t0, cycles=Int(c1 - c0))


def _bench_alg(
    plan: CrcPlan,
    alg: CrcAlgorithm,
    buf: List[UInt8],
    n: Int,
    reps: Int,
    trials: Int,
) raises -> BenchStats:
    for _ in range(3):
        var warm = crc_compute_alg_plan(plan, alg, buf.unsafe_ptr(), n)
        keep(warm)
    var ns_samples = List[Int]()
    var cyc_samples = List[Int]()
    for _ in range(trials):
        var sample = _sample_alg(plan, alg, buf, n, reps)
        ns_samples.append(sample.ns)
        cyc_samples.append(sample.cycles)
    _sort_in_place(ns_samples)
    _sort_in_place(cyc_samples)
    var f_reps = Float64(reps)
    return BenchStats(
        ns_min=Float64(ns_samples[0]) / f_reps,
        ns_med=Float64(ns_samples[trials // 2]) / f_reps,
        ns_p99=Float64(ns_samples[(trials * 99) // 100]) / f_reps,
        cyc_min=Float64(cyc_samples[0]) / f_reps,
        cyc_med=Float64(cyc_samples[trials // 2]) / f_reps,
    )


def main() raises:
    var rt = hal.discover()
    var caps = rt.graph.first_cpu().caps
    var hw_plan = CrcPlan.from_caps(caps)
    var hw_available = hw_plan.is_hardware()
    print("CPU:", _cpu_model())
    print(
        "tux-framework crc_backend:",
        hal.crc_backend(rt),
        "has_crc_hw:",
        hal.has_crc_hw(rt),
    )

    var params = crc_params(CrcAlgorithm.crc_32_iscsi)
    var sizes: List[Int] = [64, 256, 512, 1024, 4096, 65536, 1048576]
    var trials = 15

    for s in range(len(sizes)):
        var n = sizes[s]
        var buf = _make_pattern(n)
        var expected = crc_compute(params, buf.unsafe_ptr(), n)
        var target_bytes = 262144 if n <= 65536 else n
        var reps = target_bytes // n
        if reps < 1:
            reps = 1

        print("--- CRC-32C n={} reps={} trials={} ---".format(n, reps, trials))

        var hw_med = Float64(0)
        if hw_available:
            var hw_val = crc_compute_plan(hw_plan, params, buf.unsafe_ptr(), n)
            assert_equal(hw_val, expected)
            var st_hw = _bench(3, params, buf, n, hw_plan, reps, trials)
            _print_row("hardware", n, st_hw)
            hw_med = st_hw.ns_med
        else:
            print("  hardware   no disponible en esta plataforma (se omite)")

        var sw_plan = CrcPlan.software()
        var sw_val = crc_compute_plan(sw_plan, params, buf.unsafe_ptr(), n)
        assert_equal(sw_val, expected)
        var st_sw = _bench(0, params, buf, n, sw_plan, reps, trials)
        _print_row("slicing8", n, st_sw)
        if hw_available and hw_med > 0.0:
            print(
                "  speedup hardware vs slicing8 (mediana): {}x".format(
                    st_sw.ns_med / hw_med
                )
            )

        assert_equal(crc_compute_table(params, buf.unsafe_ptr(), n), expected)
        var st_tbl = _bench(1, params, buf, n, hw_plan, reps, trials)
        _print_row("table", n, st_tbl)

        assert_equal(crc_compute(params, buf.unsafe_ptr(), n), expected)
        var st_bw = _bench(2, params, buf, n, hw_plan, reps, trials)
        _print_row("bitwise", n, st_bw)

    # Familias CRC usadas en protocolos (UART, I2C, SPI, CAN, CAN-FD, USB,
    # Ethernet): plan detectado (instrucción CRC32 o folding CLMUL) vs software.
    print("=== Familias CRC de protocolos: hardware/CLMUL vs software ===")
    var families: List[CrcAlgorithm] = [
        CrcAlgorithm.crc_8_smbus,
        CrcAlgorithm.crc_8_autosar,
        CrcAlgorithm.crc_16_modbus,
        CrcAlgorithm.crc_16_ibm_sdlc,
        CrcAlgorithm.crc_15_can,
        CrcAlgorithm.crc_17_can_fd,
        CrcAlgorithm.crc_21_can_fd,
        CrcAlgorithm.crc_24_openpgp,
        CrcAlgorithm.crc_32_iso_hdlc,
        CrcAlgorithm.crc_32_iscsi,
        CrcAlgorithm.crc_64_xz,
    ]
    var fam_sizes: List[Int] = [64, 512, 4096]
    var sw_plan = CrcPlan.software()
    for fi in range(len(families)):
        var alg = families[fi]
        print("--- {} ---".format(crc_name(alg)))
        for si in range(len(fam_sizes)):
            var n = fam_sizes[si]
            var buf = _make_pattern(n)
            var reps = 65536 // n
            if reps < 4:
                reps = 4
            var expected = crc_compute_alg_plan(
                sw_plan, alg, buf.unsafe_ptr(), n
            )
            assert_equal(
                crc_compute_alg_plan(hw_plan, alg, buf.unsafe_ptr(), n),
                expected,
            )
            var st_hw = _bench_alg(hw_plan, alg, buf, n, reps, 11)
            var st_sw = _bench_alg(sw_plan, alg, buf, n, reps, 11)
            _print_row("hw/clmul n={}".format(n), n, st_hw)
            _print_row("software n={}".format(n), n, st_sw)
            print(
                "  speedup n={} (mediana): {}x".format(
                    n, st_sw.ns_med / st_hw.ns_med
                )
            )
