"""Copias de bytes de PostgreSQL: re-exporta el kernel común de DBBridge.

El kernel vectorizado (``vectorize`` con desenrollado ×4 + cola escalar) vive
una sola vez en ``tux_framework_db.dbbridge.core.bytes``; PostgreSQL no mantiene
una copia divergente.
"""

from tux_framework_db.dbbridge.core.bytes import (
    copy_bytes_into,
    copy_bytes_to_list,
    copy_span_to_list,
)
