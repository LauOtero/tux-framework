"""Utilidades del lado servidor para sockets UDS (`tux_framework.ipc`).

Complementa a `uds_client`: creación del socket de escucha AF_UNIX
(`unlink` previo, `bind`, `chmod` configurable, `listen`), aceptación no
bloqueante, credenciales del peer del kernel (`SO_PEERCRED` en Linux;
`LOCAL_PEERPID` + `getpeereid` en macOS), construcción de `pollfd` portable
(dos palabras de 32 bits por descriptor) y E/S completa con reintentos
acotados.

Sin asignación dinámica: todos los búferes viven en pila. Portable Linux/macOS
mediante `std.ffi`; las rutas específicas de SO se separan en tiempo de
compilación con `CompilationTarget`.
"""

from std.ffi import c_int, c_size_t, external_call
from std.memory import ImmPointer, MutPointer, unsafe_stack_allocation
from std.sys.info import CompilationTarget

from tux_framework.ipc.uds_client import SOCKADDR_UN_BYTES, build_sockaddr_un

comptime AF_UNIX: Int32 = 1
comptime SOCK_STREAM: Int32 = 1

comptime SOL_SOCKET: Int32 = 1
comptime SO_PEERCRED: Int32 = 17
comptime SOL_LOCAL: Int32 = 0
comptime LOCAL_PEERPID: Int32 = 2

comptime F_GETFL: Int32 = 3
comptime F_SETFL: Int32 = 4
comptime F_SETFD: Int32 = 2
comptime FD_CLOEXEC: Int32 = 1

comptime POLLIN: UInt16 = 1
comptime POLLOUT: UInt16 = 4
comptime POLLERR: UInt16 = 8
comptime POLLHUP: UInt16 = 16
comptime POLLNVAL: UInt16 = 32

comptime O_NONBLOCK: Int32 = 0x800 if not CompilationTarget.is_macos() else 4

comptime DEFAULT_LISTEN_BACKLOG: Int = 64
comptime DEFAULT_SOCKET_MODE: Int = 432
"""Modo por defecto del socket de escucha (`0660`)."""


@fieldwise_init
struct PeerCred(Copyable, ImplicitlyCopyable, Movable):
    """Credenciales del cliente obtenidas del kernel del socket."""

    var pid: Int
    var uid: UInt32


def close_fd(fd: Int32):
    """Cierra un descriptor (no-op si es negativo)."""
    if fd >= 0:
        _ = external_call["close", c_int](c_int(fd))


def unlink_path(path: String):
    """Elimina una ruta del sistema de archivos (best-effort)."""
    var tmp = path.copy()
    _ = external_call["unlink", c_int](tmp.as_c_string_span())


def set_nonblock_cloexec(fd: Int32) -> Bool:
    """Marca el descriptor como no bloqueante y `close-on-exec`."""
    if fd < 0:
        return False
    var flags = external_call["fcntl", c_int, num_fixed_args=2](
        c_int(fd), c_int(F_GETFL)
    )
    if flags < 0:
        return False
    var rc = external_call["fcntl", c_int, num_fixed_args=2](
        c_int(fd), c_int(F_SETFL), c_int(flags | O_NONBLOCK)
    )
    if rc < 0:
        return False
    var rc2 = external_call["fcntl", c_int, num_fixed_args=2](
        c_int(fd), c_int(F_SETFD), c_int(FD_CLOEXEC)
    )
    return rc2 >= 0


def build_listen_socket(
    path: String,
    backlog: Int = DEFAULT_LISTEN_BACKLOG,
    mode: Int = DEFAULT_SOCKET_MODE,
) -> Int32:
    """Crea el socket de escucha UDS en `path` (`unlink`, `bind`, `chmod`, `listen`).

    Devuelve el descriptor en modo no bloqueante con `FD_CLOEXEC`, o `-1` si
    falla (limpiando el socket parcial).
    """
    var fd = external_call["socket", c_int](
        c_int(AF_UNIX), c_int(SOCK_STREAM), c_int(0)
    )
    if fd < 0:
        return Int32(-1)
    var tmp = path.copy()
    _ = external_call["unlink", c_int](tmp.as_c_string_span())

    var addr = unsafe_stack_allocation[SOCKADDR_UN_BYTES, UInt8]()
    var alen: Int32
    try:
        alen = build_sockaddr_un(path, addr)
    except:
        alen = Int32(0)
    if alen <= 0:
        _ = external_call["close", c_int](c_int(fd))
        return Int32(-1)

    var brc = external_call["bind", c_int, num_fixed_args=3](
        c_int(fd), UInt64(Int(addr)), c_size_t(Int(alen))
    )
    if brc != 0:
        _ = external_call["close", c_int](c_int(fd))
        return Int32(-1)

    _ = external_call["chmod", c_int, num_fixed_args=2](
        tmp.as_c_string_span(), UInt32(mode)
    )

    var lrc = external_call["listen", c_int](c_int(fd), c_int(Int32(backlog)))
    if lrc != 0:
        _ = external_call["close", c_int](c_int(fd))
        _ = external_call["unlink", c_int](tmp.as_c_string_span())
        return Int32(-1)

    if not set_nonblock_cloexec(Int32(fd)):
        _ = external_call["close", c_int](c_int(fd))
        _ = external_call["unlink", c_int](tmp.as_c_string_span())
        return Int32(-1)
    return Int32(fd)


