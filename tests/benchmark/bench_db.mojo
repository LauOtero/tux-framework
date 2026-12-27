"""Benchmark de DBBridge sobre SQLite en memoria (latencia y jitter).

Reporta con ``DbMetrics``/``TscClock``:
- ``SELECT`` puntual con parámetro enlazado (ns/op, p50, p99, WCET, ops/s);
- ``SELECT`` de lote de 1000 filas (ns/op y filas/s);
- adquisición/liberación de conexiones en el pool (ns/op y contadores).

Ejecución aislada recomendada:
`taskset -c 0 pixi run mojo run -O3 -I src/tux_framework_common -I src -I . tests/benchmark/bench_db.mojo`
"""

from tux_framework.rt.fastclock import TscClock, read_tsc
from tux_framework_db import (
    EngineConfig,
    Params,
    Pool,
    PoolConfig,
    connect,
)


def main() raises:
    print("=== DBBridge benchmark (SQLite :memory:) ===")
    var clock = TscClock.calibrate()
    var cfg = EngineConfig.for_sqlite(":memory:")
    var db = connect(cfg)
    db.enable_metrics(True)
    _ = db.execute("CREATE TABLE bench (id INTEGER PRIMARY KEY, v TEXT)")
    _ = db.execute("BEGIN")
    for i in range(1000):
        _ = db.insert(
            "INSERT INTO bench (id, v) VALUES (?, ?)",
            Params().int64(Int64(i)).text("row-value-" + String(i)),
        )
    _ = db.execute("COMMIT")

    # Calentamiento
    _ = db.query("SELECT v FROM bench WHERE id = ?", Params().int64(Int64(0)))
    db.reset_metrics()

    var point_ops = 2000
    var start = read_tsc()
    for i in range(point_ops):
        var res = db.query(
            "SELECT v FROM bench WHERE id = ?",
            Params().int64(Int64(i % 1000)),
        )
        if res.row_count() != 1:
            print("ERROR: fila inesperada en SELECT puntual")
            return
    var point_ns = clock.delta_ns(start, read_tsc())
    var pm = db.metrics()
    var point_ops_s = Int(
        Float64(point_ops) * 1e9 / Float64(point_ns if point_ns > 0 else 1) + 0.5
    )
    print(
        "point SELECT x{}: {} ns/op ({} ops/s) | p50 {} ns | p99 {} ns"
        " | wcet {} ns".format(
            point_ops,
            Int(Float64(point_ns) / Float64(point_ops) + 0.5),
            point_ops_s,
            pm.p50_ns(),
            pm.p99_ns(),
            pm.wcet_ns(),
        )
    )

    db.reset_metrics()
    var batch_ops = 200
    start = read_tsc()
    for _ in range(batch_ops):
        var res = db.query("SELECT id, v FROM bench ORDER BY id")
        if res.row_count() != 1000:
            print("ERROR: lote incompleto")
            return
    var batch_ns = clock.delta_ns(start, read_tsc())
    var bm = db.metrics()
    var rows_s = Int(
        Float64(batch_ops * 1000) * 1e9
        / Float64(batch_ns if batch_ns > 0 else 1)
        + 0.5
    )
    print(
        "batch SELECT (1000 rows) x{}: {} ns/op | {} filas/s | p50 {} ns"
        " | p99 {} ns".format(
            batch_ops,
            Int(Float64(batch_ns) / Float64(batch_ops) + 0.5),
            rows_s,
            bm.p50_ns(),
            bm.p99_ns(),
        )
    )
    db.close()

    # Pool: adquisición/liberación en caliente (reutiliza una conexión ociosa)
    var pool = Pool(cfg, PoolConfig(max_size=2, validate_on_acquire=True))
    var pool_ops = 2000
    var c0 = pool.acquire()
    pool.release(c0^)
    start = read_tsc()
    for _ in range(pool_ops):
        var c = pool.acquire()
        pool.release(c^)
    var pool_ns = clock.delta_ns(start, read_tsc())
    var stats = pool.stats()
    pool.close()
    print(
        "pool acquire+release x{}: {} ns/op | acquires {} releases {}"
        " created {} discarded {}".format(
            pool_ops,
            Int(Float64(pool_ns) / Float64(pool_ops) + 0.5),
            stats.total_acquires,
            stats.total_releases,
            stats.total_created,
            stats.total_discarded,
        )
    )
