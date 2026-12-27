"""Pruebas de resiliencia y secretos de DBBridge (T-207).

Cubre la redacción de credenciales en mensajes (``redact_secrets``), la
política de reintentos con backoff acotado (``RetryPolicy``), que los errores
no reintentables no se reintenten y que un ``SQLITE_BUSY`` reintentable agota
los intentos configurados.
"""

from std.testing import TestSuite, assert_equal, assert_true

from tux_framework_db import (
    DbErrorKind,
    EngineConfig,
    Params,
    RetryPolicy,
    connect,
    redact_secrets,
)


def test_redact_secrets_uri_and_conninfo() raises:
    assert_equal(
        redact_secrets("fallo en postgresql://app:s3cr3t@db.local:5432/app"),
        String("fallo en postgresql://app:***@db.local:5432/app"),
    )
    assert_equal(
        redact_secrets("host=db user=app password=s3cr3t dbname=app"),
        String("host=db user=app password=*** dbname=app"),
    )
    assert_equal(
        redact_secrets("PWD=s3cr3t;host=db"),
        String("PWD=***;host=db"),
    )
    # Sin credenciales se conserva byte a byte.
    assert_equal(
        redact_secrets("timeout esperando a db.local:5432"),
        String("timeout esperando a db.local:5432"),
    )
    # No se redactan subcadenas dentro de palabras mayores.
    assert_equal(
        redact_secrets("mypwd=visible"),
        String("mypwd=visible"),
    )


def test_retry_policy_defaults_and_backoff() raises:
    var off = RetryPolicy()
    assert_equal(off.max_attempts, 1)
    assert_true(not off.enabled())

    var pol = RetryPolicy(
        max_attempts=5, base_delay_ns=UInt64(1000), max_delay_ns=UInt64(3500)
    )
    assert_true(pol.enabled())
    assert_equal(pol.delay_ns(1), UInt64(1000))
    assert_equal(pol.delay_ns(2), UInt64(2000))
    assert_equal(pol.delay_ns(3), UInt64(3500))
    # Nunca supera el tope aunque el intento sea enorme.
    assert_equal(pol.delay_ns(64), UInt64(3500))
    # Valores no válidos se sanean.
    var clamped = RetryPolicy(
        max_attempts=-3, base_delay_ns=UInt64(500), max_delay_ns=UInt64(100)
    )
    assert_equal(clamped.max_attempts, 1)
    assert_equal(clamped.max_delay_ns, UInt64(500))


def test_non_retryable_error_is_not_retried() raises:
    var db = connect(EngineConfig.for_sqlite(":memory:"))
    db.set_retry_policy(
        RetryPolicy(
            max_attempts=4, base_delay_ns=UInt64(1000), max_delay_ns=UInt64(4000)
        )
    )
    assert_equal(db.retry_policy().max_attempts, 4)
    var failed = False
    try:
        _ = db.query("SELEC * FROM nada")
    except e:
        failed = True
        assert_equal(e.kind, DbErrorKind.syntax)
    assert_true(failed)
    # Un único intento: el error de sintaxis no es reintentable.
    assert_equal(db.stats().errors, Int64(1))
    db.close()


def test_retryable_busy_error_exhausts_attempts() raises:
    var path = "/tmp/tux_framework_dbbridge_retry_test.db"
    var cfg = EngineConfig.for_sqlite(path)
    var holder = connect(cfg)
    _ = holder.execute("CREATE TABLE IF NOT EXISTS r (x INTEGER)")
    _ = holder.execute("BEGIN EXCLUSIVE")
    _ = holder.insert("INSERT INTO r (x) VALUES (?)", Params().int64(99))

    var writer = connect(cfg)
    # Acorta la espera interna de SQLite por bloqueo para agilizar la prueba.
    _ = writer.execute("PRAGMA busy_timeout = 50")
    writer.set_retry_policy(
        RetryPolicy(
            max_attempts=3,
            base_delay_ns=UInt64(1_000_000),
            max_delay_ns=UInt64(2_000_000),
        )
    )
    var locked = False
    try:
        _ = writer.insert("INSERT INTO r (x) VALUES (?)", Params().int64(1))
    except e:
        locked = True
        assert_equal(e.kind, DbErrorKind.timeout)
    assert_true(locked)
    # Tres intentos fallidos (1 inicial + 2 reintentos con backoff).
    assert_equal(writer.stats().errors, Int64(3))

    _ = holder.execute("ROLLBACK")
    # Con el bloqueo liberado, la escritura reintentada funciona.
    writer.set_retry_policy(RetryPolicy())
    _ = writer.insert("INSERT INTO r (x) VALUES (?)", Params().int64(2))
    writer.close()
    holder.close()


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
