"""Fachada Tier 0 del componente MAX (inferencia y tensores de dispositivo).

No importa `tux-framework`: el modo autónomo de MAX sólo requiere `tux-framework-common` y
`max.*`. El modo conjunto se construye pasando una `GpuSession` (que implementa
`GpuBackend`/`GpuCalibrator`) a las funciones genéricas de `tux_framework.api.hal`.
"""

from std.collections import List, Span
from std.memory import ImmPointer, MutPointer

from contracts.config import Config
from contracts.domain import BackendId
from contracts.errors import HalError, HalErrorKind
from contracts.tensor import QuantFormat, Tensor
from inference import engine
from operators import general as operators
from operators.buffer import DeviceTensor
from runtime.session import GpuSession
from runtime.state import gpu_profile_name


def gpu_available() -> Bool:
    """True si el acelerador MAX es utilizable en este proceso."""
    return operators.gpu_available()


def gpu_profile() -> String:
    """Perfil de kernels activo (`vendor:perfil`)."""
    return gpu_profile_name()


def create_session() -> GpuSession:
    """Crea una sesión GPU MAX con contexto persistente."""
    return GpuSession.create()


def alloc_device_tensor[
    dtype: DType
](session: GpuSession, n: Int) raises HalError -> DeviceTensor[dtype]:
    """Reserva un tensor persistente en el dispositivo con RAII."""
    var state = session.state_or_raise()
    return operators.make_device_tensor[dtype](state, n)


def copy_to_device[
    dtype: DType
](
    session: GpuSession,
    buf: DeviceTensor[dtype],
    src: ImmPointer[Scalar[dtype], _],
) raises HalError:
    """Copia asincrónica host→dispositivo sobre un tensor residente."""
    _ = session
    try:
        buf.copy_from_host(src)
    except e:
        raise HalError(
            kind=HalErrorKind.device_fault,
            detail=String(e),
            device=-1,
        )


def copy_from_device[
    dtype: DType
](
    session: GpuSession,
    buf: DeviceTensor[dtype],
    dst: MutPointer[Scalar[dtype], _],
) raises HalError:
    """Copia asincrónica dispositivo→host sobre un tensor residente."""
    _ = session
    try:
        buf.copy_to_host(dst)
    except e:
        raise HalError(
            kind=HalErrorKind.device_fault,
            detail=String(e),
            device=-1,
        )


def _check_device_cfg(cfg: Config) raises HalError:
    guard (
        not cfg.realtime
        and cfg.prefer != BackendId.cpu_simd
        and cfg.prefer != BackendId.software
    ) else:
        raise HalError(
            kind=HalErrorKind.not_supported,
            detail="buffer de dispositivo requiere acelerador activo (no realtime)",
            device=-1,
        )


def map_f32_device(
    session: GpuSession,
    src: DeviceTensor[.float32],
    dst: DeviceTensor[.float32],
    factor: Float32 = 2.0,
    cfg: Config = Config.auto(),
) raises HalError:
    """Encola `dst = src * factor` en VRAM/UMA sin cruzar el bus host."""
    guard src.len() == dst.len() else:
        raise HalError(
            kind=HalErrorKind.invalid_argument,
            detail="longitudes distintas en map_f32_device",
            device=-1,
        )
    guard src.len() > 0 else:
        return
    _check_device_cfg(cfg)
    var state = session.state_or_raise()
    guard operators.map_buffer(state, src, dst, factor) else:
        raise HalError(
            kind=HalErrorKind.device_fault,
            detail="fallo al encolar map_f32_device",
            device=-1,
        )


def reduce_f32_device(
    session: GpuSession,
    src: DeviceTensor[.float32],
    cfg: Config = Config.auto(),
) raises HalError -> Float32:
    """Reduce deterministamente un tensor residente en el dispositivo."""
    guard src.len() > 0 else:
        return Float32(0)
    _check_device_cfg(cfg)
    var state = session.state_or_raise()
    var result = operators.reduce_buffer(state, src)
    guard Bool(result) else:
        raise HalError(
            kind=HalErrorKind.device_fault,
            detail="fallo en reduce_f32_device",
            device=-1,
        )
    return result.value()


def synchronize_device(session: GpuSession) raises HalError:
    """Espera a que terminen las operaciones encoladas en el dispositivo."""
    var state = session.state_or_raise()
    guard operators.synchronize(state) else:
        raise HalError(
            kind=HalErrorKind.device_fault,
            detail="no se pudo sincronizar el dispositivo",
            device=-1,
        )


def inference_available() -> Bool:
    """True si el motor MAX puede cargar artefactos AOT en este proceso."""
    return engine.inference_available()


def engine_status() -> String:
    """Estado legible del motor de inferencia MAX."""
    return engine.engine_status()


def detect_quantization(path: String) -> QuantFormat:
    """Detección heurística de cuantización de un artefacto AOT."""
    return engine.detect_quantization(path)


def load_model(
    path: String, allow_accelerator: Bool = True
) raises HalError -> engine.MaxModel:
    """Carga un artefacto AOT de MAX con degradación automática a CPU."""
    return engine.MaxModel.load(path, allow_accelerator)


def infer(
    mut model: engine.MaxModel, inputs: Span[Tensor, ...]
) raises HalError -> List[Tensor]:
    """Ejecuta `model` sobre `inputs` y devuelve vistas válidas hasta la siguiente llamada."""
    return model.infer(inputs)
