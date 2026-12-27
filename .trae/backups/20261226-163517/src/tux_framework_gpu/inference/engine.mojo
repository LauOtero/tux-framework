"""Adaptador del motor de inferencia MAX 26.8 sobre su API C estable.

MAX 26.8 expone la ejecución de grafos compilados (artefactos MEF/`.m`) mediante
la API C de `libmax.so` (`M_newRuntimeContext`, `M_compileModelSync`,
`M_initModel`, `M_executeModelSync`, ...). Este módulo la envuelve en Mojo 1.3
puro con:

- `MaxModel`: propietario conjunto del contexto de ejecución, el modelo
  compilado y el modelo inicializado (`Movable`, liberación RAII).
- Degradación automática GPU/NPU → CPU: el runtime incluye el acelerador si está
  disponible y se reintenta sólo con el dispositivo host si la compilación, la
  inicialización o la ejecución en el acelerador fallan.
- Carga de artefactos AOT y detección heurística de cuantización (NVFP4, MXFP4,
  MXFP8) a partir de los marcadores de tipo del artefacto.
- Errores tipados `HalError`.

Nota de plataforma: la API C de MAX y el JIT de Mojo (`mojo run`) registran
opciones LLVM duplicadas al convivivir en el mismo proceso. Por ello la
inferencia con `max.engine` requiere compilar el ejecutable con `mojo build`
(AOT); en `mojo run` las funciones devuelven `HalError(not_supported)`.
"""

from std.collections import Array, List, Span
from std.collections.optional import Optional
from std.ffi import OwnedDLHandle, c_int, c_size_t, external_call
from std.memory import (
    MutPointer,
    Pointer,
    forget_deinit,
    unsafe_stack_allocation,
)
from std.origin import MutUntrackedOrigin
from std.os.env import getenv
from std.pathlib import Path
from std.sys.info import CompilationTarget, has_accelerator

from contracts.domain import DeviceKind
from contracts.errors import HalError, HalErrorKind
from contracts.tensor import (
    MAX_MODEL_OUTPUTS,
    MAX_TENSOR_RANK,
    QuantFormat,
    Tensor,
    TensorDType,
)
from memory.arena import ArenaAllocator


def _platform_lib_name() -> String:
    comptime if CompilationTarget.is_macos():
        return "libmax.dylib"
    else:
        return "libmax.so"


def _dl_flags() -> Int:
    # RTLD_NOW (2) en todas las plataformas; RTLD_DEEPBIND (0x8) solo en Linux.
    comptime if CompilationTarget.is_linux():
        return 10
    else:
        return 2


def _lib_candidates() -> List[String]:
    var out = List[String]()
    var lib_name = _platform_lib_name()
    var prefix = getenv("CONDA_PREFIX")
    if prefix.byte_length() > 0:
        out.append(prefix + "/lib/" + lib_name)
    var mod_home = getenv("MODULAR_HOME")
    if mod_home.byte_length() > 0:
        out.append(mod_home + "/../../lib/" + lib_name)
    out.append(lib_name)
    return out^


def _libmax_exists() -> Bool:
    var candidates = _lib_candidates()
    for i in range(len(candidates)):
        if Path(candidates[i]).exists():
            return True
    return False


def _running_under_jit() -> Bool:
    """Detecta el JIT de `mojo run` (incompatible con `dlopen(libmax)`)."""
    comptime if CompilationTarget.is_macos():
        return False
    else:
        var path = String("/proc/self/exe")
        var buf = unsafe_stack_allocation[512, UInt8]()
        var n = external_call["readlink", Int64](
            path.as_c_string_span(), buf, c_size_t(511)
        )
        if n <= 0:
            return False
        var exe = String()
        for i in range(Int(n)):
            exe += chr(Int(buf.unsafe_load(i)))
        return exe.endswith("/mojo")


def _engine_available() -> Bool:
    if _running_under_jit():
        return False
    return _libmax_exists()


def inference_available() -> Bool:
    """Indica si el motor de inferencia MAX puede cargarse en este proceso."""
    return _engine_available()


