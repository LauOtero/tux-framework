"""tux-framework GPU (MAX): inferencia AOT y aceleración GPU (solo re-exports).

Depende de `max.*` y `tux-framework-common`, nunca de `tux-framework`. El modo conjunto se
compone pasando una `GpuSession` a la capa HAL (`tux_framework.api.hal`).
"""

comptime VERSION = "0.1.0"

from runtime.state import BLOCK_SIZE, GpuState, gpu_profile_name
from operators.plan import LaunchPlan, plan_map, plan_reduce
from operators.buffer import DeviceTensor
from runtime.session import GpuSession
from kernels.arch import active_block_size, active_profile, active_vendor
from operators.general import (
    fuse_linear_f32,
    fuse_linear_on_state,
    gpu_available,
    make_device_tensor,
    map_buffer,
    reduce_buffer,
    reduce_f32,
    reduce_on_state,
    scale_f32,
    scale_f32_zero_copy,
    scale_on_state,
    synchronize,
)
from inference.engine import (
    MaxModel,
    detect_quantization,
    engine_status,
    inference_available,
    load_model,
)
from runtime.calibrate import measure_gpu_empirical
from facade.api import (
    alloc_device_tensor,
    copy_from_device,
    copy_to_device,
    create_session,
    gpu_profile,
    infer,
    map_f32_device,
    reduce_f32_device,
    synchronize_device,
)
