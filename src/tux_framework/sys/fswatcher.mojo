"""Watcher de sistema de ficheros nativo-kernel, determinista y zero-copy.

Linux: inotify (IN_NONBLOCK|IN_CLOEXEC) + espera vía Reactor del framework.
macOS: FSEvents (CoreServices) con callback abi(.c) y bombeo CFRunLoop.

Contrato de vida: los Span de FsEvent son válidos hasta el siguiente poll().
Cero asignación dinámica en rutas críticas; toda la memoria vive en la arena.
"""

from std.ffi import (
    OwnedDLHandle, CStringSpan, c_int, c_uint, c_long, c_size_t, c_ssize_t,
    c_double, c_char, external_call, get_errno,
)
from std.collections import Array
from std.collections.span import Span, MutSpan
from std.memory import (
    Pointer, MutPointer, ImmPointer, MutOpaquePointer, ImmOpaquePointer,
    MaybeUninit,
)
from std.origin import (
    MutUntrackedOrigin, MutUnsafeUntrackedOrigin, ImmUnsafeUntrackedOrigin,
    MutAnyOrigin, ImmAnyOrigin,
)
from std.sys.info import CompilationTarget, simd_width_of, size_of
from std.sys.intrinsics import llvm_intrinsic

from contracts.errors import HalError, HalErrorKind
from contracts.domain import BackendId
from memory.arena import ArenaAllocator
from tux_framework.core.telemetry import Telemetry, begin_cycles, elapsed_cycles
from tux_framework.dispatch.table import OpId, Tier
from tux_framework.exec.reactor import Reactor
from tux_framework.sys.dynlib import open_library, resolve_symbol

# ---------------------------------------------------------------------------
# Parámetros deterministas (acotan trabajo y memoria por poll)
# ---------------------------------------------------------------------------
comptime RING_SLOTS = 256
comptime KERNEL_CHUNK = 16384
comptime _NAME_MAX = 256
comptime _PENDING = 8
comptime _STAGE = 32
comptime _MAC_BLOB = 16384
comptime _MAC_DESCS = RING_SLOTS
comptime _PATH_CAP = 1024

# inotify
comptime _IN_NONBLOCK = 0x800
comptime _IN_CLOEXEC = 0x80000
comptime _IN_MODIFY = 0x2
comptime _IN_MOVED_FROM = 0x40
comptime _IN_MOVED_TO = 0x80
comptime _IN_CREATE = 0x100
comptime _IN_DELETE = 0x200
comptime _IN_DELETE_SELF = 0x400
comptime _IN_MOVE_SELF = 0x800
comptime _IN_UNMOUNT = 0x2000
comptime _IN_Q_OVERFLOW = 0x4000
comptime _IN_IGNORED = 0x8000
comptime _WATCH_MASK = (
    _IN_MODIFY | _IN_CREATE | _IN_DELETE | _IN_MOVED_FROM | _IN_MOVED_TO
    | _IN_DELETE_SELF | _IN_MOVE_SELF
)
comptime _EINTR = 4
comptime _EAGAIN_LINUX = 11

# FSEvents
comptime _FSE_NO_DEFER = 0x2
comptime _FSE_WATCH_ROOT = 0x4
comptime _FSE_FILE_EVENTS = 0x10
comptime _FSE_CREATE_FLAGS = _FSE_NO_DEFER | _FSE_WATCH_ROOT | _FSE_FILE_EVENTS
comptime _FSE_SINCE_NOW = 0xFFFFFFFFFFFFFFFF
comptime _FSE_MUST_SCAN = 0x1
comptime _FSE_USER_DROPPED = 0x2
comptime _FSE_KERNEL_DROPPED = 0x4
comptime _FSE_HISTORY_DONE = 0x20
comptime _FSE_ROOT_CHANGED = 0x40
comptime _FSE_ITEM_CREATED = 0x200
comptime _FSE_ITEM_REMOVED = 0x400
comptime _FSE_ITEM_INODE_META = 0x800
comptime _FSE_ITEM_RENAMED = 0x1000
comptime _FSE_ITEM_MODIFIED = 0x2000
comptime _FSE_ITEM_OWNER = 0x8000
comptime _FSE_ITEM_XATTR = 0x10000
comptime _CF_ENCODING_UTF8 = 0x08000100

