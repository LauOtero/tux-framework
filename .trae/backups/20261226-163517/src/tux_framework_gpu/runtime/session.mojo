"""Sesión GPU MAX: dueña del contexto persistente y adaptador de contratos.

`GpuSession` implementa los traits runtime-agnósticos de `tux-framework-common`:

- `GpuBackend`: operaciones elementales con degradación que consume la capa HAL
  (`tux-framework`) en modo conjunto.
- `GpuCalibrator`: mediciones empíricas para `CostModel.measure_empirical`.

No importa `tux-framework`, por lo que el uso autónomo de MAX no requiere el
componente Mojo.
"""

from std.collections.optional import Optional
from std.memory import ImmPointer, MutPointer
from std.origin import MutUntrackedOrigin
from std.sys.info import has_accelerator

from contracts.errors import HalError, HalErrorKind
from contracts.gpu_iface import GpuCalibrator, GpuMeasure, GpuProvider
from operators import general as operators
from runtime.calibrate import measure_gpu_empirical
from runtime.state import GpuState


struct GpuSession(Copyable, Movable, GpuProvider):
    """Sesión GPU MAX; el contexto vive mientras la sesión no se descarte."""

    var _state: Optional[GpuState]

    def __init__(out self):
        self._state = None

    @staticmethod
    def create() -> GpuSession:
        """Crea la sesión y su `GpuState` si hay acelerador configurado."""
        var session = GpuSession()
        comptime if has_accelerator():
            try:
                session._state = Optional[GpuState](GpuState.create())
            except:
                session._state = None
        return session^

    def available(self) -> Bool:
        """True si la sesión posee un contexto GPU utilizable."""
        return Bool(self._state)

    def state_or_raise(self) raises HalError -> GpuState:
        guard Bool(self._state) else:
            raise HalError(
                kind=HalErrorKind.device_fault,
                detail="contexto GPU no disponible",
                device=-1,
            )
        return self._state.value().copy()

    def drop(mut self):
        """Libera el contexto GPU (p. ej. tras cuarentena del dispositivo)."""
        self._state = None

    # --- GpuBackend -------------------------------------------------------
    def gpu_available(self) -> Bool:
        return self.available()

    def offload_scale_f32(
        self,
        src: ImmPointer[Float32, MutUntrackedOrigin],
        dst: MutPointer[Float32, MutUntrackedOrigin],
        n: Int,
        factor: Float32,
    ) -> Bool:
        comptime if has_accelerator():
            if not Bool(self._state):
                return False
            return operators.scale_on_state(
                self._state.value().copy(), src, dst, n, factor
            )
        return False

    def offload_reduce_f32(
        self,
        src: ImmPointer[Float32, MutUntrackedOrigin],
        n: Int,
    ) -> Optional[Float32]:
        comptime if has_accelerator():
            if not Bool(self._state):
                return None
            return operators.reduce_on_state(
                self._state.value().copy(), src, n
            )
        return None

    def offload_fuse_linear_f32(
        self,
        src: ImmPointer[Float32, MutUntrackedOrigin],
        dst: MutPointer[Float32, MutUntrackedOrigin],
        n: Int,
        scale: Float32,
        bias: Float32,
    ) -> Bool:
        comptime if has_accelerator():
            if not Bool(self._state):
                return False
            return operators.fuse_linear_on_state(
                self._state.value().copy(), src, dst, n, scale, bias
            )
        return False

    # --- GpuCalibrator ----------------------------------------------------
    def measure_gpu(
        self, host_src: ImmPointer[Float32, MutUntrackedOrigin]
    ) -> GpuMeasure:
        comptime if has_accelerator():
            if Bool(self._state):
                try:
                    return measure_gpu_empirical(
                        self._state.value().copy(), host_src
                    )
                except:
                    pass
        return GpuMeasure(
            available=False, accel_bw=0, link_bw=0, launch_us=1, sync_us=1
        )
