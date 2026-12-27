"""Cliente SQLite en Mojo 1.3 puro sobre libsqlite3.

Fachada pública del paquete. Organización interna:

- ``types``: valores, códigos, errores y configuración.
- ``query``: parámetros, sentencias preparadas y resultados.
- ``session``: conexión y transacciones.
- ``core``: capa FFI, estado compartido y copia SIMD.

La biblioteca C se carga en runtime mediante ``dlopen``/``OwnedDLHandle`` a
través de ``tux_framework.sys.dynlib`` (sin shims en C ni Python y sin flags
de enlazado).
"""

from .query import Params, Result, ResultIterator, Row, Statement
from .session import (
    Connection,
    Transaction,
    TransactionMode,
    sqlite_version,
    sqlite_version_number,
)
from .types import (
    ConnectionConfig,
    ExtendedCode,
    JournalMode,
    OpenFlag,
    OpenFlags,
    ResultCode,
    SqliteError,
    StorageClass,
    Synchronous,
    Value,
    code_name,
)
