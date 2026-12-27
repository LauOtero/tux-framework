"""Sesión SQLite: conexión, transacciones y versión de la biblioteca."""

from .connection import (
    Connection,
    sqlite_version,
    sqlite_version_number,
)
from .transaction import Transaction, TransactionMode
