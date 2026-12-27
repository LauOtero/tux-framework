"""Adaptador del motor MariaDB/MySQL para DBBridge."""

from .adapter import (
    _begin,
    _execute,
    _open_connection,
    _query,
    _tx_commit,
    _tx_execute,
    _tx_is_active,
    _tx_query,
    _tx_release,
    _tx_rollback,
    _tx_rollback_to,
    _tx_savepoint,
)
