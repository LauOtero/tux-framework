"""Cliente UDS con `SCM_RIGHTS` para canales de memoria compartida (tux_framework.ipc).

Conecta un socket `AF_UNIX`/`SOCK_STREAM` al endpoint del servicio y recibe el
file descriptor del segmento compartido (`memfd`) mediante `recvmsg` con
control ancillary `SOL_SOCKET`/`SCM_RIGHTS`. 

El `msghdr`/`cmsghdr` se construyen en buffers de pila con los offsets de
Linux y macOS (donde `msg_iovlen`/`msg_controllen`/`cmsg_len` cambian de
ancho), sin asignación dinámica.
"""

from std.ffi import c_int, c_size_t, external_call
from std.memory import MutPointer, unsafe_stack_allocation
from std.origin import MutUntrackedOrigin
from std.sys.info import CompilationTarget

from contracts.errors import HalError, HalErrorKind

comptime AF_UNIX: Int32 = 1
comptime SOCK_STREAM: Int32 = 1
comptime SCM_RIGHTS: Int32 = 1
comptime SOCKADDR_UN_PATH_MAX: Int = 108
comptime SOCKADDR_UN_BYTES: Int = 110
comptime DEFAULT_UDS_PATH: String = "/run/tux-framework-ipc.sock"

comptime _IS_MACOS = CompilationTarget.is_macos()
comptime _PROT_READ_WRITE: Int32 = 3
comptime _MAP_SHARED: Int32 = 1


def sol_socket() -> Int32:
    """Valor de `SOL_SOCKET` para la plataforma compilada."""
    comptime if _IS_MACOS:
        return 65535
    return 1


@inline(.always)
def _put_u64(buf: MutPointer[UInt8, _], off: Int, value: UInt64):
    buf.unsafe_offset(off).unsafe_bitcast[UInt64]().unsafe_store(0, value)


@inline(.always)
def _put_u32(buf: MutPointer[UInt8, _], off: Int, value: UInt32):
    buf.unsafe_offset(off).unsafe_bitcast[UInt32]().unsafe_store(0, value)


@inline(.always)
def _get_i32(buf: MutPointer[UInt8, _], off: Int) -> Int32:
    return buf.unsafe_offset(off).unsafe_bitcast[Int32]().unsafe_load(0)


@inline(.always)
def _cmsg_level_off() -> Int:
    comptime if _IS_MACOS:
        return 4
    return 8


@inline(.always)
def _cmsg_type_off() -> Int:
    comptime if _IS_MACOS:
        return 8
    return 12


@inline(.always)
def _cmsg_fd_off() -> Int:
    comptime if _IS_MACOS:
        return 12
    return 16


def build_sockaddr_un(path: String, buf: MutPointer[UInt8, _]) raises HalError -> Int32:
    """Escribe `sockaddr_un` (familia + path NUL-terminado) en `buf` (≥ 110 B).

    Devuelve la longitud del `sockaddr` (familia de 2 B + path + NUL).
    """
    guard path.byte_length() > 0 else:
        raise HalError(
            kind=HalErrorKind.invalid_argument,
            detail="path UDS vacío",
            device=-1,
        )
    guard path.byte_length() < SOCKADDR_UN_PATH_MAX else:
        raise HalError(
            kind=HalErrorKind.invalid_argument,
            detail="path UDS demasiado largo (>= 108)",
            device=-1,
        )
    for i in range(SOCKADDR_UN_BYTES):
        buf.unsafe_store(i, UInt8(0))
    var tmp = path.copy()
    var bytes = tmp.as_bytes()
    var total = 2 + len(bytes) + 1
    comptime if _IS_MACOS:
        # Darwin: struct sockaddr_un { uint8_t sun_len; uint8_t sun_family; char sun_path[]; }
        buf.unsafe_store(0, UInt8(total))
        buf.unsafe_store(1, UInt8(AF_UNIX & 0xFF))
    else:
        # Linux: sa_family_t (uint16) little-endian en los dos primeros bytes.
        buf.unsafe_store(0, UInt8(AF_UNIX & 0xFF))
        buf.unsafe_store(1, UInt8((AF_UNIX >> 8) & 0xFF))
    for i in range(len(bytes)):
        buf.unsafe_store(2 + i, UInt8(bytes[i]))
    buf.unsafe_store(2 + len(bytes), UInt8(0))
    return Int32(total)


def connect_unix(path: String) raises HalError -> Int32:
    """Conecta un socket `AF_UNIX`/`SOCK_STREAM` a `path` y devuelve el fd."""
    var fd = external_call["socket", c_int](c_int(AF_UNIX), c_int(SOCK_STREAM), c_int(0))
    if fd < 0:
        raise HalError(
            kind=HalErrorKind.device_fault,
            detail="socket(AF_UNIX) falló",
            device=-1,
        )
    var addr = unsafe_stack_allocation[SOCKADDR_UN_BYTES, UInt8]()
    var alen = build_sockaddr_un(path, addr)
    var rc = external_call["connect", c_int, num_fixed_args=3](
        fd, UInt64(Int(addr)), c_size_t(Int(alen))
    )
    if rc != 0:
        _ = external_call["close", c_int](fd)
        raise HalError(
            kind=HalErrorKind.device_fault,
            detail="connect UDS falló: " + path,
            device=-1,
        )
    return Int32(fd)


