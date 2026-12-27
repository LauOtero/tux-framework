"""Descripción del chip destino para el plugin de ejemplo."""

from contracts.domain import BackendId, DeviceKind

comptime TARGET_NAME = "example-accelerator"
comptime TARGET_TRIPLE = "example-accelerator-unknown-unknown"
comptime TARGET_KIND = DeviceKind.accelerator
comptime TARGET_BACKEND = BackendId.opencl
comptime TARGET_LIBRARY = "tux_framework_example_driver"
comptime TARGET_ENTRY_SYMBOL = "tux_framework_example_vtable"
comptime SHARED_MEMORY_BYTES = 65536