def engine_status() -> String:
    """Estado legible del subsistema de inferencia (prefijo `max.engine:`)."""
    if _running_under_jit():
        return String(
            "max.engine: no disponible en JIT de Mojo (compile con mojo build)"
        )
    if not _libmax_exists():
        return String("max.engine: sin librería libmax (API C de MAX)")
    comptime if has_accelerator():
        return String("max.engine: listo (API C MAX, AOT, acelerador detectado)")
    else:
        return String("max.engine: listo (API C MAX, AOT, solo CPU)")


def _destroy_runtime_globals():
    external_call["KGEN_CompilerRT_DestroyGlobals", NoneType]()


def _cstr_addr(mut s: String) -> UInt64:
    return UInt64(Int(s.as_c_string_span().ptr()))


def _read_cstr(addr: UInt64, limit: Int = 1024) -> String:
    if addr == 0:
        return String("")
    var p = Pointer[UInt8, MutUntrackedOrigin](unsafe_from_address=Int(addr))
    var out = String()
    for i in range(limit):
        var c = p.unsafe_load(i)
        if c == 0:
            break
        out += chr(Int(c))
    return out


def _contains_token(data: List[Byte], token: String) -> Bool:
    var tb = token.as_bytes()
    var tlen = len(tb)
    var n = len(data)
    if tlen == 0 or n < tlen:
        return False
    for i in range(n - tlen + 1):
        var ok = True
        for j in range(tlen):
            if data[i + j] != tb[j]:
                ok = False
                break
        if ok:
            return True
    return False


def detect_quantization(path: String) -> QuantFormat:
    """Detección heurística de cuantización por marcadores de tipo del MEF."""
    try:
        var p = Path(path)
        if not p.is_file():
            return QuantFormat.none
        var data = p.read_bytes()
        if _contains_token(data, String("f4e2m1")):
            if _contains_token(data, String("e8m0")):
                return QuantFormat.mxfp4
            return QuantFormat.nvfp4
        if _contains_token(data, String("f8e4m3")) or _contains_token(
            data, String("f8e5m2")
        ):
            return QuantFormat.mxfp8
        if _contains_token(data, String("e8m0")):
            return QuantFormat.mxfp8
        return QuantFormat.none
    except:
        return QuantFormat.none


