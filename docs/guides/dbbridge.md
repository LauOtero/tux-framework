# Guía operativa: `tux_framework_db` (DBBridge)

Guía práctica del componente opcional de bases de datos de tux-framework:
SQLite, PostgreSQL y MariaDB/MySQL con una única API portable y carga dinámica
(`dlopen`) de las librerías cliente.

## 1. Compilación e includes

```bash
mojo run -O3 -I src/tux_framework_common -I src -I . programa.mojo
```

- Los paquetes se importan como `tux_framework_db`, `tux_framework_db.dbbridge`,
  `tux_framework_db.sqlite`, `tux_framework_db.postgres` y
  `tux_framework_db.mariadb`.
- `libsqlite3`, `libpq` y `libmariadb` se localizan en `$CONDA_PREFIX/lib`,
  `$CONDA_PREFIX/lib/<subdir>`, junto al ejecutable y `../lib` mediante
  `tux_framework.sys.dynlib`; no se enlazan en compilación. La sonda
  `sqlite_available()` / `postgres_available()` / `mariadb_available()` informa
  de la carga real y `available_backends()` del conjunto utilizable.
- En macOS las mismas rutas aplican (`libsqlite3.dylib`, `libpq.dylib`,
  `libmariadb.dylib`); no hay código específico de SO fuera de `sys/dynlib`.

## 2. Uso mínimo

```mojo
from tux_framework_db import EngineConfig, Params, connect

var db = connect(EngineConfig.for_sqlite(":memory:"))
_ = db.execute("CREATE TABLE t (id INTEGER PRIMARY KEY, v TEXT)")
_ = db.insert("INSERT INTO t (v) VALUES (?)", Params().text("ada"))
var res = db.query("SELECT id, v FROM t")
print(res.row(0).int64(0), res.row(0).text(1))
db.close()
```

- Motor explícito: `EngineConfig.for_postgres(dsn)`,
  `EngineConfig.for_mysql("mysql://user@host:3306/db")`.
- Autodetección: `connect("postgresql://...")` o `EngineConfig.auto()`.
- Transacciones RAII: `var tx = db.begin()`; `tx.execute(...)`,
  `tx.savepoint("sp")`, `tx.rollback_to("sp")`, `tx.commit()`; si el guard se
  destruye sin confirmar se revierte.
- Metadatos: `db.tables()`, `db.table_columns("tabla")`.

## 3. Timeout determinista y reintentos

```mojo
from tux_framework_db import QueryOptions, RetryPolicy

_ = db.query(
    "SELECT pg_sleep(5)",
    Params(),
    QueryOptions(timeout_ms=100),
)
db.set_retry_policy(
    RetryPolicy(max_attempts=3, base_delay_ns=200_000, max_delay_ns=2_000_000)
)
```

- `QueryOptions.timeout_ms` crea un hilo temporizador que espera el fin de la
  consulta con `Event` + `Reactor.wait_flag` + `TscClock` (sin `usleep` ni
  sondeo por contadores) y al vencer llama a `sqlite3_interrupt` o `PQcancel`.
  En MariaDB los timeouts son los de red de `EngineConfig`
  (`connect_timeout`/`read_timeout`/`write_timeout`).
- `RetryPolicy` reintenta solo `timeout` y `deadlock` por defecto, con backoff
  exponencial acotado (`base_delay_ns`, `max_delay_ns`). `retry_connection`
  amplía a errores de conexión (útil en lecturas; las escrituras no son
  idempotentes de forma automática).

## 4. Pool thread-safe con `Lease`

```mojo
from tux_framework_db import Pool, PoolConfig

var pool = Pool(cfg, PoolConfig(max_size=4, validate_on_acquire=True,
                                acquire_timeout_ms=100))
with pool.lease() as lease:
    _ = lease.connection().query("SELECT 1")
var ref = pool.ref()   # copiable, para hilos con parallel_for
print(pool.stats(), pool.acquire_metrics().p99_ns())
pool.close()
```

- `Lease` devuelve la conexión al salir del bloque `with` (o la descarta si
  murió); sobrevive a la destrucción del valor `Pool` gracias a `ArcPointer`.
- `acquire_timeout_ms=0` falla de inmediato con `DbErrorKind.timeout` cuando el
  pool está agotado; con plazo > 0 espera en `CondVar.timed_wait`.
