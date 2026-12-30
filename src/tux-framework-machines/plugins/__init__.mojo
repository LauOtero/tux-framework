# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
"""Sistema de plugins unificado en Mojo puro (tux-framework-machines).

Engloba descubrimiento, compilación incremental y carga dinámica
sin código C. Cada plugin es un único archivo .mojo que compila a .so.

Módulos:
    types      - Tipos compartidos (PluginEntry, PluginInfo, PluginKind)
    compiler   - Compilador incremental (mojo build --emit=shared-lib)
    loader     - Cargador dinámico (OwnedDLHandle, sin FFI manual)
    manager    - PluginManager (discover → prepare → load → enable/disable)
"""

from .types import PluginEntry, PluginInfo, PluginKind, tux_plugins_abi_version
from .compiler import PluginCompiler, PluginCompileError, CompilerConfig
from .loader import PluginBridge, PluginLoadError
from .manager import PluginManager

__all__ = [
    "PluginEntry",
    "PluginInfo",
    "PluginKind",
    "tux_plugins_abi_version",
    "PluginCompiler",
    "PluginCompileError",
    "CompilerConfig",
    "PluginBridge",
    "PluginLoadError",
    "PluginManager",
]
