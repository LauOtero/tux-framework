"""Benchmark SIMD de DBBridge: copias de bytes y helpers de SQL/dialecto.

Mide ns/op y GB/s de ``copy_bytes_into`` (kernel vectorizado con
``vectorize``) frente a una referencia escalar, y el coste de
``validate_sql``, ``translate_placeholders`` (ruta PostgreSQL con escaneo
completo frente a la ruta sin traducción de SQLite) y ``quote_identifier``.

Ejecución aislada recomendada:
`taskset -c 0 pixi run mojo run -O3 -I src/tux_framework_common -I src -I . tests/benchmark/bench_db_simd.mojo`
"""

from std.memory import MutPointer, Pointer
from std.time import perf_counter_ns

from tux_framework.rt.fastclock import TscClock, read_tsc
from tux_framework_db import (
    Backend,
    quote_identifier,
    translate_placeholders,
    validate_sql,
)
from tux_framework_db.dbbridge.core.bytes import copy_bytes_into


def _scalar_copy(
    dst: MutPointer[UInt8, _], src: Pointer[UInt8, _], n: Int
) -> None:
    """Copia escalar de referencia (oráculo de paridad)."""
    for i in range(n):
        dst.unsafe_store(i, src.unsafe_load[width=1](i))


def _bench_copy(n: Int, reps: Int) raises:
    """Mide copia SIMD y escalar de ``n`` bytes durante ``reps`` repeticiones."""
    var src = List[UInt8](length=n, fill=UInt8(0))
    var dst = List[UInt8](length=n, fill=UInt8(0))
    for i in range(n):
        src[i] = UInt8(i % 251)
    # Calentamiento
    copy_bytes_into(dst.unsafe_ptr(), src.unsafe_ptr(), n)
    _scalar_copy(dst.unsafe_ptr(), src.unsafe_ptr(), n)

    var t0 = Int(perf_counter_ns())
    for _ in range(reps):
        copy_bytes_into(dst.unsafe_ptr(), src.unsafe_ptr(), n)
    var t1 = Int(perf_counter_ns())
    var simd_ns = t1 - t0

    var t2 = Int(perf_counter_ns())
    for _ in range(reps):
        _scalar_copy(dst.unsafe_ptr(), src.unsafe_ptr(), n)
    var t3 = Int(perf_counter_ns())
    var scalar_ns = t3 - t2

    var total_bytes = n * reps
    var simd_ns_f = Float64(simd_ns if simd_ns > 0 else 1)
    var scalar_ns_f = Float64(scalar_ns if scalar_ns > 0 else 1)
    print(
        "copy n={} B: SIMD {} ns ({} GB/s) | escalar {} ns ({} GB/s) |"
        " speedup x{} | checksum {}".format(
            n,
            simd_ns,
            Int(Float64(total_bytes) / simd_ns_f),
            scalar_ns,
            Int(Float64(total_bytes) / scalar_ns_f),
            Int(Float64(scalar_ns) / simd_ns_f + 0.5),
            Int(dst[n - 1]),
        )
    )


def _bench_sql_helpers(reps: Int) raises:
    """Mide validación, traducción de marcadores y quoting de identificador."""
    var sql = (
        "SELECT id, name, payload FROM bench_items "
        "WHERE id = ? AND name = ? AND flag = ? ORDER BY name"
    )
    validate_sql(sql)
    var clock = TscClock.calibrate()

    var start = read_tsc()
    for _ in range(reps):
        validate_sql(sql)
    var validate_ns = clock.delta_ns(start, read_tsc())

    start = read_tsc()
    for _ in range(reps):
        _ = translate_placeholders(Backend.postgres, sql)
    var pg_ns = clock.delta_ns(start, read_tsc())

    start = read_tsc()
    for _ in range(reps):
        _ = translate_placeholders(Backend.sqlite, sql)
    var sqlite_ns = clock.delta_ns(start, read_tsc())

    start = read_tsc()
    for _ in range(reps):
        _ = quote_identifier(Backend.postgres, "bench_items")
    var quote_ns = clock.delta_ns(start, read_tsc())

    var r = Float64(reps)
    print(
        "SQL len={} B: validate {} ns/op | translate_pg {} ns/op |"
        " translate_sqlite(fast path) {} ns/op | quote_ident {} ns/op".format(
            sql.byte_length(),
            Int(Float64(validate_ns) / r),
            Int(Float64(pg_ns) / r),
            Int(Float64(sqlite_ns) / r),
            Int(Float64(quote_ns) / r),
        )
    )


def main() raises:
    print("=== DBBridge SIMD / helpers ===")
    _bench_copy(64, 200000)
    _bench_copy(1024, 50000)
    _bench_copy(65536, 2000)
    _bench_sql_helpers(50000)
