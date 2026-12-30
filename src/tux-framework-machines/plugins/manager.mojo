# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
"""PluginManager unificado: descubrimiento, compilación y carga de plugins en Mojo puro.

Engloba todo el ciclo de vida de plugins sin código C:
  discover → prepare → load → enable/disable

Cada plugin es un único archivo .mojo que compila a .so con
`mojo build --emit=shared-lib`.

Integra con `tux_framework.plugin` (PluginBridge) y `contracts.domain`.
"""

import std
import std.collections
import std.io
import std.os
import std.os.path
from std.os import listdir, path
from .types import PluginEntry, PluginInfo, PluginKind, tux_plugins_abi_version
from .compiler import PluginCompiler
from .loader import PluginBridge, PluginLoadError
from tux_framework.plugin.driver_abi import PluginManifest
from contracts.domain import BackendId, DeviceKind

struct PluginManager(Copyable, Movable):
    """Gestor unificado de plugins en Mojo puro."""

    var plugin_dirs: List[String]
    var entries: Dict[String, PluginEntry]
    var bridges: Dict[String, PluginBridge]
    var compiler: PluginCompiler
    var enabled: Dict[String, Bool]
    var states: Dict[String, String]

    def __init__(out self, plugin_dirs: List[String]) raises:
        self.plugin_dirs = plugin_dirs.copy()
        self.entries = Dict[String, PluginEntry]()
        self.bridges = Dict[String, PluginBridge]()
        self.compiler = PluginCompiler()
        self.enabled = Dict[String, Bool]()
        self.states = Dict[String, String]()

    def discover_plugins(self) raises -> List[PluginEntry]:
        """Descubre todos los archivos .mojo bajo los directorios de plugins.

        Un plugin es un único archivo .mojo (no un directorio).
        Se ignoran directorios i18n y archivos __init__.
        """

        var found: List[PluginEntry] = List[PluginEntry]()
        var priority = 100
        var seen_dirs: List[String] = List[String]()

        for base_dir in self.plugin_dirs:
            if not std.os.path.exists(base_dir):
                continue

            var scanned: List[String] = List[String]()
            self._scan_dir(base_dir, "", mut found, mut priority, mut scanned)

        return found^

    def _scan_dir(
        mut self,
        dir_path: String,
        rel_prefix: String,
        mut found: List[PluginEntry],
        mut priority: Int,
        mut scanned: List[String],
    ) raises:
        """Escanea recursivamente un directorio en busca de plugins .mojo."""

        if scanned.contains(dir_path):
            return
        scanned.append(dir_path.copy())

        var entries: List[String]
        try:
            entries = listdir(dir_path)
        except e:
            return

        for name in entries:
            var name_str = String(name)
            if name_str == "i18n" or name_str == "__init__":
                continue

            var full = path.join(dir_path, name_str)
            if std.os.path.isdir(full):
                var dir_rel = name_str
                if rel_prefix.byte_length() > 0:
                    dir_rel = rel_prefix + "/" + name_str
                self._scan_dir(full, dir_rel, mut found, mut priority, mut scanned)
            elif name_str.endswith(".mojo"):
                var base = String(path.basename(name_str).split(".mojo")[0])
                if base == "__init__":
                    continue

                var file_rel = base
                if rel_prefix.byte_length() > 0:
                    file_rel = rel_prefix + "/" + base

                var kind = self._infer_kind(file_rel)
                var plugin_id = file_rel

                var entry = PluginEntry(
                    plugin_id.copy(),
                    kind,
                    full.copy(),
                    "",
                    "",
                    tux_plugins_abi_version,
                    priority,
                )

                self.entries[plugin_id.copy()] = entry.copy()
                self.enabled[plugin_id.copy()] = True
                self.states[plugin_id.copy()] = "discovered"
                found.append(entry.copy())
                priority -= 1

    def _infer_kind(self, rel_path: String) -> PluginKind:
        """Infere el tipo de plugin desde su ruta relativa."""

        if "kinematics" in rel_path:
            return PluginKind(kind=PluginKind.Kind.kinematics)
        if "standard" in rel_path:
            return PluginKind(kind=PluginKind.Kind.standard)
        return PluginKind(kind=PluginKind.Kind.custom)

    def prepare_plugins(mut self) raises:
        """Compila todos los plugins descubiertos (incremental, por hash)."""

        var entries = self.discover_plugins()
        print("[PLUGIN-MANAGER] Descubiertos " + String(len(entries)) + " plugins.")

        for entry in entries:
            var plugin_id = entry.id.copy()

            try:
                var compiled = self.compiler.compile_if_needed(mut entry)
                entry.compiled_path = compiled.copy()
                self.entries[plugin_id.copy()] = entry.copy()
                self.states[plugin_id.copy()] = "prepared"
                print("[PLUGIN-MANAGER] Preparado: " + plugin_id)
            except e:
                self.states[plugin_id.copy()] = "failed"
                print("[PLUGIN-MANAGER] Fallo preparando " + plugin_id + ": " + String(e))

    def load_plugin(self, plugin_id: String) raises -> PluginInfo:
        """Carga un plugin preparado y retorna su información."""

        if not self.entries.contains(plugin_id):
            raise PluginLoadError(plugin_id, "Plugin no descubierto")

        var entry = self.entries.get(plugin_id).copy()
        var bridge = PluginBridge(entry)
        var info = bridge.load()

        self.bridges[plugin_id.copy()] = bridge.copy()
        self.states[plugin_id.copy()] = "loaded"
        return info.copy()

    def unload_plugin(self, plugin_id: String):
        """Descarga un plugin cargado."""

        if self.bridges.contains(plugin_id):
            var bridge = self.bridges.get(plugin_id).copy()
            bridge.unload()
            self.bridges.remove(plugin_id)
        self.states[plugin_id.copy()] = "unloaded"

    def enable_plugin(self, plugin_id: String) raises -> Bool:
        """Activa un plugin (carga si no está cargado)."""

        if plugin_id not in self.entries:
            self.states[plugin_id.copy()] = "missing"
            return False

        try:
            if not self.bridges.contains(plugin_id):
                self.load_plugin(plugin_id)
            self.enabled[plugin_id.copy()] = True
            self.states[plugin_id.copy()] = "enabled"
            return True
        except e:
            self.states[plugin_id.copy()] = "failed"
            return False

    def disable_plugin(self, plugin_id: String):
        """Desactiva y descarga un plugin."""

        self.unload_plugin(plugin_id)
        self.enabled[plugin_id.copy()] = False
        self.states[plugin_id.copy()] = "disabled"

    def is_enabled(self, plugin_id: String) -> Bool:
        return self.enabled.get(plugin_id, False)

    def plugin_state(self, plugin_id: String) -> String:
        return self.states.get(plugin_id, "unknown")

    def get_entry(self, plugin_id: String) -> Optional[PluginEntry]:
        if self.entries.contains(plugin_id):
            return Optional.some(self.entries.get(plugin_id).copy())
        return Optional.none()

    def list_plugins(self) -> List[PluginEntry]:
        var out: List[PluginEntry] = List[PluginEntry]()
        for id in self.entries.keys():
            var entry = self.entries.get(id).copy()
            out.append(entry)
        return out^
