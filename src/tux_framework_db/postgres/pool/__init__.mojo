"""Pool de conexiones PostgreSQL (opcional; requiere el tin ``threads``)."""

from .pool import ConnectionPool, Lease, PoolConfig, PoolStats