@fieldwise_init
struct MaxApi(Movable):
    """Identificadores de la API C de MAX resueltos con `dlopen`/`dlsym`."""

    var new_status: def() thin abi("C") -> UInt64
    var free_status: def(UInt64) thin abi("C") -> NoneType
    var is_error: def(UInt64) thin abi("C") -> Int32
    var get_error: def(UInt64) thin abi("C") -> UInt64
    var accel_count: def() thin abi("C") -> Int32
    var new_device: def(Int32, Int32, UInt64) thin abi("C") -> UInt64
    var free_device: def(UInt64) thin abi("C") -> NoneType
    var new_rt_config: def() thin abi("C") -> UInt64
    var free_rt_config: def(UInt64) thin abi("C") -> NoneType
    var add_device: def(UInt64, UInt64) thin abi("C") -> NoneType
    var new_context: def(UInt64, UInt64) thin abi("C") -> UInt64
    var free_context: def(UInt64) thin abi("C") -> NoneType
    var new_compile_config: def() thin abi("C") -> UInt64
    var free_compile_config: def(UInt64) thin abi("C") -> NoneType
    var set_model_path: def(UInt64, UInt64) thin abi("C") -> NoneType
    var compile_model_sync: def(UInt64, UInt64, UInt64) thin abi("C") -> UInt64
    var free_compiled_model: def(UInt64) thin abi("C") -> NoneType
    var init_model: def(UInt64, UInt64, UInt64, UInt64) thin abi("C") -> UInt64
    var free_model: def(UInt64) thin abi("C") -> NoneType
    var new_tensor_map: def(UInt64) thin abi("C") -> UInt64
    var free_tensor_map: def(UInt64) thin abi("C") -> NoneType
    var new_tensor_spec: (
        def(UInt64, Int64, Int32, UInt64, UInt64) thin abi("C") -> UInt64
    )
    var free_tensor_spec: def(UInt64) thin abi("C") -> NoneType
    var borrow_tensor_into: (
        def(UInt64, UInt64, UInt64, UInt64) thin abi("C") -> NoneType
    )
    var get_tensor_by_name: (
        def(UInt64, UInt64, UInt64) thin abi("C") -> UInt64
    )
    var free_tensor: def(UInt64) thin abi("C") -> NoneType
    var execute_model_sync: (
        def(UInt64, UInt64, UInt64, UInt64) thin abi("C") -> UInt64
    )
    var get_tensor_numel: def(UInt64) thin abi("C") -> UInt64
    var get_tensor_data: def(UInt64) thin abi("C") -> UInt64
    var get_tensor_spec: def(UInt64) thin abi("C") -> UInt64
    var get_rank: def(UInt64) thin abi("C") -> Int64
    var get_dim_at: def(UInt64, UInt64) thin abi("C") -> Int64
    var get_dtype: def(UInt64) thin abi("C") -> Int32
    var get_device_type_from_spec: def(UInt64) thin abi("C") -> Int32
    var copy_tensor_to_device: (
        def(UInt64, UInt64, UInt64) thin abi("C") -> UInt64
    )

    @staticmethod
    def _from_lib(var lib: OwnedDLHandle) raises HalError -> MaxApi:
        if not (
            lib.check_symbol("M_newStatus")
            and lib.check_symbol("M_freeStatus")
            and lib.check_symbol("M_isError")
            and lib.check_symbol("M_getError")
            and lib.check_symbol("M_getAcceleratorCount")
            and lib.check_symbol("M_newDevice")
            and lib.check_symbol("M_freeDevice")
            and lib.check_symbol("M_newRuntimeConfig")
            and lib.check_symbol("M_freeRuntimeConfig")
            and lib.check_symbol("M_runtimeConfigAddDevice")
            and lib.check_symbol("M_newRuntimeContext")
            and lib.check_symbol("M_freeRuntimeContext")
            and lib.check_symbol("M_newCompileConfig")
            and lib.check_symbol("M_freeCompileConfig")
            and lib.check_symbol("M_setModelPath")
            and lib.check_symbol("M_compileModelSync")
            and lib.check_symbol("M_freeCompiledModel")
            and lib.check_symbol("M_initModel")
            and lib.check_symbol("M_freeModel")
            and lib.check_symbol("M_newAsyncTensorMap")
            and lib.check_symbol("M_freeAsyncTensorMap")
            and lib.check_symbol("M_newTensorSpec")
            and lib.check_symbol("M_freeTensorSpec")
            and lib.check_symbol("M_borrowTensorInto")
            and lib.check_symbol("M_getTensorByNameFrom")
            and lib.check_symbol("M_freeTensor")
            and lib.check_symbol("M_executeModelSync")
            and lib.check_symbol("M_getTensorNumElements")
            and lib.check_symbol("M_getTensorData")
            and lib.check_symbol("M_getTensorSpec")
            and lib.check_symbol("M_getRank")
            and lib.check_symbol("M_getDimAt")
            and lib.check_symbol("M_getDtype")
            and lib.check_symbol("M_getDeviceTypeFromSpec")
            and lib.check_symbol("M_copyTensorToDevice")
        ):
            raise HalError(
                kind=HalErrorKind.not_supported,
                detail="libmax sin símbolos requeridos",
                device=-1,
            )
        var b = lib.borrow()
        var api = MaxApi(
            b.get_function[def() thin abi("C") -> UInt64]("M_newStatus"),
            b.get_function[def(UInt64) thin abi("C") -> NoneType](
                "M_freeStatus"
            ),
            b.get_function[def(UInt64) thin abi("C") -> Int32]("M_isError"),
            b.get_function[def(UInt64) thin abi("C") -> UInt64](
                "M_getError"
            ),
            b.get_function[def() thin abi("C") -> Int32](
                "M_getAcceleratorCount"
            ),
            b.get_function[
                def(Int32, Int32, UInt64) thin abi("C") -> UInt64
            ]("M_newDevice"),
            b.get_function[def(UInt64) thin abi("C") -> NoneType](
                "M_freeDevice"
            ),
            b.get_function[def() thin abi("C") -> UInt64](
                "M_newRuntimeConfig"
            ),
            b.get_function[def(UInt64) thin abi("C") -> NoneType](
                "M_freeRuntimeConfig"
            ),
            b.get_function[
                def(UInt64, UInt64) thin abi("C") -> NoneType
            ]("M_runtimeConfigAddDevice"),
            b.get_function[
                def(UInt64, UInt64) thin abi("C") -> UInt64
            ]("M_newRuntimeContext"),
            b.get_function[def(UInt64) thin abi("C") -> NoneType](
                "M_freeRuntimeContext"
            ),
            b.get_function[def() thin abi("C") -> UInt64](
                "M_newCompileConfig"
            ),
            b.get_function[def(UInt64) thin abi("C") -> NoneType](
                "M_freeCompileConfig"
            ),
            b.get_function[
                def(UInt64, UInt64) thin abi("C") -> NoneType
            ]("M_setModelPath"),
            b.get_function[
                def(UInt64, UInt64, UInt64) thin abi("C") -> UInt64
            ]("M_compileModelSync"),
            b.get_function[def(UInt64) thin abi("C") -> NoneType](
                "M_freeCompiledModel"
            ),
            b.get_function[
                def(UInt64, UInt64, UInt64, UInt64) thin abi("C") -> UInt64
            ]("M_initModel"),
            b.get_function[def(UInt64) thin abi("C") -> NoneType](
                "M_freeModel"
            ),
            b.get_function[def(UInt64) thin abi("C") -> UInt64](
                "M_newAsyncTensorMap"
            ),
            b.get_function[def(UInt64) thin abi("C") -> NoneType](
                "M_freeAsyncTensorMap"
            ),
            b.get_function[
                def(UInt64, Int64, Int32, UInt64, UInt64) thin abi("C")
                -> UInt64
            ]("M_newTensorSpec"),
            b.get_function[def(UInt64) thin abi("C") -> NoneType](
                "M_freeTensorSpec"
            ),
            b.get_function[
                def(UInt64, UInt64, UInt64, UInt64) thin abi("C") -> NoneType
            ]("M_borrowTensorInto"),
            b.get_function[
                def(UInt64, UInt64, UInt64) thin abi("C") -> UInt64
            ]("M_getTensorByNameFrom"),
            b.get_function[def(UInt64) thin abi("C") -> NoneType](
                "M_freeTensor"
            ),
            b.get_function[
                def(UInt64, UInt64, UInt64, UInt64) thin abi("C") -> UInt64
            ]("M_executeModelSync"),
            b.get_function[def(UInt64) thin abi("C") -> UInt64](
                "M_getTensorNumElements"
            ),
            b.get_function[def(UInt64) thin abi("C") -> UInt64](
                "M_getTensorData"
            ),
            b.get_function[def(UInt64) thin abi("C") -> UInt64](
                "M_getTensorSpec"
            ),
            b.get_function[def(UInt64) thin abi("C") -> Int64]("M_getRank"),
            b.get_function[
                def(UInt64, UInt64) thin abi("C") -> Int64
            ]("M_getDimAt"),
            b.get_function[def(UInt64) thin abi("C") -> Int32]("M_getDtype"),
            b.get_function[def(UInt64) thin abi("C") -> Int32](
                "M_getDeviceTypeFromSpec"
            ),
            b.get_function[
                def(UInt64, UInt64, UInt64) thin abi("C") -> UInt64
            ]("M_copyTensorToDevice"),
        )
        # `dlclose(libmax)` durante la destrucción desestabiliza el teardown del
        # runtime de MAX (hilos/statics activos): mantenemos la librería cargada
        # hasta el fin del proceso.
        forget_deinit(lib^)
        return api^

    @staticmethod
    def open() raises HalError -> MaxApi:
        if _running_under_jit():
            raise HalError(
                kind=HalErrorKind.not_supported,
                detail=(
                    "max.engine requiere binario AOT (mojo build): el JIT de"
                    " Mojo colisiona con libmax"
                ),
                device=-1,
            )
        var candidates = _lib_candidates()
        var last_err = String("")
        for i in range(len(candidates)):
            try:
                var lib = OwnedDLHandle(candidates[i], _dl_flags())
                return MaxApi._from_lib(lib^)
            except HalError as err:
                raise err^
            except e:
                last_err = String(e)
        raise HalError(
            kind=HalErrorKind.not_supported,
            detail="libmax no disponible: " + last_err,
            device=-1,
        )


