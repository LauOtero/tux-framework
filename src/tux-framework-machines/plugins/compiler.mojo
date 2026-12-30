# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
"""Compilador incremental de plugins en Mojo puro (sin C, sin CMake).

Compila cada plugin .mojo a un .so usando `mojo build --emit=shared-lib`.
El caché se basa en hash SHA-256 del fuente, evitando recompilaciones innecesarias.

Integra con `tux_framework.plugin` (PluginHooks, PluginManifest).
"""

import std
import std.collections
import std.io
import std.os
import std.os.path
import std.hash
import std.time
from std.subprocess import run
from .types import PluginEntry, PluginKind, tux_plugins_abi_version
from tux_framework.plugin.hooks import PluginHooks
from tux_framework.plugin.driver_abi import PluginManifest

struct PluginCompileError(Copyable, Movable):
    """Error durante la compilación de un plugin."""

    var plugin_id: String
    var message: String

    def __init__(out self, plugin_id: String, message: String):
        self.plugin_id = plugin_id.copy()
        self.message = message.copy()

struct CompilerConfig(Copyable, Movable):
    """Configuración del compilador Mojo."""

    var mojo_path: String
    var mojo_version: String
    var optimization: String
    var timeout_seconds: Int
    var parallel_jobs: Int
    var strip: Bool
    var include_root: String

    def __init__(out self):
        self.mojo_path = std.os.getenv("MOJO_PATH", "mojo")
        self.mojo_version = std.os.getenv("MOJO_VERSION", "1.2.0")
        self.optimization = std.os.getenv("MOJO_OPTIMIZATION", "-O3")
        self.timeout_seconds = 60
        self.parallel_jobs = 4
        self.strip = True
        self.include_root = std.os.getenv("TUX_PLUGINS_INCLUDE_ROOT", ".")

struct PluginCompiler(Copyable, Movable):
    """Compilador incremental con caché SHA-256 del fuente."""

    var config: CompilerConfig
    var compilation_cache: Dict[String, String]
    var log: List[Tuple[String, String]]

    def __init__(out self) raises:
        self.compilation_cache = Dict[String, String]()
        self.log = List[Tuple[String, String]]()
        self.config = CompilerConfig()

    def compile_if_needed(
        mut self,
        mut entry: PluginEntry,
    ) raises -> String:
        """Compila el plugin solo si el hash cambió o no existe el .so."""

        var source_hash = entry.source_hash
        if source_hash.byte_length() == 0:
            source_hash = hash_plugin_file(entry.source_path)
            entry.source_hash = source_hash.copy()

        # Verificar caché en memoria.
        if self.compilation_cache.contains(source_hash):
            var cached_path = self.compilation_cache.get(
                source_hash, ""
            )
            if cached_path.byte_length() > 0 and std.os.path.exists(cached_path):
                entry.compiled_path = cached_path.copy()
                return cached_path^

        # Verificar si ya existe el .so y es válido.
        var expected_so = self._get_compiled_path(
            entry.id, source_hash
        )
        if std.os.path.exists(expected_so):
            entry.compiled_path = expected_so.copy()
            self.compilation_cache[source_hash.copy()] = expected_so.copy()
            return expected_so^

        # Compilar desde cero.
        return self._compile_from_source(mut entry, source_hash)

    def _compile_from_source(
        mut self,
        mut entry: PluginEntry,
        source_hash: String,
    ) raises -> String:
        """Compila el plugin desde código fuente .mojo a .so."""

        var plugin_id = entry.id.copy()
        var main_mojo = entry.source_path.copy()

        if main_mojo.byte_length() == 0:
            raise PluginCompileError(
                plugin_id, "No se encontró archivo .mojo principal"
            )

        var output_so = self._get_compiled_path(plugin_id, source_hash)
        var cache_dir = std.os.path.join(
            std.os.getenv("PLUGIN_CACHE_DIR", ""), plugin_id
        )
        std.os.makedirs(cache_dir, exist_ok=True)

        var cmd = (
            "MODULAR_HOME=''"
            + " " + self.config.mojo_path
            + " build --emit=shared-lib -I '"
            + self.config.include_root
            + "' " + main_mojo
            + " -o " + output_so
            + " " + self.config.optimization
        )

        print("[PLUGIN-COMPILER] Compilando: " + plugin_id)
        print("[PLUGIN-COMPILER] " + cmd)

        var output = run(cmd)
        if output.byte_length() > 0:
            print(output)

        if not std.os.path.exists(output_so):
            var error_msg = (
                "Compilación falló (no se generó " + output_so + "): " + output
            )
            print("[PLUGIN-COMPILER ERROR] " + error_msg)
            self._log_failure(plugin_id, error_msg)
            raise PluginCompileError(plugin_id, error_msg)

        # Actualizar caché.
        entry.compiled_path = output_so.copy()
        self.compilation_cache[source_hash.copy()] = output_so.copy()
        self._log_success(plugin_id, output_so)

        print("[PLUGIN-COMPILER] Éxito: " + output_so)
        return output_so^

    def _get_compiled_path(
        self, plugin_id: String, source_hash: String
    ) raises -> String:
        """Ruta esperada del .so compilado."""

        var cache_dir = std.os.path.join(
            std.os.getenv("PLUGIN_CACHE_DIR", ""), plugin_id
        )
        std.os.makedirs(cache_dir, exist_ok=True)
        var short_hash = source_hash[byte=0:16]
        return std.os.path.join(
            cache_dir, plugin_id + "_" + short_hash + ".so"
        )

    def hash_plugin_file(source_path: String) -> String:
        """Calcula hash SHA-256 del archivo fuente (utilidad estática)."""

        var f = open(source_path, "r")
        var content = f.read()
        f.close()
        var digest = sha256(content.copy())
        return digest.to_hex()

    def _log_success(mut self, plugin_id: String, so_path: String):
        var ts = std.time.monotonic()
        self.log.append((plugin_id, "success:" + so_path + ":" + String(ts)))

    def _log_failure(mut self, plugin_id: String, error_msg: String):
        var ts = std.time.monotonic()
        self.log.append((plugin_id, "failure:" + error_msg + ":" + String(ts)))
