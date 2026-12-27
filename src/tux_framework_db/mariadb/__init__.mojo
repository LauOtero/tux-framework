"""Cliente MariaDB/MySQL para Mojo 1.3 sobre ``libmariadb``.

Este paquete expone la superficie pública usada por DBBridge y por código
directo:

- ``Connection`` — conexión con ``execute``/``query``/``begin``/``ping``.
- ``Transaction`` — guard RAII con ``commit``/``rollback``/savepoints.
- ``Params`` — constructor encadenable de parámetros ``?``.
- ``Result``, ``Row`` y ``Value`` — filas materializadas y valores tipados.
- ``ConnectionConfig`` y ``parse_connection_uri`` — configuración de conexión.
- ``MysqlError`` y ``sqlstate_parse`` — errores estructurados con SQLSTATE.

Organización interna (misma estructura que ``sqlite``):

- ``types``: configuración, errores/SQLSTATE y códec de texto.
- ``query``: parámetros, sentencias, resultados y COPY.
- ``session``: conexión y transacciones.
- ``pool``: pool de conexiones (opcional, import por nombre).
- ``core``: capa FFI, carga dinámica, celda compartida y ejecución preparada.

Solo las sentencias preparadas (``mysql_stmt_*``) transportan filas; las
sentencias de control transaccional usan ``mysql_real_query``. La biblioteca
se carga en tiempo de ejecución (sin shims C ni dependencias Python).
"""

from .core._ffi import mariadb_ffi
from .query import Param, Params, Result, Row, Value
from .session import Connection, Transaction, client_version
from .types import (
    ConnectionConfig,
    MysqlError,
    is_connection_error,
    is_deadlock,
    is_retryable,
    is_unique_violation,
    parse_connection_uri,
    sqlstate_of,
    sqlstate_parse,
)
