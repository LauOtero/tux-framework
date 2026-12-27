"""Puente entre el modelo de dispositivos de tux-framework y los plugins externos."""

from std.ffi import OwnedDLHandle, c_int
from std.memory import Pointer
from std.origin import ImmOrigin, MutUntrackedOrigin, MutUnsafeUntrackedOrigin

from contracts.errors import HalError, HalErrorKind
from tux_framework.plugin.driver_abi import PluginManifest, tux_framework_ABI_VERSION
from tux_framework.plugin.loader import load_manifest, resolve_library_path

# Índices (en palabras de 8 B) de la vtable C `tux_frameworkDriverVTable`:
# 0=name, 1=device_count(+padding), 2=probe, 3=context_create, 4=queue_create,
# 5=mem_alloc, 6=mem_free, 7=mem_copy, 8=kernel_launch, 9=event_create,
# 10=event_sync, 11=event_query, 12=destroy.
comptime _VT_PROBE = 2
comptime _VT_CONTEXT_CREATE = 3
comptime _VT_QUEUE_CREATE = 4
comptime _VT_MEM_ALLOC = 5
comptime _VT_MEM_FREE = 6
comptime _VT_MEM_COPY = 7
comptime _VT_EVENT_CREATE = 9
comptime _VT_EVENT_SYNC = 10
comptime _VT_EVENT_QUERY = 11
comptime _VT_DESTROY = 12

@inline(.always)
def _read_slot(vtable_addr: UInt64, slot: Int) -> UInt64:
    """Lee una palabra de la vtable C devuelta por el plugin."""
    var words = Pointer[UInt64, MutUnsafeUntrackedOrigin](
        unsafe_from_address=Int(vtable_addr)
    )
    return words.unsafe_offset(slot).unsafe_load()


@fieldwise_init
struct _DriverCall[ret: RegisterPassable, origin: ImmOrigin](
    TrivialRegisterPassable
):
    """Proxy de llamada C-ABI que mantiene prestado el `OwnedDLHandle`.

    El campo `_lib` ancla el origen al handle para que `dlclose` no se ejecute
    durante la llamada; los punteros se pasan como direcciones `Int` para
    evitar ambigüedades de ABI en Mojo 1.3.
    """

    var _opaque: Pointer[NoneType, MutUntrackedOrigin]
    var _lib: Pointer[OwnedDLHandle, Self.origin]

    @inline(.always)
    def __call__[*T: AnyType](self, *args: *T) -> Self.ret:
        var typed_fn = Pointer(to=self._opaque).unsafe_bitcast[
            def(*a: *T) thin abi("C") -> Self.ret
        ]()[]
        return typed_fn(*args)