@fieldwise_init
struct _Loaded(Movable):
    var rt_config: UInt64
    var host: UInt64
    var accelerator: UInt64
    var context: UInt64
    var compiled: UInt64
    var model: UInt64


def _error_text(api: MaxApi, status: UInt64) -> String:
    return _read_cstr(api.get_error(status))


def _compile_init(
    api: MaxApi, path: String, use_accelerator: Bool
) raises HalError -> _Loaded:
    var status = api.new_status()
    var cfg = api.new_rt_config()
    var host = api.new_device(Int32(0), Int32(0), status)
    var accel: UInt64 = 0
    var ctx: UInt64 = 0
    var compiled: UInt64 = 0
    var model: UInt64 = 0
    var cc: UInt64 = 0
    var failed = api.is_error(status) != 0 or host == 0
    var path_copy = path
    var cc_box = unsafe_stack_allocation[1, UInt64]()
    if not failed:
        api.add_device(cfg, host)
    if not failed and use_accelerator:
        accel = api.new_device(Int32(1), Int32(0), status)
        if api.is_error(status) != 0 or accel == 0:
            failed = True
        else:
            api.add_device(cfg, accel)
    if not failed:
        ctx = api.new_context(cfg, status)
        if api.is_error(status) != 0 or ctx == 0:
            failed = True
    if not failed:
        cc = api.new_compile_config()
        api.set_model_path(cc, _cstr_addr(path_copy))
        cc_box.unsafe_store(0, cc)
        compiled = api.compile_model_sync(ctx, UInt64(Int(cc_box)), status)
        if api.is_error(status) != 0 or compiled == 0:
            failed = True
        else:
            # La propiedad del `M_CompileConfig` se transfiere a MAX.
            cc = 0
    if not failed:
        model = api.init_model(ctx, compiled, 0, status)
        if api.is_error(status) != 0 or model == 0:
            failed = True

    if failed:
        var detail = _error_text(api, status)
        if model != 0:
            api.free_model(model)
        if compiled != 0:
            api.free_compiled_model(compiled)
        if cc != 0:
            api.free_compile_config(cc)
        if ctx != 0:
            api.free_context(ctx)
        if accel != 0:
            api.free_device(accel)
        if host != 0:
            api.free_device(host)
        if cfg != 0:
            api.free_rt_config(cfg)
        api.free_status(status)
        raise HalError(
            kind=HalErrorKind.device_fault,
            detail="max.engine: " + detail,
            device=-1,
        )
    api.free_status(status)
    return _Loaded(cfg, host, accel, ctx, compiled, model)


