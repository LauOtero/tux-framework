"""Sesión MariaDB/MySQL: conexión al servidor y transacciones."""

from .connection import Connection, client_version
from .transaction import Transaction
