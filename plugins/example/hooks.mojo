"""Hooks de compilación del plugin de ejemplo."""

from contracts.domain import BackendId, DeviceKind
from tux_framework.plugin.hooks import PluginHooks

comptime HOOKS_VERSION = 1


@fieldwise_init
struct ExampleHooks(PluginHooks, Copyable, Movable):
    var kind: DeviceKind
    var backend_id: BackendId

    def device_kind(self) -> DeviceKind:
        return self.kind

    def backend(self) -> BackendId:
        return self.backend_id

    def hooks_version(self) -> Int:
        return HOOKS_VERSION


def make_hooks() -> ExampleHooks:
    return ExampleHooks(DeviceKind.accelerator, BackendId.opencl)