def _input_name(t: Tensor, index: Int) -> String:
    var n = t.name()
    if n.byte_length() > 0:
        return n^
    return "input" + String(index)


def _dtype_from_code(code: Int32) -> Optional[TensorDType]:
    if code == Int32(17 | 64):
        return Optional[TensorDType](TensorDType.float32)
    if code == Int32(15 | 64):
        return Optional[TensorDType](TensorDType.float16)
    if code == Int32(16 | 64):
        return Optional[TensorDType](TensorDType.bfloat16)
    if code == Int32(11 | 64):
        return Optional[TensorDType](TensorDType.float8_e4m3fn)
    if code == Int32(13 | 64):
        return Optional[TensorDType](TensorDType.float8_e5m2)
    if code == Int32(0 | 64):
        return Optional[TensorDType](TensorDType.float4_e2m1fn)
    if code == Int32((3 << 1) | 128 | 1):
        return Optional[TensorDType](TensorDType.int8)
    if code == Int32((3 << 1) | 128):
        return Optional[TensorDType](TensorDType.uint8)
    if code == Int32((5 << 1) | 128 | 1):
        return Optional[TensorDType](TensorDType.int32)
    if code == Int32((6 << 1) | 128 | 1):
        return Optional[TensorDType](TensorDType.int64)
    return Optional[TensorDType]()