def accept_client(listen_fd: Int32) -> Int32:
    """Acepta una conexión pendiente y la deja en modo no bloqueante."""
    var fd = external_call["accept", c_int, num_fixed_args=3](
        c_int(listen_fd), UInt64(0), UInt64(0)
    )
    if fd < 0:
        return Int32(-1)
    if not set_nonblock_cloexec(Int32(fd)):
        _ = external_call["close", c_int](c_int(fd))
        return Int32(-1)
    return Int32(fd)


def get_peer_credentials(fd: Int32) -> PeerCred:
    """Obtiene PID/UID del peer del kernel (0 si falla; nunca lanza)."""
    comptime if CompilationTarget.is_macos():
        var pid: Int32 = 0
        var pid_buf = unsafe_stack_allocation[1, Int32]()
        pid_buf.unsafe_store(0, Int32(0))
        var plen = unsafe_stack_allocation[1, UInt32]()
        plen.unsafe_store(0, UInt32(4))
        var prc = external_call["getsockopt", c_int, num_fixed_args=5](
            c_int(fd),
            c_int(SOL_LOCAL),
            c_int(LOCAL_PEERPID),
            UInt64(Int(pid_buf)),
            UInt64(Int(plen)),
        )
        if prc == 0:
            pid = pid_buf.unsafe_load(0)
        var uid_buf = unsafe_stack_allocation[1, UInt32]()
        uid_buf.unsafe_store(0, UInt32(0))
        var gid_buf = unsafe_stack_allocation[1, UInt32]()
        gid_buf.unsafe_store(0, UInt32(0))
        var urc = external_call["getpeereid", c_int, num_fixed_args=3](
            c_int(fd), UInt64(Int(uid_buf)), UInt64(Int(gid_buf))
        )
        if urc == 0:
            return PeerCred(pid=Int(pid), uid=uid_buf.unsafe_load(0))
        return PeerCred(pid=Int(pid), uid=UInt32(0))
    else:
        var buf = unsafe_stack_allocation[16, UInt8]()
        var lu = unsafe_stack_allocation[1, UInt32]()
        lu.unsafe_store(0, UInt32(12))
        var crc = external_call["getsockopt", c_int, num_fixed_args=5](
            c_int(fd),
            c_int(SOL_SOCKET),
            c_int(SO_PEERCRED),
            UInt64(Int(buf)),
            UInt64(Int(lu)),
        )
        if crc != 0:
            return PeerCred(pid=0, uid=UInt32(0))
        var pid = buf.unsafe_bitcast[Int32]().unsafe_load(0)
        var uid = buf.unsafe_offset(4).unsafe_bitcast[UInt32]().unsafe_load(0)
        return PeerCred(pid=Int(pid), uid=uid)


def poll_entries_fill(
    entries: MutPointer[UInt32, _],
    index: Int,
    fd: Int32,
    events: UInt16,
):
    """Escribe un `pollfd` (fd, events, revents=0) en el búfer de sondeo."""
    entries.unsafe_store(index * 2, UInt32(fd))
    entries.unsafe_store(index * 2 + 1, UInt32(events))


def poll_entries_revents(entries: MutPointer[UInt32, _], index: Int) -> UInt16:
    """Lee `revents` del `pollfd` `index` tras `poll(2)`."""
    return UInt16(entries.unsafe_load(index * 2 + 1) >> UInt32(16))


def poll_wait(
    entries: MutPointer[UInt32, _], nfds: Int, timeout_ms: Int
) -> Int:
    """Llama a `poll(2)` y devuelve el número de descriptores listos."""
    var rc = external_call["poll", c_int, num_fixed_args=3](
        UInt64(Int(entries)), c_size_t(nfds), c_int(timeout_ms)
    )
    return Int(rc)


def write_all(fd: Int32, data: ImmPointer[UInt8, _], length: Int) -> Bool:
    """Escribe `length` bytes en `fd` (reintentos acotados con `poll`)."""
    var done = 0
    var retries = 0
    while done < length:
        var chunk = external_call["write", Int64](
            c_int(fd), data.unsafe_offset(done), c_size_t(length - done)
        )
        if chunk > 0:
            done += Int(chunk)
            retries = 0
            continue
        if chunk == 0:
            return False
        retries += 1
        if retries > 8:
            return False
        var pfd = Array[UInt32, 2](fill=UInt32(0))
        pfd[0] = UInt32(fd)
        pfd[1] = UInt32(POLLOUT)
        _ = poll_wait(pfd.unsafe_ptr(), 1, 200)
    return True