def recv_fd(sock: Int32) raises HalError -> Int32:
    """Recibe un file descriptor por `SCM_RIGHTS` del socket UDS."""
    var data = unsafe_stack_allocation[1, UInt8]()
    data.unsafe_store(0, UInt8(0))
    var iov = unsafe_stack_allocation[2, UInt64]()
    iov.unsafe_store(0, UInt64(Int(data)))
    iov.unsafe_store(1, UInt64(1))

    var control = unsafe_stack_allocation[64, UInt8]()
    for i in range(64):
        control.unsafe_store(i, UInt8(0))

    var msg = unsafe_stack_allocation[64, UInt8]()
    for i in range(64):
        msg.unsafe_store(i, UInt8(0))
    _put_u64(msg, 16, UInt64(Int(iov)))
    comptime if _IS_MACOS:
        _put_u32(msg, 24, UInt32(1))
        _put_u64(msg, 32, UInt64(Int(control)))
        _put_u32(msg, 40, UInt32(64))
    else:
        _put_u64(msg, 24, UInt64(1))
        _put_u64(msg, 32, UInt64(Int(control)))
        _put_u64(msg, 40, UInt64(64))

    var n = external_call["recvmsg", Int64, num_fixed_args=3](
        c_int(sock), UInt64(Int(msg)), c_int(0)
    )
    if n <= 0:
        raise HalError(
            kind=HalErrorKind.device_fault,
            detail="recvmsg falló o sin datos",
            device=-1,
        )
    var level = _get_i32(control, _cmsg_level_off())
    var ctype = _get_i32(control, _cmsg_type_off())
    guard level == sol_socket() and ctype == SCM_RIGHTS else:
        raise HalError(
            kind=HalErrorKind.device_fault,
            detail="CMSG sin SCM_RIGHTS",
            device=-1,
        )
    var fd = _get_i32(control, _cmsg_fd_off())
    guard fd >= 0 else:
        raise HalError(
            kind=HalErrorKind.device_fault,
            detail="fd recibido inválido",
            device=-1,
        )
    return fd


def map_shm_fd(fd: Int32, bytes: Int) raises HalError -> MutPointer[UInt8, MutUntrackedOrigin]:
    """Mapea el segmento SHM (`MAP_SHARED`) recibido por `SCM_RIGHTS`."""
    guard bytes > 0 else:
        raise HalError(
            kind=HalErrorKind.invalid_argument,
            detail="bytes debe ser > 0",
            device=-1,
        )
    var addr = external_call["mmap", Int64](
        UInt64(0),
        c_size_t(bytes),
        c_int(_PROT_READ_WRITE),
        c_int(_MAP_SHARED),
        c_int(fd),
        Int64(0),
    )
    guard addr > 0 else:
        raise HalError(
            kind=HalErrorKind.out_of_memory,
            detail="mmap del segmento SHM falló",
            device=-1,
        )
    return MutPointer[UInt8, MutUntrackedOrigin](
        unsafe_from_address=Int(addr)
    )


struct UdsClient(Movable):
    """Cliente UDS genérico: socket y fd del segmento compartido."""

    var fd: Int32
    var shm_fd: Int32

    def __init__(out self):
        self.fd = Int32(-1)
        self.shm_fd = Int32(-1)

    @staticmethod
    def connect(path: String = DEFAULT_UDS_PATH) raises HalError -> UdsClient:
        """Conecta al servidor UDS en `path`."""
        var client = UdsClient()
        client.fd = connect_unix(path)
        return client^

    def receive_shm_fd(mut self) raises HalError -> Int32:
        """Recibe y guarda el fd del segmento SHM (`memfd_create`)."""
        var fd = recv_fd(self.fd)
        self.shm_fd = fd
        return fd

    def map_shm(mut self, bytes: Int) raises HalError -> MutPointer[UInt8, MutUntrackedOrigin]:
        """Mapea el segmento SHM tras recibir su fd."""
        guard self.shm_fd >= 0 else:
            raise HalError(
                kind=HalErrorKind.device_fault,
                detail="shm_fd aún no recibido",
                device=-1,
            )
        return map_shm_fd(self.shm_fd, bytes)

    def close(mut self):
        """Cierra socket y fd del segmento (idempotente)."""
        if self.fd >= 0:
            _ = external_call["close", c_int](c_int(self.fd))
            self.fd = Int32(-1)
        if self.shm_fd >= 0:
            _ = external_call["close", c_int](c_int(self.shm_fd))
            self.shm_fd = Int32(-1)
