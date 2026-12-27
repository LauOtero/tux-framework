"""Núcleo interno del cliente MariaDB/MySQL: FFI y soporte de ejecución.

Reúne la carga dinámica de ``libmariadb`` (``_ffi``), la resolución de la
biblioteca (``_dlopen``), la celda compartida (``_cell``) y la ejecución
preparada (``_exec``). Los símbolos de este subpaquete son de uso interno; la
API pública se expone en la fachada ``mariadb``.
"""
