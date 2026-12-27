"""Tipos públicos de MariaDB/MySQL: configuración y errores estructurados."""

from .config import ConnectionConfig, parse_connection_uri
from .errors import (
    MysqlError,
    is_connection_error,
    is_deadlock,
    is_retryable,
    is_unique_violation,
    sqlstate_of,
    sqlstate_parse,
)
