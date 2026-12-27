"""Benchmark de resolución de la tabla de dispatch (presupuesto: <= 5 us/op)."""

from std.time import perf_counter_ns

from contracts.domain import BackendId
from tux_framework.dispatch.table import DispatchSlot, DispatchTable, OpId, Tier


def main():
    var table = DispatchTable()
    table.add(DispatchSlot(OpId.map_f32, Tier.software, BackendId.software, 0, 0, True))
    table.add(DispatchSlot(OpId.map_f32, Tier.cpu_simd, BackendId.cpu_simd, 0, 0, True))
    table.add(DispatchSlot(OpId.map_f32, Tier.accelerator, BackendId.cuda, 1024, 0, True))
    table.freeze()

    # Entrada dependiente del reloj para impedir la plegado del bucle.
    var seed = Int(perf_counter_ns()) & 1
    var iters = 1_000_000
    var acc = 0
    for i in range(1000):
        acc += table.resolve(OpId.map_f32, 1024 + ((i + seed) & 1)).threshold

    var t0 = Int(perf_counter_ns())
    for i in range(iters):
        var slot = table.resolve(OpId.map_f32, 1024 + ((i + seed) & 1))
        acc += Int(slot.threshold)
    var t1 = Int(perf_counter_ns())

    var total_ns = t1 - t0
    var avg_ns = total_ns // iters
    print(
        "dispatch.resolve: {} iteraciones, {} ns total, {} ns/op, checksum={}".format(
            iters, total_ns, avg_ns, acc
        )
    )
    if avg_ns < 5000:
        print("OK: dentro del presupuesto (<= 5 us/op)")
    else:
        print("WARN: supera el presupuesto de 5 us/op")
