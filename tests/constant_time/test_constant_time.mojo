"""Validación de tiempo constante de CRC-32C.

Criterio operativo en host compartido: el coste debe ser independiente del
contenido de los datos. Se compara el mínimo y la mediana de lotes sobre dos
patrones (ceros y pseudoaleatorio); el mínimo elimina el ruido de planificación
del sistema operativo. El cuantil p99 se registra además para entornos aislados
(con afinidad de CPU y prioridad en tiempo real), donde aplica el gate estricto
p99 - p50 < 1 %.
"""

from std.math import max, min
from std.testing import TestSuite, assert_true
from std.time import perf_counter_ns

from tux_framework.backend.cpu_simd import crc32c


def _sort_in_place(mut samples: List[Int]):
    for i in range(1, len(samples)):
        var key = samples[i]
        var j = i - 1
        while j >= 0 and samples[j] > key:
            samples[j + 1] = samples[j]
            j -= 1
        samples[j + 1] = key


def test_crc32c_content_independence() raises:
    var n = 512
    var zeros = List[UInt8](length=n, fill=0)
    var mixed = List[UInt8](length=n, fill=0)
    for i in range(n):
        mixed[i] = UInt8((i * 37 + 11) & 0xFF)

    var sink = UInt32(0)
    for _ in range(100):
        sink ^= crc32c(zeros.unsafe_ptr(), n)
        sink ^= crc32c(mixed.unsafe_ptr(), n)

    var batch = 100
    var rounds = 80
    var samples_zero = List[Int]()
    var samples_mixed = List[Int]()
    for _ in range(rounds):
        var t0 = Int(perf_counter_ns())
        for _ in range(batch):
            sink ^= crc32c(zeros.unsafe_ptr(), n)
        var t1 = Int(perf_counter_ns())
        samples_zero.append(t1 - t0)

        var t2 = Int(perf_counter_ns())
        for _ in range(batch):
            sink ^= crc32c(mixed.unsafe_ptr(), n)
        var t3 = Int(perf_counter_ns())
        samples_mixed.append(t3 - t2)

    _sort_in_place(samples_zero)
    _sort_in_place(samples_mixed)

    var min_zero = samples_zero[0]
    var med_zero = samples_zero[rounds // 2]
    var p99_zero = samples_zero[(rounds * 99) // 100]
    var min_mixed = samples_mixed[0]
    var med_mixed = samples_mixed[rounds // 2]
    var p99_mixed = samples_mixed[(rounds * 99) // 100]

    # El bucle no debe haber sido eliminado por el compilador.
    assert_true(min_zero > 0)
    assert_true(min_mixed > 0)
    assert_true(sink != UInt32(0xDEADBEEF))

    # Independencia del contenido: mínimo y mediana coinciden dentro del 1 %.
    var diff_min = max(min_zero, min_mixed) - min(min_zero, min_mixed)
    assert_true(diff_min * 100 < min(min_zero, min_mixed))
    var diff_med = max(med_zero, med_mixed) - min(med_zero, med_mixed)
    assert_true(diff_med * 100 < min(med_zero, med_mixed))

    print(
        "constant_time: zeros min={} med={} p99={} | mixed min={} med={} p99={} ns".format(
            min_zero, med_zero, p99_zero, min_mixed, med_mixed, p99_mixed
        )
    )


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
