"""Contrato de hooks de compilación para backends de plugin."""

from contracts.domain import BackendId, DeviceKind


trait PluginHooks:
    """Interfaz que cada plugin implementa para describir su destino."""

    def device_kind(self) -> DeviceKind:
        ...

    def backend(self) -> BackendId:
        ...

    def hooks_version(self) -> Int:
        ...


@fieldwise_init
struct GenericHooks(PluginHooks, Copyable, Movable):
    var kind: DeviceKind
    var backend_id: BackendId

    def device_kind(self) -> DeviceKind:
        return self.kind

    def backend(self) -> BackendId:
        return self.backend_id

    def hooks_version(self) -> Int:
        return 1


def default_generic_hooks() -> GenericHooks:
    return GenericHooks(DeviceKind.accelerator, BackendId.unknown)
