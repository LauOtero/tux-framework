# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
"""Cargador de plugins en Mojo puro (sin C, sin FFI manual complejo).

Carga plugins compilados a .so y expone sus símbolos mediante
OwnedDLHandle (RAII: dlclose automático).

Integra con `tux_framework.plugin` (PluginBridge) y `contracts.errors`.
"""

import std
import std.collections
import std.io
import std.os
import std.ffi
from std.ffi import OwnedDLHandle, CPointer
from .types import PluginEntry, PluginInfo, tux_plugins_abi_version
from tux_framework.plugin.driver_abi import PluginManifest, PluginInfo as FrameworkPluginInfo
from contracts.errors import HalError, HalErrorKind

struct PluginLoadError(Copyable, Movable):
    """Error durante la carga de un plugin."""

    var plugin_id: String
    var message: String

    def __init__(out self, plugin_id: String, message: String):
        self.plugin_id = plugin_id.copy()
        self.message = message.copy()

# Punto de entrada C-ABI que todo plugin unificado debe exportar.
# Firma: extern "C" void* plugin_entry(void)
comptime PLUGIN_ENTRY_SYMBOL = "plugin_entry"

struct PluginBridge(Copyable, Movable):
    """Carga y gestiona plugins unificados en Mojo puro."""

    var handle: Optional[OwnedDLHandle]
    var entry: PluginEntry
    var info: PluginInfo

    def __init__(out self, entry: PluginEntry):
        self.entry = entry
        self.info = PluginInfo(entry)
        self.handle = Optional.none()

    def load(self) raises -> PluginInfo:
        """Carga el plugin .so y valida el punto de entrada."""

        var so_path = self.entry.compiled_path
        if so_path.byte_length() == 0:
            raise PluginLoadError(
                self.entry.id.copy(),
                "Plugin no tiene ruta compilada",
            )

        if not std.os.path.exists(so_path):
            raise PluginLoadError(
                self.entry.id.copy(),
                "Archivo .so no encontrado: " + so_path,
            )

        var handle = OwnedDLHandle.open(so_path)
        self.handle = Optional.some(handle.copy())

        # Resolver símbolo plugin_entry
        var entry_symbol = handle.dlsym(PLUGIN_ENTRY_SYMBOL)
        if entry_symbol.is_null():
            raise PluginLoadError(
                self.entry.id.copy(),
                "Símbolo " + String(PLUGIN_ENTRY_SYMBOL) + " no encontrado",
            )

        self.info.loaded = True
        self.info.healthy = True
        return self.info.copy()

    def unload(self):
        """Descarga el plugin y libera recursos."""

        self.handle = Optional.none()
        self.info.loaded = False
        self.info.healthy = False

    def is_loaded(self) -> Bool:
        return self.info.loaded

    def is_healthy(self) -> Bool:
        return self.info.healthy

    def entry_symbol(self) -> Optional[CPointer[Void]]:
        """Retorna el puntero al símbolo plugin_entry si está cargado."""

        if not self.is_loaded() or self.handle.is_none():
            return Optional.none()
        var handle = self.handle.unwrap()
        return handle.dlsym(PLUGIN_ENTRY_SYMBOL)