- Una conexión ociosa que no pasa `is_open()`/`ping()` se descarta y la
  siguiente adquisición reconecta; `stats()` expone `created`, `idle`,
  `total_acquires`, `total_releases`, `total_created` y `total_discarded`.

## 5. Métricas, RT y secretos

- `db.enable_metrics(True)` activa el registro de latencias en `DbMetrics`
  (`p50_ns`, `p99_ns`, `wcet_ns`, `mean_ns`); desactivado por defecto cuesta
  solo una rama booleana.
- `DbRtProfile.apply(cls=RtClass.io, requested=RtMode.soft, tune=False)`
  aplica la política de `tux_framework.rt` (`bind_current`) y, opcionalmente,
  `TuningState`; `restore()` revierte el ajuste de kernel.
- `redact_dsn()`/`redact_secrets()` ocultan contraseñas en URIs y conninfo antes
  de registrar mensajes; los adaptadores redactan los errores de motor y
  MariaDB borra la contraseña en su búfer temporal con `secure_zero`.

## 6. Caché de sentencias, `RowView`, binario y COPY

- **Caché preparada por conexión (T-208):** PostgreSQL
  (`PQprepare`/`PQexecPrepared`, cota `PREPARED_CACHE_MAX=16`, invalidación por
  DDL/`DISCARD`/`DEALLOCATE`, fallback a `PQexecParams` ante SQLSTATE `26000`)
  y MariaDB (`MYSQL_STMT` con invalidación DDL y reintento ante
  `ER_NEED_REPREPARE`/`ER_UNKNOWN_STMT_HANDLER`) reutilizan sentencias;
  contadores `cache_hits()`, `cache_misses()` y `cache_size()`. SQLite mantiene
  su caché con `simd_hash`. El `prepare` portable de la fachada `dbbridge` se
  difiere: las tres conexiones ya cachean transparentemente en
  `execute`/`query` y la API nativa `Statement` sigue disponible en `postgres`
  y `sqlite`.
- **`RowView` zero-copy (T-209):** `postgres.Result.view(row)` devuelve una
  vista prestada que lee las celdas de libpq sin copiarlas; el adaptador de
  DBBridge la usa para materializar `Value` sin instantánea intermedia. `Row`
  conserva su contrato de instantánea independiente del `Result`.
- **Protocolo binario (T-210):** `Connection.query_binary(...)` y
  `Statement.query_binary(...)` piden `resultFormat=1`; los accesores tipados
  decodifican big-endian según OID (`int2/4/8`, `bool`, `float4/8`, `bytea`,
  `date`, `time`, `timestamp`, `timestamptz`, `uuid`, `jsonb` y texto) y el
  modo texto sigue siendo el predeterminado y el fallback.
- **Lotes y COPY:** `Connection.execute_many(sql, batch)` ejecuta un lote
  portable reutilizando la caché; PostgreSQL mantiene `copy_in`/`copy_out` con
  `CopyEncoder`/`decode_row` (tramos ordinarios con SIMD en `copyfmt`).
- **Pruebas:** `tests/unit/test_dbbridge_fuzz.mojo` (50 000 casos SQL + COPY
  texto/CSV + bytea), `test_live_row_view`/`test_live_binary_protocol` en
  `test_dbbridge_postgres.mojo`, `tests/arch/test_db_abi_layouts.mojo` y
  `tests/stress/test_dbbridge_stress.mojo`.

## 7. Pruebas y benchmarks

```bash
./scripts/run-tests-db.sh sqlite
./scripts/run-tests-db.sh mysql
DBBRIDGE_TEST_PG_DSN='host=/var/run/postgresql port=5432 user=postgres dbname=postgres' \
  ./scripts/run-tests-db.sh postgres
./scripts/run-tests-db.sh all
pixi run bench-db
pixi run stress
pixi run stress-asan
pixi run stress-tsan
pixi run doc-gate
```

- Las suites live de MariaDB y PostgreSQL se omiten en `pixi run test` salvo
  `TUX_FRAMEWORK_DB_LIVE=1`, para que la compuerta por defecto no dependa de
  servidores externos.
- Referencias en Linux x86_64 (SQLite `:memory:`): SELECT puntual ≈ 2,3 µs/op
  (p50 ≈ 1,9 µs, p99 ≈ 3,1 µs), lote de 1000 filas ≈ 1,66 M filas/s, copia
  SIMD de 1 KiB ≈ 92 GB/s (x35 frente a escalar).
