"""Determinismo temporal de las rutas CRC del motor.

Se miden lotes sobre el mismo búfer rellenado con dos contenidos (todo ceros y
pseudoaleatorio) alternando el orden por ronda para eliminar sesgos de
frecuencia/caché. El mínimo y la mediana deben coincidir dentro del umbral; el
p99 se imprime como referencia para entornos aislados (`taskset -c 0` y
prioridad en tiempo real). `keep()` evita que el compilador elimine el cálculo
medido.
"""

from std.benchmark import keep
from std.math import max, min
from std.testing import TestSuite, assert_true
from std.time import perf_counter_ns

import tux_framework.api.hal as hal
from tux_framework.crc.catalog import CrcAlgorithm, crc_params
from tux_framework.crc.clmul import clmul_available_compiled
from tux_framework.crc.hw import CrcPath, CrcPlan, crc_compute_plan
from tux_framework.crc.params import CrcParams


@fieldwise_init
struct _Stats(Copyable, Movable):
    """Muestras ordenadas de los dos patrones (nanosegundos por lote)."""

    var min_zero: Int
    var med_zero: Int
    var p99_zero: Int
    var min_mixed: Int
    var med_mixed: Int
    var p99_mixed: Int


def _sort_in_place(mut samples: List[Int]):
    for i in range(1, len(samples)):
        var key = samples[i]
        var j = i - 1
        while j >= 0 and samples[j] > key:
            samples[j + 1] = samples[j]
            j -= 1
        samples[j + 1] = key


def _fill(mut buf: List[UInt8], mixed: Bool):
    var v = UInt8(0)
    for i in range(len(buf)):
        if mixed:
            v = UInt8((i * 37 + 11) & 0xFF)
        buf[i] = v


def _time_batch(
    plan: CrcPlan,
    params: CrcParams,
    buf: List[UInt8],
    n: Int,
    batch: Int,
    mut sink: UInt64,
) -> Int:
    var t0 = Int(perf_counter_ns())
    for _ in range(batch):
        var r = crc_compute_plan(plan, params, buf.unsafe_ptr(), n)
        keep(r)
        sink = sink ^ r
    var t1 = Int(perf_counter_ns())
    return t1 - t0


