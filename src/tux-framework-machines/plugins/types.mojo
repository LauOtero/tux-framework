# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
"""Tipos compartidos del sistema de plugins unificado (Mojo puro, sin C).

Integra con `tux_framework.plugin` (PluginHooks, PluginManifest, PluginInfo)
y `contracts.domain` (BackendId, DeviceKind).
"""

from std.hash import sha256
from std.string import String
from std.option import Optional

# Importación de módulos de tux-framework para integración.
from tux_framework.plugin.hooks import PluginHooks
from tux_framework.plugin.driver_abi import PluginManifest, PluginInfo as FrameworkPluginInfo
from contracts.domain import BackendId, DeviceKind

struct PluginKind:
    """Categoría de un plugin."""

    enum Kind:
        kinematics
        standard
        custom

    var kind: Kind

    def name(self) -> String:
        match self.kind:
            case .kinematics:
                return "kinematics"
            case .standard:
                return "standard"
            case .custom:
                return "custom"

@fieldwise_init
struct PluginEntry(Copyable, Movable):
    """Entrada descubierta de un plugin (único archivo .mojo)."""

    var id: String
    var kind: PluginKind
    var source_path: String
    var compiled_path: String
    var source_hash: String
    var abi_version: Int
    var priority: Int
    var enabled: Bool
    var signature_verified: Bool

    def __init__(
        out self,
        id: String,
        kind: PluginKind,
        source_path: String,
        compiled_path: String,
        source_hash: String,
        abi_version: Int,
        priority: Int,
    ):
        self.id = id.copy()
        self.kind = kind
        self.source_path = source_path.copy()
        self.compiled_path = compiled_path.copy()
        self.source_hash = source_hash.copy()
        self.abi_version = abi_version
        self.priority = priority
        self.enabled = True
        self.signature_verified = False

@fieldwise_init
struct PluginInfo(Copyable, Movable):
    """Resumen de disponibilidad de un plugin cargado."""

    var entry: PluginEntry
    var loaded: Bool
    var healthy: Bool

    def __init__(out self, entry: PluginEntry):
        self.entry = entry
        self.loaded = False
        self.healthy = False

# Versión ABI del sistema de plugins unificado (Mojo puro).
comptime tux_plugins_abi_version = 1
