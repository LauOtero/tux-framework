"""Núcleo interno del cliente PostgreSQL: FFI dinámica sobre ``libpq``.

Reúne la carga dinámica de ``libpq`` (``_ffi``), la resolución de la
biblioteca (``_dlopen``) y la celda compartida ``_ConnCell`` (``_cell``). Los
símbolos de este subpaquete son de uso interno; la API pública se expone en la
fachada ``postgres``.
"""