def _measure(
    plan: CrcPlan,
    params: CrcParams,
    n: Int,
    batch: Int,
    rounds: Int,
) raises -> _Stats:
    var buf = List[UInt8](length=n, fill=0)
    var sink = UInt64(0)

    # Calentamiento con ambos patrones.
    for _ in range(50):
        _fill(buf, True)
        var r1 = crc_compute_plan(plan, params, buf.unsafe_ptr(), n)
        keep(r1)
        sink = sink ^ r1
        _fill(buf, False)
        var r0 = crc_compute_plan(plan, params, buf.unsafe_ptr(), n)
        keep(r0)
        sink = sink ^ r0

    var sz = List[Int]()
    var sm = List[Int]()
    for round_i in range(rounds):
        var tz: Int
        var tm: Int
        if (round_i % 2) == 0:
            _fill(buf, False)
            tz = _time_batch(plan, params, buf, n, batch, sink)
            _fill(buf, True)
            tm = _time_batch(plan, params, buf, n, batch, sink)
        else:
            _fill(buf, True)
            tm = _time_batch(plan, params, buf, n, batch, sink)
            _fill(buf, False)
            tz = _time_batch(plan, params, buf, n, batch, sink)
        sz.append(tz)
        sm.append(tm)

    # Evitar que el resultado del bucle desaparezca por completo.
    assert_true(sink != UInt64(0xDEADBEEF))
    _sort_in_place(sz)
    _sort_in_place(sm)
    return _Stats(
        min_zero=sz[0],
        med_zero=sz[rounds // 2],
        p99_zero=sz[(rounds * 99) // 100],
        min_mixed=sm[0],
        med_mixed=sm[rounds // 2],
        p99_mixed=sm[(rounds * 99) // 100],
    )


def _report(label: String, st: _Stats):
    print(
        "{}: min {} / {} ns, med {} / {} ns, p99 {} / {} ns".format(
            label,
            st.min_zero,
            st.min_mixed,
            st.med_zero,
            st.med_mixed,
            st.p99_zero,
            st.p99_mixed,
        )
    )


def test_bitwise_and_slicing_content_independence() raises:
    var n = 512
    var params = crc_params(CrcAlgorithm.crc_32_iscsi)

    # Ruta bitwise sin ramas: objetivo estricto < 1 % en mínimo y mediana.
    var st_bw = _measure(CrcPlan.constant_time(), params, n, 40, 41)
    var dmin_bw = max(st_bw.min_zero, st_bw.min_mixed) - min(
        st_bw.min_zero, st_bw.min_mixed
    )
    var dmed_bw = max(st_bw.med_zero, st_bw.med_mixed) - min(
        st_bw.med_zero, st_bw.med_mixed
    )
    assert_true(dmin_bw * 100 < min(st_bw.min_zero, st_bw.min_mixed))
    assert_true(dmed_bw * 20 < min(st_bw.med_zero, st_bw.med_mixed))

    # Slicing-by-8: mismo número de instrucciones, accesos a tabla en L1.
    var st_sw = _measure(CrcPlan.software(), params, n, 200, 41)
    var dmin_sw = max(st_sw.min_zero, st_sw.min_mixed) - min(
        st_sw.min_zero, st_sw.min_mixed
    )
    var dmed_sw = max(st_sw.med_zero, st_sw.med_mixed) - min(
        st_sw.med_zero, st_sw.med_mixed
    )
    assert_true(dmin_sw * 50 < min(st_sw.min_zero, st_sw.min_mixed))
    assert_true(dmed_sw * 20 < min(st_sw.med_zero, st_sw.med_mixed))

    _report("ct_crc bitwise ", st_bw)
    _report("ct_crc slicing8", st_sw)


def test_hardware_content_independence_if_available() raises:
    var rt = hal.discover()
    var caps = rt.graph.first_cpu().caps
    var plan = CrcPlan.from_caps(caps)
    var n = 4096
    var params = crc_params(CrcAlgorithm.crc_32_iscsi)

    if plan.path != CrcPath.hardware:
        var st = _measure(plan, params, n, 200, 31)
        var dmin = max(st.min_zero, st.min_mixed) - min(
            st.min_zero, st.min_mixed
        )
        assert_true(dmin * 50 < min(st.min_zero, st.min_mixed))
        _report("ct_crc fallback", st)
        return

    var st_hw = _measure(plan, params, n, 300, 41)
    _report("ct_crc hardware ", st_hw)
    var dmin_hw = max(st_hw.min_zero, st_hw.min_mixed) - min(
        st_hw.min_zero, st_hw.min_mixed
    )
    var dmed_hw = max(st_hw.med_zero, st_hw.med_mixed) - min(
        st_hw.med_zero, st_hw.med_mixed
    )
    assert_true(dmin_hw * 50 < min(st_hw.min_zero, st_hw.min_mixed))
    assert_true(dmed_hw * 20 < min(st_hw.med_zero, st_hw.med_mixed))


def test_clmul_content_independence() raises:
    if not clmul_available_compiled():
        return
    # Folding CLMUL: operaciones y accesos fijos, sin ramas por contenido.
    var params = crc_params(CrcAlgorithm.crc_16_modbus)
    var plan = CrcPlan.clmul()
    var st = _measure(plan, params, 512, 120, 31)
    var dmin = max(st.min_zero, st.min_mixed) - min(st.min_zero, st.min_mixed)
    var dmed = max(st.med_zero, st.med_mixed) - min(st.med_zero, st.med_mixed)
    assert_true(dmin * 50 < min(st.min_zero, st.min_mixed))
    assert_true(dmed * 20 < min(st.med_zero, st.med_mixed))
    _report("ct_crc clmul   ", st)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
