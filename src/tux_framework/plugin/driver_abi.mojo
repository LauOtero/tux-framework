"""Contratos de datos de la ABI de plugins tux_framework."""

from contracts.domain import BackendId, DeviceKind

comptime tux_framework_ABI_VERSION = 1


@fieldwise_init
struct PluginManifest(Copyable, Movable):
    """Manifiesto declarativo de un plugin (leído de `plugin.toml`)."""

    var name: String
    var abi_version: Int
    var kind: DeviceKind
    var backend: BackendId
    var wcet_ns: UInt32
    var library: String
    var entry_symbol: String


@fieldwise_init
struct PluginInfo(Copyable, Movable):
    """Resumen de disponibilidad de un plugin cargado."""

    var manifest: PluginManifest
    var loaded: Bool
    var healthy: Bool
