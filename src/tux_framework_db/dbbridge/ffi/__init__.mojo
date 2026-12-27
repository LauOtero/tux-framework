"""Capa de detección FFI de DBBridge.

No ejecuta SQL: agrupa la detección de bibliotecas cliente y de motor a partir
del entorno o del DSN.
"""

from .detection import (
    available_backends,
    backend_from_env,
    detect_backend_from_dsn,
    mariadb_available,
    postgres_available,
    sqlite_available,
)
