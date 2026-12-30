# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
"""Sistema de plugins unificado en Mojo puro (tux-framework/machines).

Engloba descubrimiento, compilación incremental y carga dinámica
sin código C. Cada plugin es un único archivo .mojo que compila a .so.

Módulos:
    types      - Tipos compartidos (PluginEntry, PluginInfo, PluginKind)
    compiler   - Compilador incremental (mojo build --emit=shared-lib)
    loader     - Cargador dinámico (OwnedDLHandle, sin FFI manual)
    manager    - PluginManager (discover → prepare → load → enable/disable)
"""

from .plugins.types import PluginEntry, PluginInfo, PluginKind, tux_plugins_abi_version
from .plugins.compiler import PluginCompiler, PluginCompileError, CompilerConfig
from .plugins.loader import PluginBridge, PluginLoadError
from .plugins.manager import PluginManager
from .hardware.machine import MachineType, MachineState, KinematicsInfo, init
from .sys.devicetree import DtRule, DT_RULES
from .sys.topology import Topology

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
    "MachineType",
    "MachineState",
    "KinematicsInfo",
    "init",
    "DtRule",
    "DT_RULES",
    "Topology",
]
