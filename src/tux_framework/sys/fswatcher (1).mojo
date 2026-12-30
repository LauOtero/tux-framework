"""Vigilancia de un directorio (no recursiva) para Linux y macOS.

- **Linux:** `inotify` no bloqueante + `poll(2)` (sin spin ni hilos).
- **macOS:** FSEvents sobre el `CFRunLoop` del hilo creador.

Una única reserva en `ArenaAllocator` al construir; `poll` no asigna memoria.

El tamaño del búfer se elige **al construir** según la memoria disponible
(`MemAvailable` y límites cgroup v1/v2 en Linux, `hw.memsize` en macOS):

| disponible   | Linux `buf_bytes` | macOS nombres / eventos |
|--------------|-------------------|-------------------------|
| < 64 MiB     | 1 KiB             | 2 KiB / 64              |
| < 512 MiB    | 4 KiB             | 8 KiB / 256             |
| resto        | 16 KiB            | 32 KiB / 1024           |
| desconocida  | 4 KiB             | 8 KiB / 256             |

Por encima de 16 KiB no se midió ganancia en Linux. No se redimensiona en
caliente. `buf_bytes` (512..32768) fija el tamaño a mano.

`close_write` (Linux): `modified` solo al cerrar un fichero abierto para
escritura, en lugar de en cada `write`; evita despertares.
Los eventos son POD de 8 B y los nombres se leen con `name()`/`old_name()`.
**Contrato:** un `FsEvent` y sus vistas solo son válidos hasta el siguiente
`poll`. El origen de la vista mantiene vivo al watcher, pero el compilador no
impide llamar a `poll` con ella en la mano: copiar a `String` para conservarla.

No es tiempo real duro: la latencia la fija el kernel. El coste en usuario de
cada `poll` está acotado (una lectura del kernel y como máximo `N` eventos).
"""

from std.bit import count_trailing_zeros
from std.ffi import (
    ErrNo,
    OwnedDLHandle,
    c_int,
    c_size_t,
    external_call,
    get_errno,
)
from std.memory import MutPointer, pack_bits, unsafe_memcpy
from std.origin import MutUntrackedOrigin
from std.os.path import realpath
from std.sys.info import CompilationTarget, size_of
from std.time import perf_counter_ns

from contracts.domain import BackendId
from contracts.errors import HalError, HalErrorKind
from memory.arena import ArenaAllocator
from tux_framework.core.telemetry import Telemetry, begin_cycles, elapsed_cycles
from tux_framework.dispatch.table import OpId, Tier
from tux_framework.sys.dynlib import resolve_symbol
from tux_framework.sys.fs import read_text_or_empty
from tux_framework.sys.hwcaps import sysctl_int64
from tux_framework.sys.topology import parse_uint_dec

comptime FS_EVENT_SLOTS = 256
"""Capacidad recomendada del array de salida."""

comptime _CARRY_BYTES = 256  # NAME_MAX + 1
# macOS: [nombres cap B][_MacState 128 B][cap/32 FsEvent]
comptime _MAC_STATE_BYTES = 128
comptime _MIN_BUF = 512
comptime _MAX_BUF = 32768  # los desplazamientos de FsEvent son UInt16
comptime _MOVE_GRACE_NS = 1_000_000

# inotify (valores asm-generic, comunes a x86_64/ARM64/RISC-V/LoongArch)
comptime _IN_MODIFY: UInt32 = 0x2
comptime _IN_CLOSE_WRITE: UInt32 = 0x8
comptime _IN_MOVED_FROM: UInt32 = 0x40
comptime _IN_MOVED_TO: UInt32 = 0x80
comptime _IN_CREATE: UInt32 = 0x100
comptime _IN_DELETE: UInt32 = 0x200
comptime _IN_MOVE_SELF: UInt32 = 0x800
comptime _IN_Q_OVERFLOW: UInt32 = 0x4000
comptime _IN_IGNORED: UInt32 = 0x8000
comptime _IN_ONLYDIR: UInt32 = 0x01000000
comptime _IN_EXCL_UNLINK: UInt32 = 0x04000000
comptime _IN_ISDIR: UInt32 = 0x40000000
comptime _BASE_MASK: UInt32 = (
    _IN_MOVED_FROM
    | _IN_MOVED_TO
    | _IN_CREATE
    | _IN_DELETE
    | _IN_MOVE_SELF
    | _IN_ONLYDIR
    | _IN_EXCL_UNLINK
)

