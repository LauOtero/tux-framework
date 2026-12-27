"""Detección automática de motores y bibliotecas cliente disponibles.

Comprueba la disponibilidad en tiempo de ejecución de las bibliotecas
nativas (``libsqlite3``, ``libpq``, ``libmariadb``) mediante ``dlopen`` y
resuelve el motor a partir del esquema de un DSN.
"""

from std.ffi import _Global, OwnedDLHandle, RTLD
from std.os import getenv
from std.os.path import exists

from tux_framework_db.mariadb.core._dlopen import library_candidates as mariadb_candidates
from tux_framework_db.mariadb.core._ffi import libmariadb_library_file
from tux_framework_db.postgres.core._dlopen import library_candidates as postgres_candidates
from tux_framework_db.postgres.core._ffi import libpq_library_file
from tux_framework_db.sqlite.core.ffi import sqlite_available as _sqlite_loaded

from ..core.types import Backend


def _starts_with(s: String, prefix: String) -> Bool:
    """Indica si ``s`` comienza por ``prefix``."""
    var sb = s.as_bytes()
    var pb = prefix.as_bytes()
    if len(pb) > len(sb):
        return False
    for i in range(len(pb)):
        if sb[i] != pb[i]:
            return False
    return True


def _ends_with(s: String, suffix: String) -> Bool:
    """Indica si ``s`` termina en ``suffix``."""
    var sb = s.as_bytes()
    var sfx = suffix.as_bytes()
    if len(sfx) > len(sb):
        return False
    var offset = len(sb) - len(sfx)
    for i in range(len(sfx)):
        if sb[offset + i] != sfx[i]:
            return False
    return True


def _any_loadable(paths: List[String]) -> Bool:
    """Devuelve ``True`` si alguna ruta o sonobres carga con ``dlopen``."""
    for path in paths:
        if path.startswith("/") and not exists(path):
            continue
        try:
            var handle = OwnedDLHandle(path, RTLD.NOW)
            _ = handle^
            return True
        except:
            pass
    return False


def sqlite_available() -> Bool:
    """Indica si ``libsqlite3`` está cargada en este proceso.

    Refleja el estado real de ``dlopen`` de ``sqlite.core.ffi`` (no asume
    disponibilidad).

    Returns:
        ``True`` si ``libsqlite3`` cargó correctamente.
    """
    return _sqlite_loaded()


struct _Availability(Movable):
    """Resultado cacheado del sondeo de bibliotecas dinámicas."""

    var postgres: Bool
    var mariadb: Bool

    def __init__(out self, postgres: Bool, mariadb: Bool):
        """Guarda el resultado de los sondeos.

        Args:
            postgres: Si ``libpq`` carga con ``dlopen``.
            mariadb: Si ``libmariadb`` carga con ``dlopen``.
        """
        self.postgres = postgres
        self.mariadb = mariadb


def _probe_availability() -> _Availability:
    """Sondea ``libpq`` y ``libmariadb`` una sola vez por proceso.

    Usa las mismas candidatas que los loaders reales de cada motor, de modo que
    la detección no diverge de lo que ``open_library`` puede cargar.
    """
    return _Availability(
        _any_loadable(postgres_candidates(libpq_library_file())),
        _any_loadable(mariadb_candidates(libmariadb_library_file(), "mariadb")),
    )


comptime _AVAILABILITY = _Global[
    "dbbridge_detection_availability", _probe_availability
]
"""Sondeo perezoso y único de bibliotecas cargadas con ``dlopen``."""


def postgres_available() -> Bool:
    """Indica si ``libpq`` puede cargarse en este proceso.

    Returns:
        ``True`` si alguna candidata de ``libpq`` carga con ``dlopen``.
    """
    try:
        return _AVAILABILITY.get_or_create_ptr()[].postgres
    except:
        return False


def mariadb_available() -> Bool:
    """Indica si ``libmariadb`` puede cargarse en este proceso.

    Returns:
        ``True`` si alguna candidata de ``libmariadb`` carga con ``dlopen``.
    """
    try:
        return _AVAILABILITY.get_or_create_ptr()[].mariadb
    except:
        return False


def available_backends() -> List[Backend]:
    """Lista los motores disponibles en el entorno actual.

    Returns:
        Motores en orden de preferencia (SQLite primero).
    """
    var out = List[Backend]()
    if sqlite_available():
        out.append(Backend.sqlite)
    if postgres_available():
        out.append(Backend.postgres)
    if mariadb_available():
        out.append(Backend.mysql)
    return out^


def detect_backend_from_dsn(dsn: StringSpan) -> Optional[Backend]:
    """Infiere el motor a partir del esquema o extensión de un DSN.

    Args:
        dsn: URI de conexión o ruta de fichero.

    Returns:
        Motor inferido o ``None`` si no hay pistas.
    """
    var s = String(dsn)
    var lowered = s.lower()
    if _starts_with(lowered, "postgres://") or _starts_with(
        lowered, "postgresql://"
    ):
        return Backend.postgres
    if _starts_with(lowered, "mysql://") or _starts_with(lowered, "mariadb://"):
        return Backend.mysql
    if (
        _starts_with(lowered, "sqlite://")
        or _starts_with(lowered, "sqlite:")
        or lowered == ":memory:"
    ):
        return Backend.sqlite
    if (
        _ends_with(lowered, ".db")
        or _ends_with(lowered, ".sqlite")
        or _ends_with(lowered, ".sqlite3")
    ):
        return Backend.sqlite
    return None


def backend_from_env() -> Optional[Backend]:
    """Lee el motor seleccionado por la variable ``DBBRIDGE_BACKEND``.

    Returns:
        Motor parseado o ``None`` si la variable no está definida o es inválida.
    """
    var raw = getenv("DBBRIDGE_BACKEND", "")
    if raw.byte_length() == 0:
        return None
    return Backend.parse(StringSpan(raw))