def _free_output_handles(
    api: MaxApi,
    handles: Array[UInt64, MAX_MODEL_OUTPUTS],
    host_handles: Array[UInt64, MAX_MODEL_OUTPUTS],
    count: Int,
):
    for i in range(count):
        if host_handles[i] != 0:
            api.free_tensor(host_handles[i])
        if handles[i] != 0:
            api.free_tensor(handles[i])


struct MaxModel(Movable):
    """Propietario del contexto, modelo compilado y modelo inicializado de MAX."""

    var path: String
    var quantization: QuantFormat
    var preferred_device: DeviceKind
    var accelerator_attached: Bool
    var _api: MaxApi
    var _rt_config: UInt64
    var _host: UInt64
    var _accelerator: UInt64
    var _context: UInt64
    var _compiled: UInt64
    var _model: UInt64
    var _out_arena: Optional[ArenaAllocator]
    var _out_arena_capacity: Int

    def __init__(
        out self,
        var path: String,
        quantization: QuantFormat,
        accelerator_attached: Bool,
        var api: MaxApi,
        loaded: _Loaded,
    ):
        self.path = path^
        self.quantization = quantization
        self.preferred_device = (
            DeviceKind.accelerator if accelerator_attached else DeviceKind.cpu
        )
        self.accelerator_attached = accelerator_attached
        self._api = api^
        self._rt_config = loaded.rt_config
        self._host = loaded.host
        self._accelerator = loaded.accelerator
        self._context = loaded.context
        self._compiled = loaded.compiled
        self._model = loaded.model
        self._out_arena = Optional[ArenaAllocator]()
        self._out_arena_capacity = 0

    def __deinit__(deinit self):
        # MAX registra globals (con destructores en código del modelo) en la
        # tabla compartida de KGEN. Si se libera el modelo antes de vaciar esa
        # tabla, `KGEN_CompilerRT_DestroyGlobals` (que Mojo invoca al salir)
        # intentaría llamar a punteros ya desmapeados. Vaciamos la tabla
        # mientras el código sigue activo.
        _destroy_runtime_globals()
        if self._model != 0:
            self._api.free_model(self._model)
        if self._compiled != 0:
            self._api.free_compiled_model(self._compiled)
        if self._context != 0:
            self._api.free_context(self._context)
        if self._accelerator != 0:
            self._api.free_device(self._accelerator)
        if self._host != 0:
            self._api.free_device(self._host)
        if self._rt_config != 0:
            self._api.free_rt_config(self._rt_config)

    @staticmethod
    def _compile_with_fallback(
        api: MaxApi, path: String, allow_accelerator: Bool
    ) raises HalError -> _Loaded:
        if allow_accelerator:
            try:
                return _compile_init(api, path, True)
            except HalError as accelerador_err:
                _ = accelerador_err
        return _compile_init(api, path, False)

    @staticmethod
    def load(
        path: String, allow_accelerator: Bool = True
    ) raises HalError -> MaxModel:
        """Carga y compila un artefacto AOT MEF/`.m`, con degradación a CPU."""
        guard path.byte_length() > 0 else:
            raise HalError(
                kind=HalErrorKind.invalid_argument,
                detail="ruta de modelo vacía",
                device=-1,
            )
        guard Path(path).exists() else:
            raise HalError(
                kind=HalErrorKind.not_found,
                detail="modelo no encontrado: " + path,
                device=-1,
            )
        var api = MaxApi.open()
        var quant = detect_quantization(path)
        var can_accel = allow_accelerator and api.accel_count() > 0
        var loaded = MaxModel._compile_with_fallback(api, path, can_accel)
        var attached = loaded.accelerator != 0
        var path_copy = path
        return MaxModel(path_copy^, quant, attached, api^, loaded)

    def _execute(
        mut self, inputs: Span[Tensor, ...], use_accelerator: Bool
    ) raises HalError -> List[Tensor]:
        var status = self._api.new_status()
        var inputs_map = self._api.new_tensor_map(self._context)
        var device = self._accelerator if use_accelerator else self._host
        for i in range(len(inputs)):
            var rank = inputs[i].rank()
            var shape = unsafe_stack_allocation[MAX_TENSOR_RANK, Int64]()
            for d in range(rank):
                shape.unsafe_store(d, inputs[i].dim(d))
            var nm = _input_name(inputs[i], i)
            var name_addr = _cstr_addr(nm)
            var spec = self._api.new_tensor_spec(
                UInt64(Int(shape)),
                Int64(rank),
                inputs[i].dtype.max_code(),
                name_addr,
                device,
            )
            var data_addr = UInt64(Int(inputs[i].data_ptr()))
            self._api.borrow_tensor_into(inputs_map, data_addr, spec, status)
            self._api.free_tensor_spec(spec)
            if self._api.is_error(status) != 0:
                var detail = _error_text(self._api, status)
                self._api.free_tensor_map(inputs_map)
                self._api.free_status(status)
                raise HalError(
                    kind=HalErrorKind.invalid_argument,
                    detail="entrada '" + nm + "': " + detail,
                    device=-1,
                )
        var outputs_map = self._api.execute_model_sync(
            self._context, self._model, inputs_map, status
        )
        if self._api.is_error(status) != 0 or outputs_map == 0:
            var detail = _error_text(self._api, status)
            self._api.free_tensor_map(inputs_map)
            if outputs_map != 0:
                self._api.free_tensor_map(outputs_map)
            self._api.free_status(status)
            raise HalError(
                kind=HalErrorKind.device_fault,
                detail="ejecución del modelo falló: " + detail,
                device=-1,
            )

        var handles = Array[UInt64, MAX_MODEL_OUTPUTS](fill=UInt64(0))
        var host_handles = Array[UInt64, MAX_MODEL_OUTPUTS](fill=UInt64(0))
        var src_addrs = Array[UInt64, MAX_MODEL_OUTPUTS](fill=UInt64(0))
        var dtypes = Array[TensorDType, MAX_MODEL_OUTPUTS](
            fill=TensorDType.float32
        )
        var ranks = Array[Int, MAX_MODEL_OUTPUTS](fill=0)
        var numels = Array[Int, MAX_MODEL_OUTPUTS](fill=0)
        var shapes = Array[
            SIMD[DType.int64, MAX_TENSOR_RANK], MAX_MODEL_OUTPUTS
        ](fill=SIMD[DType.int64, MAX_TENSOR_RANK](0))
        var nbytes_arr = Array[Int, MAX_MODEL_OUTPUTS](fill=0)
        var out_count = 0
        var total_bytes = 0
        var failed = False
        var error_detail = String("")

        while not failed and out_count < MAX_MODEL_OUTPUTS:
            var oname = "output" + String(out_count)
            var probe = self._api.new_status()
            var handle = self._api.get_tensor_by_name(
                outputs_map, _cstr_addr(oname), probe
            )
            var probe_failed = self._api.is_error(probe) != 0 or handle == 0
            self._api.free_status(probe)
            if probe_failed:
                break
            var idx = out_count
            handles[idx] = handle
            out_count += 1

            var spec = self._api.get_tensor_spec(handle)
            var rank = Int(self._api.get_rank(spec))
            if rank < 0 or rank > MAX_TENSOR_RANK:
                error_detail = "rango de salida fuera de rango"
                failed = True
                break
            var dtype_opt = _dtype_from_code(Int32(self._api.get_dtype(spec)))
            if not Bool(dtype_opt):
                error_detail = "tipo de salida no soportado"
                failed = True
                break
            var dtype = dtype_opt.value()
            var shape = SIMD[DType.int64, MAX_TENSOR_RANK](0)
            for d in range(rank):
                shape[d] = self._api.get_dim_at(spec, UInt64(d))
            var numel = Int(self._api.get_tensor_numel(handle))
            var data_addr = self._api.get_tensor_data(handle)
            var dev_type = self._api.get_device_type_from_spec(spec)
            if dev_type == Int32(1):
                var hout = self._api.copy_tensor_to_device(
                    handle, self._host, status
                )
                if self._api.is_error(status) != 0 or hout == 0:
                    error_detail = (
                        "copia salida a host falló: "
                        + _error_text(self._api, status)
                    )
                    if hout != 0:
                        self._api.free_tensor(hout)
                    failed = True
                    break
                host_handles[idx] = hout
                data_addr = self._api.get_tensor_data(hout)
            dtypes[idx] = dtype
            ranks[idx] = rank
            numels[idx] = numel
            shapes[idx] = shape
            src_addrs[idx] = data_addr
            var nbytes = (numel * dtype.size_bits() + 7) // 8
            nbytes_arr[idx] = nbytes
            total_bytes += ((nbytes + 63) // 64) * 64

        if not failed and out_count == 0:
            error_detail = "el modelo no produjo salidas"
            failed = True

        if failed:
            _free_output_handles(self._api, handles, host_handles, out_count)
            self._api.free_tensor_map(outputs_map)
            self._api.free_tensor_map(inputs_map)
            self._api.free_status(status)
            raise HalError(
                kind=HalErrorKind.device_fault,
                detail=error_detail,
                device=-1,
            )

        var needed = total_bytes
        if needed < 64:
            needed = 64
        if not Bool(self._out_arena) or self._out_arena_capacity < needed:
            self._out_arena = Optional[ArenaAllocator](ArenaAllocator(needed))
            self._out_arena_capacity = needed
        else:
            self._out_arena.value().reset()

        var results = List[Tensor]()
        for i in range(out_count):
            var nbytes = nbytes_arr[i]
            var dst = self._out_arena.value().allocate_unchecked(nbytes, 64)
            var src = Pointer[UInt8, MutUntrackedOrigin](
                unsafe_from_address=Int(src_addrs[i])
            )
            for b in range(nbytes):
                dst.unsafe_store(b, src.unsafe_load(b))
            var nm = "output" + String(i)
            results.append(
                Tensor.from_descriptor(
                    dtypes[i], shapes[i], ranks[i], dst, numels[i], nm
                )
            )

        _free_output_handles(self._api, handles, host_handles, out_count)
        self._api.free_tensor_map(outputs_map)
        self._api.free_tensor_map(inputs_map)
        self._api.free_status(status)
        return results^

    def infer(
        mut self, inputs: Span[Tensor, ...]
    ) raises HalError -> List[Tensor]:
        """Ejecuta el modelo; usa acelerador y degrada a CPU automáticamente."""
        guard len(inputs) > 0 else:
            raise HalError(
                kind=HalErrorKind.invalid_argument,
                detail="infer requiere al menos una entrada",
                device=-1,
            )
        if self.accelerator_attached:
            try:
                return self._execute(inputs, False)
            except HalError as host_err:
                _ = host_err
                return self._execute(inputs, True)
        return self._execute(inputs, False)


def load_model(
    path: String, allow_accelerator: Bool = True
) raises HalError -> MaxModel:
    """Carga un artefacto AOT con `MaxModel.load`."""
    return MaxModel.load(path, allow_accelerator)