comptime _BytePtr = MutPointer[UInt8, MutUntrackedOrigin]


enum FsEventKind(Equatable, ImplicitlyCopyable, Writable):
    """Tipo de cambio observado."""

    case none
    case created
    case modified
    case deleted
    case renamed
    case overflow
    """Se perdieron eventos: el consumidor debe reescanear el directorio."""
    case watch_lost
    """El directorio vigilado se movió o desapareció: recrear el watcher."""


struct FsEvent(ImplicitlyCopyable, Movable):
    """Evento POD de 8 B; los campos `_` sitúan los nombres en la arena."""

    var kind: FsEventKind
    var is_dir: Bool
    var _len: UInt8
    var _old_len: UInt8
    var _off: UInt16
    var _old_off: UInt16

    @inline(.always)
    def __init__(
        out self,
        kind: FsEventKind = .none,
        is_dir: Bool = False,
        off: Int = 0,
        length: Int = 0,
        old_off: Int = 0,
        old_len: Int = 0,
    ):
        self.kind = kind
        self.is_dir = is_dir
        self._len = UInt8(length)
        self._old_len = UInt8(old_len)
        self._off = UInt16(off)
        self._old_off = UInt16(old_off)


def parse_meminfo_available_bytes(text: String) -> UInt64:
    """`MemAvailable` de `/proc/meminfo` en bytes; 0 si no figura."""
    for line in text.split("\n"):
        if line.startswith("MemAvailable:"):
            var parts = line.split()
            if len(parts) > 1:
                return parse_uint_dec(String(parts[1])) * 1024
    return 0


def _level_headroom(
    dir: String, limit_file: String, usage_file: String, cache_key: String
) -> UInt64:
    """Margen de un nivel de cgroup, más 1; 0 = sin límite."""
    var limit = parse_uint_dec(read_text_or_empty(dir + limit_file))
    if limit == 0:  # "max" o fichero ausente
        return 0
    var used = parse_uint_dec(read_text_or_empty(dir + usage_file))
    # La caché de páginas inactiva es recuperable: no cuenta como uso.
    for line in read_text_or_empty(dir + "/memory.stat").split("\n"):
        if line.startswith(cache_key):
            var cache = parse_uint_dec(String(line.removeprefix(cache_key)))
            used -= min(cache, used)
    return limit - min(used, limit) + 1


def _cgroup_headroom() -> UInt64:
    """Menor margen de memoria en cgroup v1/v2 (propio y ancestros); 0 = sin límite.
    """
    var best: UInt64 = 0
    for line in read_text_or_empty("/proc/self/cgroup").split("\n"):
        var fields = line.split(":")  # id:controladores:ruta
        if len(fields) < 3:
            continue
        var v2 = fields[1].byte_length() == 0
        if not v2 and String(fields[1]) != "memory":
            continue
        var dir = String("/sys/fs/cgroup" if v2 else "/sys/fs/cgroup/memory")
        var parts = fields[2].split("/")
        for i in range(len(parts)):
            if i > 0:
                if parts[i].byte_length() == 0:
                    continue
                dir += "/" + String(parts[i])
            var room = _level_headroom(
                dir,
                "/memory.max" if v2 else "/memory.limit_in_bytes",
                "/memory.current" if v2 else "/memory.usage_in_bytes",
                "inactive_file " if v2 else "total_inactive_file ",
            )
            if room != 0:
                best = room if best == 0 else min(best, room)
    return best


def available_memory_bytes() -> UInt64:
    """Memoria utilizable por el proceso; 0 si no se puede determinar."""
    comptime if CompilationTarget.is_linux():
        var avail = parse_meminfo_available_bytes(
            read_text_or_empty("/proc/meminfo")
        )
        var room = _cgroup_headroom()
        if room != 0 and (avail == 0 or room < avail):
            return room
        return avail
    elif CompilationTarget.is_macos():
        return UInt64(max(sysctl_int64("hw.memsize"), 0))
    else:
        return 0


def select_buffer_bytes(available: UInt64) -> Int:
    """Tamaño de búfer Linux para `available` bytes (0 = desconocida)."""
    if available == 0:
        return 4096
    if available < 64 << 20:
        return 1024
    if available < 512 << 20:
        return 4096
    return 16384