struct PluginBackend(Movable):
    """Backend de plugin cargado dinámicamente con RAII (`OwnedDLHandle`).

    `load()` resuelve la biblioteca por SO, obtiene la vtable mediante
    `entry_symbol`, invoca `probe()` y ejecuta un KAT inicial sobre memoria y
    eventos. Si `probe()` no encuentra hardware o el KAT falla, el backend
    queda con `healthy=False` y el runtime sigue usando CPU (fallback).
    """

    var manifest: PluginManifest
    var healthy: Bool
    var device_count: UInt32
    var _handle: OwnedDLHandle
    var _vtable_addr: UInt64
    var _driver_addr: UInt64

    def __init__(
        out self,
        var manifest: PluginManifest,
        healthy: Bool,
        device_count: UInt32,
        var handle: OwnedDLHandle,
        vtable_addr: UInt64,
        driver_addr: UInt64,
    ):
        self.manifest = manifest^
        self.healthy = healthy
        self.device_count = device_count
        self._handle = handle^
        self._vtable_addr = vtable_addr
        self._driver_addr = driver_addr

    def __deinit__(deinit self):
        if self._driver_addr != 0 and self._vtable_addr != 0:
            _ = self._invoke[NoneType](_VT_DESTROY, Int(self._driver_addr))

    @inline(.always)
    def _invoke[ret: RegisterPassable, *T: AnyType](
        self, slot: Int, *args: *T
    ) -> ret:
        var fn_addr = _read_slot(self._vtable_addr, slot)
        var call = _DriverCall[ret, origin_of(self._handle)](
            Pointer[NoneType, MutUntrackedOrigin](
                unsafe_from_address=Int(fn_addr)
            ),
            Pointer(to=self._handle),
        )
        return call(*args)

    def is_healthy(self) -> Bool:
        return self.healthy

    def is_loaded(self) -> Bool:
        return True

    def self_test(self) -> Bool:
        """Ejecuta de nuevo el KAT de memoria/eventos sobre el driver."""
        return self._run_kat()

    @staticmethod
    def load(manifest_path: String) raises HalError -> PluginBackend:
        var manifest = load_manifest(manifest_path)
        var lib_path = resolve_library_path(manifest.library)
        try:
            var handle = OwnedDLHandle(lib_path)
            guard manifest.entry_symbol.byte_length() > 0 else:
                raise HalError(
                    kind=HalErrorKind.plugin_load_failed,
                    detail="manifiesto de plugin sin campo entry_symbol",
                    device=-1,
                )
            var getter = handle.get_function[UInt64](manifest.entry_symbol)
            var vtable_addr = getter()
            guard vtable_addr != 0 else:
                raise HalError(
                    kind=HalErrorKind.plugin_load_failed,
                    detail="vtable nula devuelta por el plugin",
                    device=-1,
                )

            var device_count = UInt32(_read_slot(vtable_addr, 1) & 0xFFFF_FFFF)
            var slots_ok = (
                _read_slot(vtable_addr, _VT_PROBE) != 0
                and _read_slot(vtable_addr, _VT_CONTEXT_CREATE) != 0
                and _read_slot(vtable_addr, _VT_QUEUE_CREATE) != 0
                and _read_slot(vtable_addr, _VT_MEM_ALLOC) != 0
                and _read_slot(vtable_addr, _VT_MEM_FREE) != 0
                and _read_slot(vtable_addr, _VT_MEM_COPY) != 0
                and _read_slot(vtable_addr, _VT_EVENT_CREATE) != 0
                and _read_slot(vtable_addr, _VT_EVENT_SYNC) != 0
                and _read_slot(vtable_addr, _VT_EVENT_QUERY) != 0
                and _read_slot(vtable_addr, _VT_DESTROY) != 0
            )

            var backend = PluginBackend(
                manifest=manifest^,
                healthy=False,
                device_count=device_count,
                handle=handle^,
                vtable_addr=vtable_addr,
                driver_addr=0,
            )
            if not slots_ok or device_count == 0:
                return backend^

            # probe(): 0 = éxito; el resto implica fallback a CPU.
            var driver: UInt64 = 0
            var out_ptr = Pointer(to=driver)
            var rc = backend._invoke[c_int](_VT_PROBE, Int(out_ptr))
            if rc != 0 or driver == 0:
                return backend^

            backend._driver_addr = driver
            backend.healthy = backend._run_kat()
            if not backend.healthy:
                _ = backend._invoke[NoneType](_VT_DESTROY, Int(driver))
                backend._driver_addr = 0
            return backend^
        except HalError as error:
            raise error^
        except e:
            raise HalError(
                kind=HalErrorKind.plugin_load_failed,
                detail=String(e),
                device=-1,
            )

    def _run_kat(self) -> Bool:
        """KAT inicial: contexto, cola, memoria, copia, eventos y liberación."""
        guard self._driver_addr != 0 else:
            return False
        var driver = Int(self._driver_addr)

        var ctx: UInt64 = 0
        var ctx_ptr = Pointer(to=ctx)
        if self._invoke[c_int](
            _VT_CONTEXT_CREATE, driver, UInt32(0), Int(ctx_ptr)
        ) != 0 or ctx == 0:
            return False

        var queue: UInt64 = 0
        var queue_ptr = Pointer(to=queue)
        if self._invoke[c_int](
            _VT_QUEUE_CREATE, Int(ctx), UInt8(0), Int(queue_ptr)
        ) != 0 or queue == 0:
            return False

        var src: UInt64 = 0
        var dst: UInt64 = 0
        var src_ptr = Pointer(to=src)
        var dst_ptr = Pointer(to=dst)
        if self._invoke[c_int](
            _VT_MEM_ALLOC, Int(ctx), UInt(64), Int(src_ptr)
        ) != 0 or src == 0:
            return False
        if self._invoke[c_int](
            _VT_MEM_ALLOC, Int(ctx), UInt(64), Int(dst_ptr)
        ) != 0 or dst == 0:
            return False

        var src_bytes = Pointer[UInt8, MutUnsafeUntrackedOrigin](
            unsafe_from_address=Int(src)
        )
        for i in range(64):
            src_bytes.unsafe_offset(i).unsafe_store(UInt8((i * 7 + 3) & 0xFF))

        var ok = (
            self._invoke[c_int](
                _VT_MEM_COPY,
                Int(queue),
                Int(dst),
                Int(src),
                UInt(64),
            )
            == 0
        )
        if ok:
            var dst_bytes = Pointer[UInt8, MutUnsafeUntrackedOrigin](
                unsafe_from_address=Int(dst)
            )
            for i in range(64):
                if dst_bytes.unsafe_offset(i).unsafe_load() != UInt8(
                    (i * 7 + 3) & 0xFF
                ):
                    ok = False

        var ev: UInt64 = 0
        var ev_ptr = Pointer(to=ev)
        if self._invoke[c_int](
            _VT_EVENT_CREATE, Int(queue), Int(ev_ptr)
        ) != 0 or ev == 0:
            ok = False
        if ok:
            if self._invoke[c_int](_VT_EVENT_SYNC, Int(ev)) != 0:
                ok = False
        if ok:
            var ready: UInt8 = 0
            var ready_ptr = Pointer(to=ready)
            if self._invoke[c_int](
                _VT_EVENT_QUERY, Int(ev), Int(ready_ptr)
            ) != 0 or ready == UInt8(0):
                ok = False

        _ = self._invoke[c_int](_VT_MEM_FREE, Int(ctx), Int(src))
        _ = self._invoke[c_int](_VT_MEM_FREE, Int(ctx), Int(dst))
        return ok


@fieldwise_init
struct PluginBridge(Copyable, Movable):
    var manifest: PluginManifest
    var validated: Bool

    @staticmethod
    def open(manifest_path: String) raises HalError -> PluginBridge:
        var manifest = load_manifest(manifest_path)
        var ok = manifest.abi_version == tux_framework_ABI_VERSION
        return PluginBridge(manifest^, ok)

    @inline(.always)
    def is_ready(self) -> Bool:
        return self.validated
