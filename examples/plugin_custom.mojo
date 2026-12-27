"""Ejemplo: validación y carga dinámica del plugin de ejemplo."""

from tux_framework.backend.plugin_bridge import PluginBackend
from tux_framework.plugin.loader import load_manifest


def main() raises:
    var manifest = load_manifest("plugins/example/plugin.toml")
    print("plugin:", manifest.name)
    print("abi_version:", manifest.abi_version)
    print("kind:", manifest.kind)
    print("backend:", manifest.backend)
    print("library:", manifest.library)
    print("entry_symbol:", manifest.entry_symbol)

    var backend = PluginBackend.load("plugins/example/plugin.toml")
    print("loaded:", backend.is_loaded())
    print("healthy:", backend.is_healthy())
    print("devices:", backend.device_count)
    print("self_test:", backend.self_test())