@inline(.always)
def _name_len(p: _BytePtr, padded: Int) -> Int:
    """Longitud hasta el NUL. inotify rellena el nombre a múltiplos de 16 B."""
    var i = 0
    while i + 16 <= padded:
        var zeros = pack_bits(p.unsafe_offset(i).unsafe_load[width=16]().eq(0))
        if zeros != 0:
            return i + Int(count_trailing_zeros(zeros))
        i += 16
    while i < padded and p.unsafe_offset(i)[] != 0:
        i += 1
    return i


# --- macOS -------------------------------------------------------------------

comptime _CF_UTF8: UInt32 = 0x08000100
comptime _FSE_SINCE_NOW: UInt64 = 0xFFFFFFFFFFFFFFFF
comptime _FSE_CREATE_FLAGS: UInt32 = 0x02 | 0x04 | 0x10  # NoDefer|WatchRoot|Files
comptime _FSE_DROPPED: UInt32 = 0x01 | 0x02 | 0x04
comptime _FSE_ROOT_CHANGED: UInt32 = 0x20
comptime _FSE_CREATED: UInt32 = 0x100
comptime _FSE_REMOVED: UInt32 = 0x200
comptime _FSE_RENAMED: UInt32 = 0x800
comptime _FSE_MODIFIED: UInt32 = 0x1000
comptime _FSE_IS_DIR: UInt32 = 0x20000

comptime _FseCallback = def(Int, Int, Int, Int, Int, Int) thin abi(
    "C"
) -> NoneType
comptime _RunFn = def(Int, Float64, UInt8) thin abi("C") -> Int32
comptime _StreamFn = def(Int) thin abi("C") -> NoneType


struct _MacState:
    """Cabecera compartida con el callback (mismo hilo), dentro de la arena."""

    var base: Int
    var root_len: Int
    var names_cap: Int
    var slots: Int
    var count: Int
    var used: Int
    var overflow: Bool
    var lost: Bool
    var stream: Int
    var mode: Int
    var thread: Int


def _fsevents_cb(
    stream: Int, info: Int, n: Int, paths: Int, flags: Int, ids: Int
) abi("C"):
    """Copia el lote a la arena: los punteros de FSEvents mueren al retornar."""
    var st = MutPointer[_MacState, MutUntrackedOrigin](unsafe_from_address=info)
    var base = _BytePtr(unsafe_from_address=st[].base)
    var path_v = MutPointer[Int, MutUntrackedOrigin](unsafe_from_address=paths)
    var flag_v = MutPointer[UInt32, MutUntrackedOrigin](
        unsafe_from_address=flags
    )
    var stage = base.unsafe_offset(
        st[].names_cap + _MAC_STATE_BYTES
    ).unsafe_bitcast[FsEvent]()
    for i in range(n):
        var f = flag_v.unsafe_load(i)
        if f & _FSE_DROPPED != 0:
            st[].overflow = True
            continue
        if f & _FSE_ROOT_CHANGED != 0:
            st[].lost = True
            continue
        var path = _BytePtr(unsafe_from_address=path_v.unsafe_load(i))
        var total = Int(external_call["strlen", c_size_t](path))
        var skip = st[].root_len + 1
        if total <= skip:
            continue
        var rel = path.unsafe_offset(skip)
        var length = total - skip
        # Solo hijos directos, para igualar la semántica de inotify.
        if external_call["memchr", Int](rel, c_int(47), c_size_t(length)) != 0:
            continue
        # FSEvents fusiona flags: el estado real del disco desempata.
        var present = external_call["access", c_int](path, c_int(0)) == 0
        var kind = FsEventKind.none
        if not present:
            if f & (_FSE_REMOVED | _FSE_RENAMED) != 0:
                kind = FsEventKind.deleted
        elif f & (_FSE_CREATED | _FSE_RENAMED) != 0:
            kind = FsEventKind.created
        elif f & _FSE_MODIFIED != 0:
            kind = FsEventKind.modified
        if kind == FsEventKind.none:
            continue
        if (
            st[].count >= st[].slots
            or length > _CARRY_BYTES - 1
            or st[].used + length > st[].names_cap
        ):
            st[].overflow = True
            continue
        unsafe_memcpy(dest=base.unsafe_offset(st[].used), src=rel, count=length)
        stage.unsafe_offset(st[].count)[] = FsEvent(
            kind, f & _FSE_IS_DIR != 0, st[].used, length
        )
        st[].used += length
        st[].count += 1


