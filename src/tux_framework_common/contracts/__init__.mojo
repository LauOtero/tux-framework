"""Contratos compartidos de tux-framework (solo re-exports).

Agrupa los tipos, errores, configuración e interfaces runtime-agnósticas que
consumen tanto el componente Mojo (`tux-framework`) como el componente MAX
(`tux-framework-gpu`).
"""

from contracts.errors import HalError, HalErrorKind
from contracts.domain import (
    Arch,
    BackendId,
    DeviceKind,
    MemorySpace,
    MemorySpaceMask,
    MicroArch,
    OS,
    Vendor,
)
from contracts.capabilities import (
    MAX_DEVICES,
    CapabilitySet,
    DeviceDescriptor,
    DeviceGraph,
    empty_device,
)
from contracts.tensor import (
    MAX_MODEL_OUTPUTS,
    MAX_TENSOR_RANK,
    TENSOR_NAME_BYTES,
    QuantFormat,
    Tensor,
    TensorDType,
)
from contracts.placement import PlacementPolicy, choose_policy
from contracts.config import Config
from contracts.logging import LogLevel, LogSink, format_log
from contracts.gpu_iface import (
    GpuBackend,
    GpuCalibrator,
    GpuMeasure,
    GpuProvider,
)
