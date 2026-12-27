"""Carga de libmariadb: re-exporta la utilidad común de ``tux_framework.sys.dynlib``.

La búsqueda de candidatas (``$CONDA_PREFIX/lib``, ``lib/mariadb``, junto al
ejecutable, ``../lib`` y rpath), el ``dlopen`` y la resolución de símbolos
viven una sola vez en ``tux_framework.sys.dynlib`` para evitar divergencias
entre motores.
"""

from tux_framework.sys.dynlib import (
    executable_dir,
    find_library,
    library_candidates,
    open_library,
    resolve_symbol,
)