# --- Watcher -----------------------------------------------------------------


struct NativeFsWatcher[close_write: Bool = False](Movable):
    """Watcher de un directorio. Propietario de su arena y de sus handles."""

    comptime _modify = _IN_CLOSE_WRITE if Self.close_write else _IN_MODIFY

    var _arena: ArenaAllocator
    var _buf: _BytePtr
    var _cap: Int
    var _footprint: Int
    var _fd: c_int
    var _pos: Int
    var _end: Int
    var _cookie: UInt32
    var _pend_off: Int
    var _pend_len: Int
    var _pend_dir: Bool
    var _lost: Bool
    # Solo macOS
    var _dl: Optional[OwnedDLHandle]
    var _run: Optional[_RunFn]

    def __init__(out self, path: String, buf_bytes: Int = 0) raises HalError:
        """Vigila `path` (directorio existente). `buf_bytes=0`: automático."""
        var cap = buf_bytes
        if cap == 0:
            cap = select_buffer_bytes(available_memory_bytes())
            comptime if CompilationTarget.is_macos():
                cap *= 2
        elif cap < _MIN_BUF or cap > _MAX_BUF:
            raise HalError(
                kind=HalErrorKind.invalid_argument,
                detail="fswatcher: buf_bytes fuera de 512..32768",
                device=-1,
            )
        cap = (cap + 63) & ~63
        var total = cap + _CARRY_BYTES
        comptime if CompilationTarget.is_macos():
            total = cap + _MAC_STATE_BYTES + (cap // 32) * size_of[FsEvent]()
        self._cap = cap
        self._footprint = total
        self._arena = ArenaAllocator(total)
        self._buf = self._arena.allocate(total, 64)
        self._fd = -1
        self._pos = 0
        self._end = 0
        self._cookie = 0
        self._pend_off = 0
        self._pend_len = 0
        self._pend_dir = False
        self._lost = False
        self._dl = None
        self._run = None
        comptime if CompilationTarget.is_macos():
            self._state()[].stream = 0

        comptime if CompilationTarget.is_linux():
            # IN_NONBLOCK | IN_CLOEXEC
            var fd = external_call["inotify_init1", c_int](
                c_int(0o4000 | 0o2000000)
            )
            if fd < 0:
                raise _os_error(HalErrorKind.device_fault, "inotify_init1")
            var cpath = path.copy()
            var wd = external_call["inotify_add_watch", c_int](
                fd, cpath.as_c_string_span(), _BASE_MASK | Self._modify
            )
            if wd < 0:
                var err = _os_error(
                    HalErrorKind.invalid_argument, "inotify_add_watch " + path
                )
                _ = external_call["close", c_int](fd)
                raise err^
            self._fd = fd
        elif CompilationTarget.is_macos():
            self._open_macos(path)
        else:
            raise HalError(
                kind=HalErrorKind.not_supported,
                detail="fswatcher: solo Linux y macOS",
                device=-1,
            )

    def __deinit__(deinit self):
        comptime if CompilationTarget.is_linux():
            if self._fd >= 0:
                _ = external_call["close", c_int](self._fd)
        elif CompilationTarget.is_macos():
            var stream = self._state()[].stream
            if stream != 0 and self._dl:
                try:
                    ref lib = self._dl.value()
                    resolve_symbol[_StreamFn](lib, "FSEventStreamStop")(stream)
                    resolve_symbol[_StreamFn](lib, "FSEventStreamInvalidate")(
                        stream
                    )
                    resolve_symbol[_StreamFn](lib, "FSEventStreamRelease")(
                        stream
                    )
                except:
                    pass

    @inline(.always)
    def _state(self) -> MutPointer[_MacState, MutUntrackedOrigin]:
        return self._buf.unsafe_offset(self._cap).unsafe_bitcast[_MacState]()

    def fileno(self) -> Int32:
        """Descriptor inotify para integrarlo en un reactor propio (-1 en macOS).
        """
        return Int32(self._fd)

    def buffer_bytes(self) -> Int:
        """Tamaño de búfer elegido (nombres, en macOS)."""
        return self._cap

    def memory_bytes(self) -> Int:
        """Bytes reservados en la arena."""
        return self._footprint

    def name(self, ev: FsEvent) -> Span[UInt8, origin_of(self)]:
        """Nombre (bytes, sin ruta) del objeto afectado; el nuevo si es rename.
        """
        return self._view(Int(ev._off), Int(ev._len))

    def old_name(self, ev: FsEvent) -> Span[UInt8, origin_of(self)]:
        """Nombre anterior; vacío salvo en `renamed`."""
        return self._view(Int(ev._old_off), Int(ev._old_len))

    @inline(.always)
    def _view(self, off: Int, length: Int) -> Span[UInt8, origin_of(self)]:
        return Span[UInt8, origin_of(self)](
            unsafe_ptr=self._buf.unsafe_offset(off)
            .as_imm()
            .unsafe_origin_cast[origin_of(self)](),
            length=length,
        )

    def poll[
        N: Int
    ](
        mut self,
        mut out_events: Array[FsEvent, N],
        mut tel: Telemetry,
        timeout_ns: Int = 0,
    ) raises HalError -> Int:
        """Escribe hasta `N` eventos y devuelve cuántos.

        `timeout_ns=0` no espera (salvo 1 ms de gracia en Linux para emparejar
        un rename a medias). Los eventos que no caben quedan pendientes
        para la siguiente llamada; no se descartan.
        """
        comptime assert N > 0, "out_events necesita al menos una ranura"
        var t0 = begin_cycles()
        var count = 0
        var bytes = 0
        comptime if CompilationTarget.is_linux():
            count = self._poll_linux(out_events, bytes, timeout_ns)
        elif CompilationTarget.is_macos():
            count = self._poll_macos(out_events, timeout_ns)
        if count > 0:
            tel.record(
                OpId.generic,
                Tier.cpu_simd,
                BackendId.cpu_simd,
                bytes,
                elapsed_cycles(t0),
                False,
            )
        return count

    # --- Linux ---------------------------------------------------------------

    def _fill(mut self, wait_ns: Int) raises HalError -> Bool:
        """Lee un lote nuevo; salva antes el nombre de un rename a medias."""
        if self._cookie != 0 and self._pend_off != self._cap:
            unsafe_memcpy(
                dest=self._buf.unsafe_offset(self._cap),
                src=self._buf.unsafe_offset(self._pend_off),
                count=self._pend_len,
            )
            self._pend_off = self._cap
        var waited = False
        while True:
            var n = external_call["read", Int64](
                c_int(self._fd), self._buf, c_size_t(self._cap)
            )
            if n > 0:
                self._pos = 0
                self._end = Int(n)
                return True
            var err = get_errno()
            if n < 0 and err == ErrNo.EINTR:
                return False
            if n == 0 or err != ErrNo.EAGAIN:
                raise _os_error(HalErrorKind.device_fault, "read(inotify)")
            if waited or wait_ns <= 0:
                return False
            var pfd = Array[UInt32, 2](fill=UInt32(0))
            pfd[0] = UInt32(self._fd)
            pfd[1] = 1  # POLLIN
            var ms = min((wait_ns + 999_999) // 1_000_000, 0x7FFFFFFF)
            var rc = external_call["poll", c_int, num_fixed_args=3](
                UInt64(Int(pfd.unsafe_ptr())), c_size_t(1), c_int(ms)
            )
            _ = pfd^  # el kernel escribe `revents` durante la llamada
            if rc <= 0:
                return False
            waited = True

    @inline(.always)
    def _flush_pending(mut self) -> FsEvent:
        """Un MOVED_FROM sin pareja salió del directorio: es un borrado."""
        self._cookie = 0
        return FsEvent(.deleted, self._pend_dir, self._pend_off, self._pend_len)

    def _poll_linux[
        N: Int
    ](
        mut self,
        mut out_events: Array[FsEvent, N],
        mut bytes: Int,
        timeout_ns: Int,
    ) raises HalError -> Int:
        var count = 0
        var deadline = 0
        if timeout_ns > 0:
            deadline = Int(perf_counter_ns()) + timeout_ns
        while count == 0:
            if self._pos >= self._end:
                var wait = 0
                if self._cookie != 0:
                    wait = _MOVE_GRACE_NS
                elif timeout_ns > 0:
                    wait = deadline - Int(perf_counter_ns())
                if not self._fill(wait):
                    if self._cookie != 0:
                        out_events[0] = self._flush_pending()
                        return 1
                    return 0
                bytes += self._end

            while self._pos + 16 <= self._end and count < N:
                var hdr = self._buf.unsafe_offset(self._pos)
                var words = hdr.unsafe_bitcast[UInt32]()
                var mask = words.unsafe_load(1)
                var cookie = words.unsafe_load(2)
                var padded = Int(words.unsafe_load(3))
                if self._pos + 16 + padded > self._end:
                    self._pos = self._end
                    out_events[count] = FsEvent(.overflow)
                    count += 1
                    break

                var paired = (
                    mask & _IN_MOVED_TO != 0
                    and self._cookie != 0
                    and cookie == self._cookie
                )
                if self._cookie != 0 and not paired:
                    out_events[count] = self._flush_pending()
                    count += 1
                    continue  # el registro actual se procesa en la vuelta siguiente

                var off = self._pos + 16
                self._pos = off + padded
                var is_dir = mask & _IN_ISDIR != 0

                if mask & _IN_Q_OVERFLOW != 0:
                    out_events[count] = FsEvent(.overflow)
                    count += 1
                elif mask & (_IN_IGNORED | _IN_MOVE_SELF) != 0:
                    if not self._lost:
                        self._lost = True
                        out_events[count] = FsEvent(.watch_lost, True)
                        count += 1
                elif padded > 0 and not self._lost:
                    var length = min(
                        _name_len(hdr.unsafe_offset(16), padded),
                        _CARRY_BYTES - 1,
                    )
                    var kind = FsEventKind.none
                    if paired:
                        out_events[count] = FsEvent(
                            .renamed,
                            is_dir,
                            off,
                            length,
                            self._pend_off,
                            self._pend_len,
                        )
                        self._cookie = 0
                        count += 1
                    elif mask & _IN_MOVED_FROM != 0:
                        self._cookie = cookie
                        self._pend_off = off
                        self._pend_len = length
                        self._pend_dir = is_dir
                    elif mask & (_IN_CREATE | _IN_MOVED_TO) != 0:
                        kind = FsEventKind.created
                    elif mask & _IN_DELETE != 0:
                        kind = FsEventKind.deleted
                    elif mask & Self._modify != 0:
                        kind = FsEventKind.modified
                    if kind != FsEventKind.none:
                        out_events[count] = FsEvent(kind, is_dir, off, length)
                        count += 1
        return count

    # --- macOS ---------------------------------------------------------------

    def _open_macos(mut self, path: String) raises HalError:
        var root: String
        try:
            root = realpath(path)  # FSEvents informa rutas ya resueltas
        except:
            raise HalError(
                kind=HalErrorKind.invalid_argument,
                detail="fswatcher: ruta no resoluble " + path,
                device=-1,
            )
        # Sin `open_library`: exige que el fichero exista, y desde macOS 11 los
        # frameworks del sistema solo están en la caché compartida de dyld.
        var lib: OwnedDLHandle
        try:
            lib = OwnedDLHandle(
                "/System/Library/Frameworks/CoreServices.framework/CoreServices"
            )
        except:
            raise HalError(
                kind=HalErrorKind.not_supported,
                detail="fswatcher: CoreServices no disponible",
                device=-1,
            )
        var mode_sym = lib.get_symbol[Int]("kCFRunLoopDefaultMode")
        var cbs_sym = lib.get_symbol[Int]("kCFTypeArrayCallBacks")
        if not mode_sym or not cbs_sym:
            raise HalError(
                kind=HalErrorKind.not_supported,
                detail="fswatcher: CoreFoundation incompleto",
                device=-1,
            )
        var mode = mode_sym.value()[]

        var st = self._state()
        st[].mode = mode
        st[].base = Int(self._buf)
        st[].names_cap = self._cap
        st[].slots = self._cap // 32
        st[].root_len = 0 if root == "/" else root.byte_length()
        st[].count = 0
        st[].used = 0
        st[].overflow = False
        st[].lost = False

        var cf_str = resolve_symbol[def(Int, Int, UInt32) thin abi("C") -> Int](
            lib, "CFStringCreateWithCString"
        )(0, Int(root.as_c_string_span().ptr()), _CF_UTF8)
        _ = root^  # viva hasta que CoreFoundation copie la cadena
        if cf_str == 0:
            raise HalError(
                kind=HalErrorKind.invalid_argument,
                detail="fswatcher: ruta no representable en CoreFoundation",
                device=-1,
            )
        var values = Array[Int, 1](fill=cf_str)
        var cf_arr = resolve_symbol[
            def(Int, Int, Int, Int) thin abi("C") -> Int
        ](lib, "CFArrayCreate")(
            0, Int(values.unsafe_ptr()), 1, Int(cbs_sym.value())
        )
        _ = values^
        # FSEventStreamContext {version, info, retain, release, description}
        var ctx = Array[Int, 5](fill=0)
        ctx[1] = Int(st)
        var create = resolve_symbol[
            def(
                Int, _FseCallback, Int, Int, UInt64, Float64, UInt32
            ) thin abi("C") -> Int
        ](lib, "FSEventStreamCreate")
        var stream = create(
            0,
            _fsevents_cb,
            Int(ctx.unsafe_ptr()),
            cf_arr,
            _FSE_SINCE_NOW,
            0.001,
            _FSE_CREATE_FLAGS,
        )
        _ = ctx^  # FSEvents copia el contexto durante Create
        var release = resolve_symbol[_StreamFn](lib, "CFRelease")
        release(cf_arr)
        release(cf_str)
        if stream == 0:
            raise HalError(
                kind=HalErrorKind.device_fault,
                detail="fswatcher: FSEventStreamCreate",
                device=-1,
            )
        var runloop = resolve_symbol[def() thin abi("C") -> Int](
            lib, "CFRunLoopGetCurrent"
        )()
        resolve_symbol[def(Int, Int, Int) thin abi("C") -> NoneType](
            lib, "FSEventStreamScheduleWithRunLoop"
        )(stream, runloop, mode)
        if (
            resolve_symbol[def(Int) thin abi("C") -> UInt8](
                lib, "FSEventStreamStart"
            )(stream)
            == 0
        ):
            resolve_symbol[_StreamFn](lib, "FSEventStreamInvalidate")(stream)
            resolve_symbol[_StreamFn](lib, "FSEventStreamRelease")(stream)
            raise HalError(
                kind=HalErrorKind.device_fault,
                detail="fswatcher: FSEventStreamStart",
                device=-1,
            )
        self._run = resolve_symbol[_RunFn](lib, "CFRunLoopRunInMode")
        st[].stream = stream
        st[].thread = external_call["pthread_self", Int]()
        self._dl = lib^

    def _poll_macos[
        N: Int
    ](
        mut self, mut out_events: Array[FsEvent, N], timeout_ns: Int
    ) raises HalError -> Int:
        var st = self._state()
        if external_call["pthread_self", Int]() != st[].thread:
            raise HalError(
                kind=HalErrorKind.invalid_argument,
                detail="fswatcher: poll fuera del hilo creador",
                device=-1,
            )
        if self._pos >= st[].count:
            self._pos = 0
            st[].count = 0
            st[].used = 0
            _ = self._run.value()(
                st[].mode, Float64(max(timeout_ns, 0)) / 1e9, 1
            )
        var stage = self._buf.unsafe_offset(
            self._cap + _MAC_STATE_BYTES
        ).unsafe_bitcast[FsEvent]()
        var count = 0
        while self._pos < st[].count and count < N:
            out_events[count] = stage.unsafe_offset(self._pos)[]
            self._pos += 1
            count += 1
        if st[].overflow and count < N:
            st[].overflow = False
            out_events[count] = FsEvent(.overflow)
            count += 1
        if st[].lost and not self._lost and count < N:
            self._lost = True
            out_events[count] = FsEvent(.watch_lost, True)
            count += 1
        return count


def _os_error(kind: HalErrorKind, what: String) -> HalError:
    """`HalError` con `errno`; llamar inmediatamente tras el fallo."""
    var err = get_errno()
    return HalError(
        kind=kind, detail="fswatcher: " + what + ": " + String(err), device=-1
    )