comptime _IS_LINUX = CompilationTarget.is_linux()
comptime _IS_MACOS = CompilationTarget.is_macos()
comptime _TIER = Tier.cpu_simd if simd_width_of[UInt8]() > 1 else Tier.software
comptime _BACKEND = (
    BackendId.cpu_simd if simd_width_of[UInt8]() > 1 else BackendId.software
)


# ---------------------------------------------------------------------------
# Evento: unión nativa 1.3 (payloads = vistas zero-copy)
# ---------------------------------------------------------------------------
union FsEvent(Copyable, Movable):
    case created(Span[UInt8, MutAnyOrigin])
    case modified(Span[UInt8, MutAnyOrigin])
    case deleted(Span[UInt8, MutAnyOrigin])
    case renamed(Span[UInt8, MutAnyOrigin], Span[UInt8, MutAnyOrigin])
    case overflow()


# ---------------------------------------------------------------------------
# Primitivas SIMD / SWAR (aceleración hardware, trabajo acotado)
# ---------------------------------------------------------------------------
@inline(.always)
def _ctz64(x: UInt64) -> UInt64:
    return llvm_intrinsic["llvm.cttz.i64", UInt64, UInt64, Bool](
        x, True, has_side_effect=False
    )


@inline(.always)
def _scan_nul(ptr: MutPointer[UInt8, _], limit: Int) -> Int:
    """Índice del primer NUL en [0, limit). SWAR vectorial + cttz hardware."""
    comptime LANES = simd_width_of[UInt64]()
    comptime CHUNK = LANES * 8
    comptime ONES = SIMD[DType.uint64, LANES](0x0101010101010101)
    comptime HIGH = SIMD[DType.uint64, LANES](0x8080808080808080)
    var p64 = ptr.unsafe_bitcast[UInt64]()
    var i = 0
    while i + CHUNK <= limit:
        var x = p64.unsafe_load[width=LANES](i // 8)
        var m = (x - ONES) & ~x & HIGH
        var acc: UInt64 = 0
        comptime for l in range(LANES):
            acc |= m[l]
        if acc != 0:
            comptime for l in range(LANES):
                if m[l] != 0:
                    return i + l * 8 + Int(_ctz64(m[l]) >> 3)
        i += CHUNK
    while i + 8 <= limit:
        var x = p64.unsafe_load(i // 8)
        var m = (x - UInt64(0x0101010101010101)) & ~x & UInt64(0x8080808080808080)
        if m != 0:
            return i + Int(_ctz64(m) >> 3)
        i += 8
    while i < limit:
        if ptr.unsafe_load(i) == 0:
            return i
        i += 1
    return limit


@inline(.always)
def _copy_bytes(dst: MutPointer[UInt8, _], src: ImmPointer[UInt8, _], n: Int):
    comptime W = simd_width_of[UInt8]()
    var i = 0
    while i + W <= n:
        dst.unsafe_store[width=W](i, src.unsafe_load[width=W](i))
        i += W
    while i < n:
        dst.unsafe_store(i, src.unsafe_load(i))
        i += 1


@inline(.always)
def _span_of(
    ptr: MutPointer[UInt8, MutUntrackedOrigin], n: Int
) -> Span[UInt8, MutAnyOrigin]:
    return Span(unsafe_ptr=ptr, length=n).unsafe_origin_cast[MutAnyOrigin]()


# ---------------------------------------------------------------------------
# Backend macOS (FSEvents). Estado en arena → dirección estable para callback.
# ---------------------------------------------------------------------------
comptime _CFRef = ImmOpaquePointer[ImmUnsafeUntrackedOrigin]
comptime _Stream = MutOpaquePointer[MutUnsafeUntrackedOrigin]
comptime _Ctx = MutOpaquePointer[MutUnsafeUntrackedOrigin]
comptime _PathsPtr = ImmPointer[
    Pointer[c_char, ImmUnsafeUntrackedOrigin], ImmUnsafeUntrackedOrigin
]
comptime _FlagsPtr = ImmPointer[UInt32, ImmUnsafeUntrackedOrigin]
comptime _IdsPtr = ImmPointer[UInt64, ImmUnsafeUntrackedOrigin]
comptime _FSECallback = def(
    _CFRef, _Ctx, c_size_t, _PathsPtr, _FlagsPtr, _IdsPtr
) thin abi(.c)


@fieldwise_init
struct _MacDesc(Copyable, Movable):
    var off: Int32
    var len: Int32
    var flags: UInt32


@fieldwise_init
struct _MacState(Copyable, Movable):
    var blob: MutPointer[UInt8, MutUntrackedOrigin]
    var blob_cap: Int
    var blob_used: Int
    var descs: MutPointer[_MacDesc, MutUntrackedOrigin]
    var desc_cap: Int
    var desc_count: Int
    var overflow: Bool


def _mac_callback(
    stream: _CFRef, ctx: _Ctx, n: c_size_t,
    paths: _PathsPtr, flags: _FlagsPtr, ids: _IdsPtr,
) abi(.c):
    """Callback C thin: copia rutas al blob acotado; nunca lanza ni asigna."""
    _ = stream
    _ = ids
    var st = ctx.unsafe_bitcast[_MacState]()
    for i in range(Int(n)):
        if st[].desc_count >= st[].desc_cap:
            st[].overflow = True
            return
        var s = CStringSpan(unsafe_from_ptr=paths.unsafe_load(i))
        var bytes = s.as_bytes()
        var L = len(bytes)
        if L <= 0 or L > _PATH_CAP or st[].blob_used + L > st[].blob_cap:
            st[].overflow = True
            return
        _copy_bytes(
            st[].blob.unsafe_offset(st[].blob_used),
            bytes.unsafe_ptr().unsafe_bitcast[UInt8](),
            L,
        )
        st[].descs.unsafe_store(
            st[].desc_count,
            _MacDesc(Int32(st[].blob_used), Int32(L), flags.unsafe_load(i)),
        )
        st[].blob_used += L
        st[].desc_count += 1


@fieldwise_init
struct _MacBackend(Movable):
    var lib: OwnedDLHandle
    var stream: _Stream
    var cf_paths: _CFRef
    var cf_path: _CFRef
    var mode: _CFRef
    var state: MutPointer[_MacState, MutUntrackedOrigin]
    var run_in_mode: def(_CFRef, c_double, Bool) thin abi(.c) -> Int32
    var stop_fn: def(_Stream) thin abi(.c)
    var invalidate_fn: def(_Stream) thin abi(.c)
    var stream_release_fn: def(_Stream) thin abi(.c)
    var cf_release_fn: def(_CFRef) thin abi(.c)

    @staticmethod
    def create(
        mut arena: ArenaAllocator,
        path_ptr: MutPointer[UInt8, MutUntrackedOrigin],
    ) raises HalError -> _MacBackend:
        var lib = open_library(
            "fs_watcher",
            "/System/Library/Frameworks/CoreServices.framework/CoreServices",
        )
        var state = arena.allocate(size_of[_MacState](), 64).unsafe_bitcast[_MacState]()
        var blob = arena.allocate(_MAC_BLOB, 64)
        var descs = arena.allocate(
            _MAC_DESCS * size_of[_MacDesc](), 64
        ).unsafe_bitcast[_MacDesc]()
        state.unsafe_store(0, _MacState(blob, _MAC_BLOB, 0, descs, _MAC_DESCS, 0, False))

        var cfstr_create = resolve_symbol[
            def(Optional[ImmOpaquePointer[ImmUnsafeUntrackedOrigin]],
                Pointer[c_char, MutAnyOrigin], c_uint) thin abi(.c) -> Optional[_CFRef]
        ](lib, "CFStringCreateWithCString", "fs_watcher")
        var cfarray_create = resolve_symbol[
            def(Optional[ImmOpaquePointer[ImmUnsafeUntrackedOrigin]],
                Pointer[_CFRef, MutAnyOrigin], c_long,
                ImmOpaquePointer[ImmAnyOrigin]) thin abi(.c) -> Optional[_CFRef]
        ](lib, "CFArrayCreate", "fs_watcher")
        var stream_create = resolve_symbol[
            def(Optional[ImmOpaquePointer[ImmUnsafeUntrackedOrigin]], _FSECallback,
                _Ctx, _CFRef, UInt64, c_double, UInt32) thin abi(.c) -> Optional[_Stream]
        ](lib, "FSEventStreamCreate", "fs_watcher")
        var get_loop = resolve_symbol[
            def() thin abi(.c) -> Optional[MutOpaquePointer[MutUnsafeUntrackedOrigin]]
        ](lib, "CFRunLoopGetCurrent", "fs_watcher")
        var schedule = resolve_symbol[
            def(_Stream, MutOpaquePointer[MutUnsafeUntrackedOrigin], _CFRef) thin abi(.c)
        ](lib, "FSEventStreamScheduleWithRunLoop", "fs_watcher")
        var start = resolve_symbol[def(_Stream) thin abi(.c) -> UInt8](
            lib, "FSEventStreamStart", "fs_watcher")
        var run_in_mode = resolve_symbol[
            def(_CFRef, c_double, Bool) thin abi(.c) -> Int32
        ](lib, "CFRunLoopRunInMode", "fs_watcher")
        var stop_fn = resolve_symbol[def(_Stream) thin abi(.c)](
            lib, "FSEventStreamStop", "fs_watcher")
        var invalidate_fn = resolve_symbol[def(_Stream) thin abi(.c)](
            lib, "FSEventStreamInvalidate", "fs_watcher")
        var stream_release_fn = resolve_symbol[def(_Stream) thin abi(.c)](
            lib, "FSEventStreamRelease", "fs_watcher")
        var cf_release_fn = resolve_symbol[def(_CFRef) thin abi(.c)](
            lib, "CFRelease", "fs_watcher")

        var cb_opt = lib.get_symbol[UInt8]("kCFTypeArrayCallBacks")
        guard cb_opt else:
            raise HalError(kind=HalErrorKind.plugin_load_failed,
                           detail="kCFTypeArrayCallBacks no encontrado", device=-1)
        var mode_opt = lib.get_symbol[_CFRef]("kCFRunLoopDefaultMode")
        guard mode_opt else:
            raise HalError(kind=HalErrorKind.plugin_load_failed,
                           detail="kCFRunLoopDefaultMode no encontrado", device=-1)
        var mode = mode_opt.value()[]

        var cf_path_opt = cfstr_create(
            None, path_ptr.unsafe_bitcast[c_char](), c_uint(_CF_ENCODING_UTF8))
        guard cf_path_opt else:
            raise HalError(kind=HalErrorKind.device_fault,
                           detail="CFStringCreateWithCString falló", device=-1)
        var cf_path = cf_path_opt.value()
        var vals = Array[_CFRef, 1]()
        vals[0] = cf_path
        var cf_paths_opt = cfarray_create(
            None, vals.unsafe_ptr(), c_long(1),
            cb_opt.value().unsafe_bitcast[NoneType]())
        guard cf_paths_opt else:
            cf_release_fn(cf_path)
            raise HalError(kind=HalErrorKind.device_fault,
                           detail="CFArrayCreate falló", device=-1)
        var cf_paths = cf_paths_opt.value()

        var ctx = state.unsafe_bitcast[NoneType]().unsafe_origin_cast[MutUnsafeUntrackedOrigin]()
        var stream_opt = stream_create(
            None, _mac_callback, ctx, cf_paths,
            UInt64(_FSE_SINCE_NOW), c_double(0.0), UInt32(_FSE_CREATE_FLAGS))
        guard stream_opt else:
            cf_release_fn(cf_paths)
            cf_release_fn(cf_path)
            raise HalError(kind=HalErrorKind.device_fault,
                           detail="FSEventStreamCreate falló", device=-1)
        var stream = stream_opt.value()
        var loop_opt = get_loop()
        guard loop_opt else:
            stream_release_fn(stream)
            cf_release_fn(cf_paths)
            cf_release_fn(cf_path)
            raise HalError(kind=HalErrorKind.device_fault,
                           detail="CFRunLoopGetCurrent falló", device=-1)
        schedule(stream, loop_opt.value(), mode)
        if start(stream) == 0:
            invalidate_fn(stream)
            stream_release_fn(stream)
            cf_release_fn(cf_paths)
            cf_release_fn(cf_path)
            raise HalError(kind=HalErrorKind.device_fault,
                           detail="FSEventStreamStart falló", device=-1)

        return _MacBackend(
            lib^, stream, cf_paths, cf_path, mode, state,
            run_in_mode, stop_fn, invalidate_fn, stream_release_fn, cf_release_fn,
        )

    def __deinit__(deinit self):
        self.stop_fn(self.stream)
        self.invalidate_fn(self.stream)
        self.stream_release_fn(self.stream)
        self.cf_release_fn(self.cf_paths)
        self.cf_release_fn(self.cf_path)


# ---------------------------------------------------------------------------
# Watcher nativo
# ---------------------------------------------------------------------------
struct NativeFsWatcher(Movable):
    var _fd: c_int
    var _wd: c_int
    var _degraded: Bool
    var _buf: MutPointer[UInt8, MutUntrackedOrigin]
    var _path_ptr: MutPointer[UInt8, MutUntrackedOrigin]
    var _pend_cookie: MutPointer[UInt32, MutUntrackedOrigin]
    var _pend_len: MutPointer[Int32, MutUntrackedOrigin]
    var _pend_name: MutPointer[UInt8, MutUntrackedOrigin]
    var _pend_rr: Int
    var _stage: MutPointer[UInt8, MutUntrackedOrigin]
    var _stage_used: Int
    var _mac: Optional[_MacBackend]

    def __init__(
        out self, mut arena: ArenaAllocator, var path: String
    ) raises HalError:
        var scratch = arena.allocate(64, 64)
        self._fd = c_int(-1)
        self._wd = c_int(-1)
        self._degraded = False
        self._buf = scratch
        self._path_ptr = scratch
        self._pend_cookie = scratch.unsafe_bitcast[UInt32]()
        self._pend_len = scratch.unsafe_bitcast[Int32]()
        self._pend_name = scratch
        self._pend_rr = 0
        self._stage = scratch
        self._stage_used = 0
        self._mac = None

        # Ruta NUL-terminada en arena (compartida; rearme sin malloc).
        var cs = path.as_c_string_span()
        var pb = cs.as_bytes()
        var pn = len(pb)
        var pp = arena.allocate(pn + 1, 64)
        _copy_bytes(pp, pb.unsafe_ptr().unsafe_bitcast[UInt8](), pn)
        pp.unsafe_store(pn, UInt8(0))
        self._path_ptr = pp

        comptime if _IS_LINUX:
            var fd = external_call["inotify_init1", c_int](
                c_int(_IN_NONBLOCK | _IN_CLOEXEC))
            guard fd >= 0 else:
                raise HalError(kind=HalErrorKind.device_fault,
                               detail="inotify_init1 falló", device=-1)
            var wd = external_call["inotify_add_watch", c_int](
                fd, pp, c_uint(_WATCH_MASK))
            guard wd >= 0 else:
                _ = external_call["close", c_int](fd)
                raise HalError(kind=HalErrorKind.invalid_argument,
                               detail="inotify_add_watch falló", device=-1)
            self._fd = fd
            self._wd = wd
            self._buf = arena.allocate(KERNEL_CHUNK, 64)
            self._pend_cookie = arena.allocate(_PENDING * 4, 64).unsafe_bitcast[UInt32]()
            self._pend_len = arena.allocate(_PENDING * 4, 64).unsafe_bitcast[Int32]()
            self._pend_name = arena.allocate(_PENDING * _NAME_MAX, 64)
            self._stage = arena.allocate(_STAGE * _NAME_MAX, 64)
            for i in range(_PENDING):
                self._pend_len.unsafe_store(i, Int32(-1))
        elif _IS_MACOS:
            self._mac = _MacBackend.create(arena, pp)
        else:
            raise HalError(kind=HalErrorKind.not_supported,
                           detail="SO no soportado", device=-1)

    def __deinit__(deinit self):
        comptime if _IS_LINUX:
            if self._fd >= 0:
                _ = external_call["close", c_int](self._fd)

    @inline(.always)
    def fd(self) -> Int32:
        """Descriptor inotify (Linux) para registro externo en el Reactor."""
        return Int32(self._fd)

    @inline(.always)
    def is_healthy(self) -> Bool:
        return not self._degraded

    # -- Tabla de pendientes (Linux) -------------------------------------
    def _pending_find(self, cookie: UInt32) -> Int:
        for i in range(_PENDING):
            if self._pend_len.unsafe_load(i) >= 0 \
               and self._pend_cookie.unsafe_load(i) == cookie:
                return i
        return -1

    def _stage_copy(
        mut self, src: MutPointer[UInt8, _], n: Int
    ) -> Optional[Span[UInt8, MutAnyOrigin]]:
        if self._stage_used + n > _STAGE * _NAME_MAX:
            return None
        var dst = self._stage.unsafe_offset(self._stage_used)
        _copy_bytes(dst, src, n)
        self._stage_used += n
        return _span_of(dst, n)

    def _stash_pending(
        mut self, cookie: UInt32, src: MutPointer[UInt8, _], n: Int,
        mut out: MutSpan[MaybeUninit[FsEvent], _], count: Int, cap: Int,
    ) -> Int:
        """Inserta un MOVED_FROM; emite deleted del desalojado (copia previa)."""
        for i in range(_PENDING):
            if self._pend_len.unsafe_load(i) < 0:
                self._pend_cookie.unsafe_store(i, cookie)
                self._pend_len.unsafe_store(i, Int32(n))
                _copy_bytes(self._pend_name.unsafe_offset(i * _NAME_MAX), src, n)
                return count
        var slot = self._pend_rr
        self._pend_rr = (self._pend_rr + 1) % _PENDING
        if count < cap:
            if case .some(s) = self._stage_copy(
                self._pend_name.unsafe_offset(slot * _NAME_MAX),
                Int(self._pend_len.unsafe_load(slot)),
            ):
                out.unsafe_get(count).write(.deleted(s)); count += 1
            else:
                out.unsafe_get(count).write(.overflow()); count += 1
        self._pend_cookie.unsafe_store(slot, cookie)
        self._pend_len.unsafe_store(slot, Int32(n))
        _copy_bytes(self._pend_name.unsafe_offset(slot * _NAME_MAX), src, n)
        return count

    def _flush_pending(
        mut self, mut out: MutSpan[MaybeUninit[FsEvent], _], count: Int, cap: Int
    ) -> Int:
        for i in range(_PENDING):
            var L = Int(self._pend_len.unsafe_load(i))
            if L >= 0 and count < cap:
                if case .some(s) = self._stage_copy(
                    self._pend_name.unsafe_offset(i * _NAME_MAX), L):
                    out.unsafe_get(count).write(.deleted(s)); count += 1
                self._pend_len.unsafe_store(i, Int32(-1))
        return count

    # -- Lectura Linux con resiliencia -----------------------------------
    def _read_events(mut self) raises HalError -> Int:
        var retries = 0
        while True:
            var n = Int(external_call["read", c_ssize_t](
                self._fd, self._buf, c_size_t(KERNEL_CHUNK)))
            if n > 0:
                return n
            var e = get_errno()
            if e == _EAGAIN_LINUX:
                return 0
            if e == _EINTR and retries < 4:
                retries += 1
                continue
            raise HalError(kind=HalErrorKind.device_fault,
                           detail="read inotify falló", device=-1)

    def _try_rearm(mut self):
        var wd = external_call["inotify_add_watch", c_int](
            self._fd, self._path_ptr, c_uint(_WATCH_MASK))
        if wd >= 0:
            self._wd = wd
            self._degraded = False
        else:
            self._degraded = True

    # -- API pública ------------------------------------------------------
    def poll(
        mut self,
        mut out: MutSpan[MaybeUninit[FsEvent], _],
        mut tel: Telemetry,
    ) raises HalError -> Int:
        """Drena eventos pendientes (no bloqueante). Devuelve el nº escrito."""
        var t0 = begin_cycles()
        var cap = len(out)
        var count = 0
        var bytes = 0
        comptime if _IS_LINUX:
            var r = self._poll_linux(out, cap)
            count = r[0]; bytes = r[1]
        elif _IS_MACOS:
            var r = self._poll_macos(out, cap, c_double(0.0))
            count = r[0]; bytes = r[1]
        tel.record(OpId.generic, _TIER, _BACKEND, bytes, elapsed_cycles(t0), False)
        return count

    def poll_wait(
        mut self,
        mut out: MutSpan[MaybeUninit[FsEvent], _],
        mut tel: Telemetry,
        mut reactor: Reactor,
        timeout_ns: UInt64,
    ) raises HalError -> Int:
        """Espera hasta timeout_ns (vía Reactor/CFRunLoop) y drena. Acotado."""
        comptime if _IS_LINUX:
            if self._degraded:
                self._try_rearm()
            if timeout_ns > 0 and self._fd >= 0:
                _ = reactor.poll_fd(Int32(self._fd), UInt32(1), timeout_ns)
            return self.poll(out, tel)
        elif _IS_MACOS:
            _ = reactor
            var t0 = begin_cycles()
            var cap = len(out)
            var r = self._poll_macos(
                out, cap, c_double(Float64(timeout_ns) / 1e9))
            tel.record(OpId.generic, _TIER, _BACKEND, r[1], elapsed_cycles(t0), False)
            return r[0]
        else:
            return 0

    # -- Implementación Linux --------------------------------------------
    def _poll_linux(
        mut self, mut out: MutSpan[MaybeUninit[FsEvent], _], cap: Int
    ) raises HalError -> (Int, Int):
        self._stage_used = 0
        if self._degraded:
            self._try_rearm()
        var n = self._read_events()
        if n <= 0:
            return (0, 0)
        var count = 0
        var pos = 0
        var last_valid = False
        var last_cookie: UInt32 = 0
        var last_ptr = self._buf
        var last_len = 0
        while pos + 16 <= n and count < cap:
            var hdr = self._buf.unsafe_offset(pos)
            var mask = hdr.unsafe_offset(4).unsafe_bitcast[UInt32]().unsafe_load(0)
            var cookie = hdr.unsafe_offset(8).unsafe_bitcast[UInt32]().unsafe_load(0)
            var padded = Int(hdr.unsafe_offset(12).unsafe_bitcast[UInt32]().unsafe_load(0))
            guard 16 + padded <= n - pos else:
                break  # cola corrupta/truncada: resiliencia
            if (mask & _IN_Q_OVERFLOW) != 0:
                count = self._flush_pending(out, count, cap)
                if last_valid and count < cap:
                    if case .some(s) = self._stage_copy(last_ptr, last_len):
                        out.unsafe_get(count).write(.deleted(s)); count += 1
                    last_valid = False
                if count < cap:
                    out.unsafe_get(count).write(.overflow()); count += 1
            elif (mask & (_IN_IGNORED | _IN_UNMOUNT | _IN_DELETE_SELF | _IN_MOVE_SELF)) != 0:
                self._wd = c_int(-1)
                self._try_rearm()
                if count < cap:
                    out.unsafe_get(count).write(.overflow()); count += 1
            elif padded > 0:
                var name_ptr = hdr.unsafe_offset(16)
                var L = _scan_nul(name_ptr, padded)
                var view = _span_of(name_ptr, L)
                if (mask & _IN_MOVED_FROM) != 0:
                    if last_valid:
                        count = self._stash_pending(
                            last_cookie, last_ptr, last_len, out, count, cap)
                    last_valid = True
                    last_cookie = cookie
                    last_ptr = name_ptr
                    last_len = L
                elif (mask & _IN_MOVED_TO) != 0:
                    if last_valid and cookie == last_cookie:
                        out.unsafe_get(count).write(
                            .renamed(_span_of(last_ptr, last_len), view)); count += 1
                        last_valid = False
                    else:
                        var slot = self._pending_find(cookie)
                        if slot >= 0:
                            if case .some(s) = self._stage_copy(
                                self._pend_name.unsafe_offset(slot * _NAME_MAX),
                                Int(self._pend_len.unsafe_load(slot)),
                            ):
                                out.unsafe_get(count).write(.renamed(s, view)); count += 1
                                self._pend_len.unsafe_store(slot, Int32(-1))
                            elif count < cap:
                                out.unsafe_get(count).write(.overflow()); count += 1
                        elif count < cap:
                            out.unsafe_get(count).write(.created(view)); count += 1
                elif (mask & _IN_CREATE) != 0:
                    out.unsafe_get(count).write(.created(view)); count += 1
                elif (mask & _IN_MODIFY) != 0:
                    out.unsafe_get(count).write(.modified(view)); count += 1
                elif (mask & _IN_DELETE) != 0:
                    out.unsafe_get(count).write(.deleted(view)); count += 1
            pos += 16 + padded
        if last_valid:
            count = self._stash_pending(
                last_cookie, last_ptr, last_len, out, count, cap)
        return (count, n)

    # -- Implementación macOS --------------------------------------------
    def _poll_macos(
        mut self, mut out: MutSpan[MaybeUninit[FsEvent], _], cap: Int,
        timeout: c_double,
    ) raises HalError -> (Int, Int):
        guard self._mac else:
            return (0, 0)
        _ = self._mac.value().run_in_mode(self._mac.value().mode, timeout, True)
        var st = self._mac.value().state
        var count = 0
        var bytes = st[].blob_used
        var prev_pending = False
        var prev_span: Span[UInt8, MutAnyOrigin] = Span()
        for i in range(st[].desc_count):
            if count >= cap:
                st[].overflow = True
                break
            var d = st[].descs.unsafe_load(i)
            var view = _span_of(st[].blob.unsafe_offset(Int(d.off)), Int(d.len))
            var f = d.flags
            if (f & UInt32(_FSE_MUST_SCAN | _FSE_USER_DROPPED
                           | _FSE_KERNEL_DROPPED | _FSE_ROOT_CHANGED)) != 0:
                out.unsafe_get(count).write(.overflow()); count += 1
                prev_pending = False
                continue
            if (f & UInt32(_FSE_HISTORY_DONE)) != 0:
                continue
            if (f & UInt32(_FSE_ITEM_RENAMED)) != 0:
                if prev_pending:
                    out.unsafe_get(count).write(.renamed(prev_span, view)); count += 1
                    prev_pending = False
                else:
                    prev_span = view
                    prev_pending = True
                continue
            if prev_pending:
                out.unsafe_get(count).write(.modified(prev_span)); count += 1
                prev_pending = False
            if (f & UInt32(_FSE_ITEM_CREATED)) != 0:
                out.unsafe_get(count).write(.created(view)); count += 1
            elif (f & UInt32(_FSE_ITEM_REMOVED)) != 0:
                out.unsafe_get(count).write(.deleted(view)); count += 1
            elif (f & UInt32(_FSE_ITEM_MODIFIED | _FSE_ITEM_INODE_META
                             | _FSE_ITEM_OWNER | _FSE_ITEM_XATTR)) != 0:
                out.unsafe_get(count).write(.modified(view)); count += 1
        if prev_pending and count < cap:
            out.unsafe_get(count).write(.modified(prev_span)); count += 1
        if st[].overflow and count < cap:
            out.unsafe_get(count).write(.overflow()); count += 1
            st[].overflow = False
        st[].blob_used = 0
        st[].desc_count = 0
        return (count, bytes)