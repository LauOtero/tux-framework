"""Sockets L2 crudos portables Linux/macOS (`tux_framework.net`).

Capa genérica reutilizable para protocolos de tiempo real sobre Ethernet
comercial. No conoce ningún protocolo concreto: trabaja con tramas Ethernet
completas y un EtherType opcional de filtrado.

Rutas por plataforma (selección en tiempo de compilación):

- **Linux**: `AF_PACKET`/`SOCK_RAW` ligado a la interfaz y EtherType, modo
  promiscuo opcional, `PACKET_QDISC_BYPASS`, `SO_PRIORITY`, `SO_RCVBUF` y
  `SO_TXTIME` (pacing con `sendmsg` + `SCM_TXTIME`, degradado a envío
  inmediato si el kernel/NIC no lo acepta).
- **macOS**: `/dev/bpf*` (nodo libre o clon `/dev/bpf`), `BIOCSETIF`,
  `BIOCGDLT` (solo Ethernet), `BIOCIMMEDIATE`, `BIOCSHDRCMPLT`, filtro BPF de
  aceptación por EtherType y lectura con registro `bpf_hdr` + alineación a
  palabra.

Portabilidad: `x86_64`, `ARM64` (Linux y Apple Silicon), `RISC-V 64` y
`LoongArch64`; todas las arquitecturas soportadas son little-endian de 64 bits
y usan los mismos layouts del núcleo. Sin asignación dinámica: todos los
buffers son fijos o del llamador. La espera es acotada con `poll(2)` y reloj
monotónico (`CLOCK_MONOTONIC`), por lo que las llamadas siempre terminan.
"""

from std.collections import Array, List
from std.ffi import c_int, c_size_t, external_call
from std.format import Writable, Writer
from std.memory import ImmPointer, MutPointer, unsafe_stack_allocation
from std.origin import MutUntrackedOrigin
from std.sys.info import CompilationTarget
from std.time import perf_counter_ns

from contracts.errors import HalError, HalErrorKind
from tux_framework.sys.fs import read_text_or_empty
from tux_framework.wire.pdu_codec import (
    read_u16_le,
    read_u32_le,
    read_u64_le,
    write_u16_le,
    write_u32_le,
    write_u64_le,
)

comptime RAW_L2_MAC_BYTES: Int = 6
comptime RAW_L2_MAX_FRAME: Int = 1518
comptime RAW_L2_BPF_BUFSIZE: Int = 32768
comptime RAW_L2_MAX_BPF_NODES: Int = 256


enum RawL2Backend(Equatable, ImplicitlyCopyable, Writable):
    """Backend de acceso L2 crudo."""

    case none
    case af_packet
    case bpf

    def code(self) -> UInt8:
        """Código estable del backend (0=none, 1=af_packet, 2=bpf)."""
        match self:
            case .none:
                return UInt8(0)
            case .af_packet:
                return UInt8(1)
            case .bpf:
                return UInt8(2)

    def write_to(self, mut writer: Some[Writer]):
        match self:
            case .none:
                writer.write("none")
            case .af_packet:
                writer.write("af_packet")
            case .bpf:
                writer.write("bpf")


@inline(.always)
def _put_i32_le(buf: MutPointer[UInt8, _], off: Int, value: Int32):
    buf.unsafe_offset(off).unsafe_bitcast[Int32]().unsafe_store(0, value)


@inline(.always)
def _get_i32_le(buf: MutPointer[UInt8, _], off: Int) -> Int32:
    return buf.unsafe_offset(off).unsafe_bitcast[Int32]().unsafe_load(0)


@inline(.always)
def _htons(value: UInt16) -> UInt16:
    return ((value >> UInt16(8)) | (value << UInt16(8))) & UInt16(0xFFFF)


def _monotonic_ns() -> UInt64:
    """Reloj monótono del sistema en nanosegundos (`CLOCK_MONOTONIC`)."""
    return UInt64(Int(perf_counter_ns()))


def _copy_ifname(
    ifname: String, buf: MutPointer[UInt8, _], cap: Int
):
    """Copia el nombre de interfaz NUL-terminado en un `ifreq` (pre-zeroed)."""
    var bytes = ifname.as_bytes()
    var n = len(bytes)
    var limit = cap - 1
    if n > limit:
        n = limit
    for i in range(n):
        buf.unsafe_store(i, UInt8(bytes[i]))


def _wait_readable(fd: Int32, timeout_us: Int) -> Bool:
    """`poll(2)` sobre `fd` con plazo en µs (<0 infinito, 0 inmediato)."""
    var pfd = Array[UInt32, 2](fill=UInt32(0))
    pfd[0] = UInt32(fd)
    pfd[1] = UInt32(1)  # POLLIN en los 16 bits bajos (events)
    var timeout_ms = Int32(-1)
    if timeout_us >= 0:
        if timeout_us == 0:
            timeout_ms = Int32(0)
        else:
            var ms = (timeout_us + 999) // 1000
            if ms > 2_147_483_647:
                ms = 2_147_483_647
            timeout_ms = Int32(ms)
    var rc = external_call["poll", c_int, num_fixed_args=3](
        UInt64(Int(pfd.unsafe_ptr())),
        c_size_t(1),
        c_int(timeout_ms),
    )
    if rc <= 0:
        return False
    var revents = UInt16(pfd[1] >> 16)
    return (revents & UInt16(1)) != UInt16(0)


def _setsockopt_opt(
    fd: Int32,
    level: Int32,
    optname: Int32,
    value_addr: UInt64,
    length: Int,
) -> Bool:
    var rc = external_call["setsockopt", c_int, num_fixed_args=5](
        c_int(fd),
        c_int(level),
        c_int(optname),
        value_addr,
        c_size_t(length),
    )
    return rc == 0


# ---------------------------------------------------------------------------
# Helpers públicos de inspección/parseo (verificables sin privilegios)
# ---------------------------------------------------------------------------
def bpf_next_record(
    buf: ImmPointer[UInt8, _], total: Int, pos: Int
) -> Tuple[Bool, Int, Int, Int]:
    """Interpreta un registro `bpf_hdr` + trama del buffer de recepción.

    Layout de 64 bits de Darwin: `bpf_hdr` tiene `bh_caplen` en el offset 16,
    `bh_hdrlen` (u16) en el 24 y la trama comienza en `pos + bh_hdrlen`. El
    siguiente registro se alinea a palabra de 4 B.

    Devuelve `(valido, data_off, caplen, next_pos)`; si no hay registro
    completo, `(False, 0, 0, pos)`.
    """
    if pos < 0 or pos + 26 > total:
        return (False, 0, 0, pos)
    var caplen = Int(read_u32_le(buf, pos + 16))
    var hdrlen = Int(read_u16_le(buf, pos + 24))
    if hdrlen < 26 or pos + hdrlen + caplen > total:
        return (False, 0, 0, pos)
    var next_pos = pos + ((hdrlen + caplen + 3) // 4) * 4
    return (True, pos + hdrlen, caplen, next_pos)


def interface_mac(
    ifname: String, out_mac: MutPointer[UInt8, _]
) -> Bool:
    """Lee la MAC de `ifname` en `out_mac` (6 B); False si no se pudo."""
    comptime if CompilationTarget.is_linux():
        return _linux_mac(ifname, out_mac)
    else:
        return _macos_mac(ifname, out_mac)


def link_bps(ifname: String) -> UInt64:
    """Velocidad del enlace en bps (Linux sysfs; 0 si no se puede leer)."""
    comptime if CompilationTarget.is_linux():
        var text = String(
            read_text_or_empty("/sys/class/net/" + ifname + "/speed").strip()
        )
        var bytes = text.as_bytes()
        if len(bytes) == 0:
            return UInt64(0)
        var mbps = UInt64(0)
        for i in range(len(bytes)):
            var c = bytes[i]
            if c < UInt8(0x30) or c > UInt8(0x39):
                return UInt64(0)
            mbps = mbps * UInt64(10) + UInt64(Int(c - UInt8(0x30)))
        return mbps * UInt64(1_000_000)
    return UInt64(0)


def raw_l2_available() -> Bool:
    """True si esta plataforma puede abrir un socket L2 crudo sin errores."""
    comptime if CompilationTarget.is_linux():
        var fd = external_call["socket", c_int](
            c_int(17), c_int(3), c_int(0)
        )
        if fd < 0:
            return False
        _ = external_call["close", c_int](c_int(fd))
        return True
    comptime if CompilationTarget.is_macos():
        var fd = _open_bpf_node()
        if fd < 0:
            return False
        _ = external_call["close", c_int](c_int(fd))
        return True
    return False


# ---------------------------------------------------------------------------
# Linux: AF_PACKET
# ---------------------------------------------------------------------------
def _linux_ifindex(ifname: String) -> Int32:
    var s = external_call["socket", c_int](
        c_int(2), c_int(2), c_int(0)
    )
    if s < 0:
        return Int32(-1)
    var ifr = Array[UInt8, 40](fill=UInt8(0))
    _copy_ifname(ifname, ifr.unsafe_ptr(), 16)
    # SIOCGIFINDEX = 0x8933
    var rc = external_call["ioctl", c_int, num_fixed_args=3](
        c_int(s), UInt64(0x8933), UInt64(Int(ifr.unsafe_ptr()))
    )
    var idx = Int32(-1)
    if rc == 0:
        idx = _get_i32_le(ifr.unsafe_ptr(), 16)
    _ = external_call["close", c_int](c_int(s))
    return idx


def _linux_mac(
    ifname: String, out_mac: MutPointer[UInt8, _]
) -> Bool:
    var s = external_call["socket", c_int](
        c_int(2), c_int(2), c_int(0)
    )
    if s < 0:
        return False
    var ifr = Array[UInt8, 40](fill=UInt8(0))
    _copy_ifname(ifname, ifr.unsafe_ptr(), 16)
    # SIOCGIFHWADDR = 0x8927
    var rc = external_call["ioctl", c_int, num_fixed_args=3](
        c_int(s), UInt64(0x8927), UInt64(Int(ifr.unsafe_ptr()))
    )
    _ = external_call["close", c_int](c_int(s))
    if rc != 0:
        return False
    for i in range(6):
        out_mac.unsafe_store(i, ifr[18 + i])
    return True


def _linux_recv(
    fd: Int32, dst: MutPointer[UInt8, _], cap: Int, timeout_us: Int
) -> Int:
    var deadline = UInt64(0)
    var bounded = timeout_us >= 0
    if bounded and timeout_us > 0:
        deadline = _monotonic_ns() + UInt64(timeout_us) * UInt64(1000)
    while True:
        var wait_us = timeout_us
        if bounded:
            if timeout_us == 0:
                wait_us = 0
            else:
                var now = _monotonic_ns()
                if now >= deadline:
                    return 0
                var rem = deadline - now
                wait_us = Int(rem // UInt64(1000))
                if wait_us <= 0:
                    wait_us = 1
        if not _wait_readable(fd, wait_us):
            return 0
        var got = external_call["recv", Int64, num_fixed_args=4](
            c_int(fd), dst, c_size_t(cap), c_int(0x40)
        )
        if got > 0:
            return Int(got)
        if bounded and timeout_us == 0:
            return 0
        if bounded and _monotonic_ns() >= deadline:
            return 0


# ---------------------------------------------------------------------------
# macOS: /dev/bpf*
# ---------------------------------------------------------------------------
def _open_bpf_node() -> Int32:
    # `openat` evita conflictos de firma FFI con `open` de la stdlib/macOS.
    comptime at_fdcwd = -100 if CompilationTarget.is_linux() else -2
    for i in range(RAW_L2_MAX_BPF_NODES):
        var path = "/dev/bpf{}".format(i)
        var owned = String(path)
        var fd = external_call["openat", c_int, num_fixed_args=4](
            c_int(at_fdcwd),
            owned.as_c_string_span(),
            c_int(2),
            c_int(0),
        )
        if fd >= 0:
            return Int32(fd)
    var clone = String("/dev/bpf")
    var owned_clone = String(clone)
    var fd_clone = external_call["openat", c_int, num_fixed_args=4](
        c_int(at_fdcwd),
        owned_clone.as_c_string_span(),
        c_int(2),
        c_int(0),
    )
    if fd_clone >= 0:
        return Int32(fd_clone)
    return Int32(-1)


def _cstr_equals(p: MutPointer[UInt8, _], name: String) -> Bool:
    var bytes = name.as_bytes()
    for i in range(len(bytes)):
        if p.unsafe_load(i) != UInt8(bytes[i]):
            return False
    return p.unsafe_load(len(bytes)) == UInt8(0)


def _macos_mac(
    ifname: String, out_mac: MutPointer[UInt8, _]
) -> Bool:
    var head = unsafe_stack_allocation[1, UInt64]()
    head.unsafe_store(0, UInt64(0))
    var rc = external_call["getifaddrs", c_int, num_fixed_args=1](
        UInt64(Int(head))
    )
    if rc != 0:
        return False
    var first = head.unsafe_load(0)
    var cur = first
    var found = False
    while cur != 0 and not found:
        var node = MutPointer[UInt8, MutUntrackedOrigin](
            unsafe_from_address=Int(cur)
        )
        var name_ptr = read_u64_le(node.as_imm(), 8)
        var addr_ptr = read_u64_le(node.as_imm(), 24)
        if name_ptr != 0 and addr_ptr != 0:
            var np = MutPointer[UInt8, MutUntrackedOrigin](
                unsafe_from_address=Int(name_ptr)
            )
            if _cstr_equals(np, ifname):
                var ap = MutPointer[UInt8, MutUntrackedOrigin](
                    unsafe_from_address=Int(addr_ptr)
                )
                # sockaddr_dl: sdl_family(offset 1)==AF_LINK(18),
                # sdl_nlen(5), sdl_alen(6), sdl_data(8)
                if ap.unsafe_load(1) == UInt8(18):
                    var nlen = Int(ap.unsafe_load(5))
                    var alen = Int(ap.unsafe_load(6))
                    if alen == 6:
                        for i in range(6):
                            out_mac.unsafe_store(
                                i, ap.unsafe_load(8 + nlen + i)
                            )
                        found = True
        cur = read_u64_le(node.as_imm(), 0)
    if first != 0:
        _ = external_call["freeifaddrs", NoneType, num_fixed_args=1](
            UInt64(Int(first))
        )
    return found


def _ethertype_matches(
    buf: ImmPointer[UInt8, _],
    off: Int,
    caplen: Int,
    ethertype: UInt16,
) -> Bool:
    if ethertype == UInt16(0):
        return True
    if caplen < 14:
        return False
    return (
        buf.unsafe_load(off + 12) == UInt8(ethertype >> UInt16(8))
        and buf.unsafe_load(off + 13)
        == UInt8(ethertype & UInt16(0xFF))
    )


def _send_raw(
    fd: Int32, frame: ImmPointer[UInt8, _], n: Int
) -> Int64:
    comptime if CompilationTarget.is_macos():
        return external_call["write", Int64](
            c_int(fd), frame, c_size_t(n)
        )
    else:
        return external_call["send", Int64, num_fixed_args=4](
            c_int(fd), frame, c_size_t(n), c_int(0)
        )


# ---------------------------------------------------------------------------
# Socket L2 genérico
# ---------------------------------------------------------------------------
struct RawL2Socket(Movable):
    """Socket L2 crudo ligado a una interfaz y un EtherType."""

    var fd: Int32
    var backend: RawL2Backend
    var ifindex: Int32
    var ethertype: UInt16
    var promiscuous: Bool
    var txtime_enabled: Bool
    var bpf_limit: Int
    var bpf_len: Int
    var bpf_pos: Int
    # Búfer BPF solo se asigna en macOS (`_open_macos`); en Linux queda vacío
    # para no reservar 32 KiB por socket en SBC con memoria limitada.
    var bpf_buf: List[UInt8]

    def __init__(out self):
        self.fd = Int32(-1)
        self.backend = RawL2Backend.none
        self.ifindex = Int32(-1)
        self.ethertype = UInt16(0)
        self.promiscuous = False
        self.txtime_enabled = False
        self.bpf_limit = 0
        self.bpf_len = 0
        self.bpf_pos = 0
        self.bpf_buf = List[UInt8]()

    def __deinit__(deinit self):
        if self.fd >= 0:
            _ = external_call["close", c_int](c_int(self.fd))

    def is_open(self) -> Bool:
        """True si el socket está abierto."""
        return self.fd >= 0

    def open(
        mut self,
        ifname: String,
        ethertype: UInt16,
        promiscuous: Bool = True,
    ) raises HalError:
        """Abre el socket L2 crudo sobre `ifname` para `ethertype`."""
        if ifname.byte_length() == 0:
            raise HalError(
                kind=HalErrorKind.invalid_argument,
                detail="nombre de interfaz L2 vacío",
                device=-1,
            )
        self.close()
        self.ethertype = ethertype
        self.promiscuous = promiscuous
        comptime if CompilationTarget.is_linux():
            self._open_linux(ifname)
        comptime if CompilationTarget.is_macos():
            self._open_macos(ifname)
        if self.fd < 0:
            raise HalError(
                kind=HalErrorKind.not_supported,
                detail="socket L2 crudo no soportado en esta plataforma",
                device=-1,
            )

    def close(mut self):
        """Cierra el socket (idempotente)."""
        if self.fd >= 0:
            _ = external_call["close", c_int](c_int(self.fd))
        self.fd = Int32(-1)
        self.backend = RawL2Backend.none
        self.ifindex = Int32(-1)
        self.ethertype = UInt16(0)
        self.promiscuous = False
        self.txtime_enabled = False
        self.bpf_limit = 0
        self.bpf_len = 0
        self.bpf_pos = 0
        if len(self.bpf_buf) > 0:
            self.bpf_buf = List[UInt8]()

    def send(
        self, frame: ImmPointer[UInt8, _], n: Int
    ) raises HalError:
        """Envía una trama Ethernet completa; lanza `HalError` si falla."""
        if self.fd < 0:
            raise HalError(
                kind=HalErrorKind.device_fault,
                detail="socket L2 no abierto",
                device=-1,
            )
        if n <= 0 or n > RAW_L2_MAX_FRAME:
            raise HalError(
                kind=HalErrorKind.invalid_argument,
                detail="tamaño de trama L2 inválido",
                device=-1,
            )
        var rc = _send_raw(self.fd, frame, n)
        if rc != Int64(n):
            raise HalError(
                kind=HalErrorKind.device_fault,
                detail="envío L2 falló",
                device=-1,
            )

    def send_at(
        self,
        frame: ImmPointer[UInt8, _],
        n: Int,
        deadline_ns: UInt64,
    ) raises HalError:
        """Envía con pacing `SO_TXTIME` si está disponible; si no, inmediato."""
        comptime if CompilationTarget.is_linux():
            if (
                self.txtime_enabled
                and self.fd >= 0
                and n > 0
                and n <= RAW_L2_MAX_FRAME
            ):
                var iov = Array[UInt64, 2](fill=UInt64(0))
                iov[0] = UInt64(Int(frame))
                iov[1] = UInt64(n)
                var ctrl = Array[UInt64, 3](fill=UInt64(0))
                ctrl[0] = UInt64(24)  # cmsg_len = CMSG_LEN(8)
                # cmsg_level=SOL_SOCKET(1) en offset 8; cmsg_type=SCM_TXTIME(61) en 12
                ctrl[1] = UInt64(1) | (UInt64(61) << UInt64(32))
                ctrl[2] = deadline_ns
                var msg = Array[UInt64, 7](fill=UInt64(0))
                msg[2] = UInt64(Int(iov.unsafe_ptr()))
                msg[3] = UInt64(1)
                msg[4] = UInt64(Int(ctrl.unsafe_ptr()))
                msg[5] = UInt64(24)
                var rc = external_call[
                    "sendmsg", Int64, num_fixed_args=3
                ](
                    c_int(self.fd),
                    UInt64(Int(msg.unsafe_ptr())),
                    c_int(0),
                )
                if rc == Int64(n):
                    return
        self.send(frame, n)

    def recv(
        mut self,
        dst: MutPointer[UInt8, _],
        cap: Int,
        timeout_us: Int,
    ) raises HalError -> Int:
        """Recibe una trama; devuelve bytes copiados (0 si vence el plazo)."""
        if self.fd < 0:
            raise HalError(
                kind=HalErrorKind.device_fault,
                detail="socket L2 no abierto",
                device=-1,
            )
        if cap <= 0:
            raise HalError(
                kind=HalErrorKind.invalid_argument,
                detail="capacidad de recepción L2 inválida",
                device=-1,
            )
        comptime if CompilationTarget.is_macos():
            return self._recv_macos(dst, cap, timeout_us)
        else:
            return _linux_recv(self.fd, dst, cap, timeout_us)

    # ------------------------------------------------------------------
    # Implementaciones por plataforma
    # ------------------------------------------------------------------
    def _open_linux(mut self, ifname: String) raises HalError:
        var ifindex = _linux_ifindex(ifname)
        if ifindex <= 0:
            raise HalError(
                kind=HalErrorKind.not_found,
                detail="interfaz L2 no encontrada: " + ifname,
                device=-1,
            )
        var proto = _htons(self.ethertype)
        var fd = external_call["socket", c_int](
            c_int(17), c_int(3), c_int(proto)
        )
        if fd < 0:
            raise HalError(
                kind=HalErrorKind.device_fault,
                detail="socket(AF_PACKET) falló (¿CAP_NET_RAW?)",
                device=-1,
            )
        var addr = Array[UInt8, 20](fill=UInt8(0))
        write_u16_le(addr.unsafe_ptr(), 0, UInt16(17))  # sll_family
        write_u16_le(addr.unsafe_ptr(), 2, proto)  # sll_protocol
        _put_i32_le(addr.unsafe_ptr(), 4, ifindex)  # sll_ifindex
        var rc = external_call["bind", c_int, num_fixed_args=3](
            c_int(fd),
            UInt64(Int(addr.unsafe_ptr())),
            c_size_t(20),
        )
        if rc != 0:
            _ = external_call["close", c_int](c_int(fd))
            raise HalError(
                kind=HalErrorKind.device_fault,
                detail="bind AF_PACKET falló",
                device=-1,
            )

        if self.promiscuous:
            var mreq = Array[UInt8, 16](fill=UInt8(0))
            _put_i32_le(mreq.unsafe_ptr(), 0, ifindex)
            # PACKET_MR_PROMISC = 1
            write_u16_le(mreq.unsafe_ptr(), 4, UInt16(1))
            _ = _setsockopt_opt(
                Int32(fd), Int32(263), Int32(1),
                UInt64(Int(mreq.unsafe_ptr())), 16,
            )
            # PACKET_MR_MULTICAST = 2 sobre FF:FF:FF:FF:FF:FF
            write_u16_le(mreq.unsafe_ptr(), 4, UInt16(2))
            write_u16_le(mreq.unsafe_ptr(), 6, UInt16(6))
            for i in range(6):
                mreq[8 + i] = UInt8(0xFF)
            _ = _setsockopt_opt(
                Int32(fd), Int32(263), Int32(1),
                UInt64(Int(mreq.unsafe_ptr())), 16,
            )

        var opt = Array[UInt8, 4](fill=UInt8(0))
        # PACKET_QDISC_BYPASS = 20
        write_u32_le(opt.unsafe_ptr(), 0, UInt32(1))
        _ = _setsockopt_opt(
            Int32(fd), Int32(263), Int32(20),
            UInt64(Int(opt.unsafe_ptr())), 4,
        )
        # SO_RCVBUF = 8 (SOL_SOCKET = 1), 1 MiB
        write_u32_le(opt.unsafe_ptr(), 0, UInt32(1 << 20))
        _ = _setsockopt_opt(
            Int32(fd), Int32(1), Int32(8),
            UInt64(Int(opt.unsafe_ptr())), 4,
        )
        # SO_PRIORITY = 12
        write_u32_le(opt.unsafe_ptr(), 0, UInt32(6))
        _ = _setsockopt_opt(
            Int32(fd), Int32(1), Int32(12),
            UInt64(Int(opt.unsafe_ptr())), 4,
        )
        # SO_TXTIME = 61 (sock_txtime{clockid=CLOCK_MONOTONIC, flags=0})
        var tbuf = Array[UInt8, 8](fill=UInt8(0))
        _put_i32_le(tbuf.unsafe_ptr(), 0, Int32(1))
        var txtime = _setsockopt_opt(
            Int32(fd), Int32(1), Int32(61),
            UInt64(Int(tbuf.unsafe_ptr())), 8,
        )
        self.fd = Int32(fd)
        self.ifindex = ifindex
        self.backend = RawL2Backend.af_packet
        self.txtime_enabled = txtime

    def _open_macos(mut self, ifname: String) raises HalError:
        var fd = _open_bpf_node()
        if fd < 0:
            raise HalError(
                kind=HalErrorKind.device_fault,
                detail="no se pudo abrir /dev/bpf* (permisos)",
                device=-1,
            )
        var blen = Array[UInt8, 4](fill=UInt8(0))
        write_u32_le(blen.unsafe_ptr(), 0, UInt32(RAW_L2_BPF_BUFSIZE))
        # BIOCSBLEN = 0xC0044266
        var rc = external_call["ioctl", c_int, num_fixed_args=3](
            c_int(fd), UInt64(0xC0044266), UInt64(Int(blen.unsafe_ptr()))
        )
        if rc != 0:
            _ = external_call["close", c_int](c_int(fd))
            raise HalError(
                kind=HalErrorKind.device_fault,
                detail="BPF BIOCSBLEN falló",
                device=-1,
            )
        var ifr = Array[UInt8, 32](fill=UInt8(0))
        _copy_ifname(ifname, ifr.unsafe_ptr(), 16)
        # BIOCSETIF = 0x8020426C
        rc = external_call["ioctl", c_int, num_fixed_args=3](
            c_int(fd), UInt64(0x8020426C), UInt64(Int(ifr.unsafe_ptr()))
        )
        if rc != 0:
            _ = external_call["close", c_int](c_int(fd))
            raise HalError(
                kind=HalErrorKind.not_found,
                detail="BPF BIOCSETIF falló: " + ifname,
                device=-1,
            )
        var dlt = Array[UInt8, 4](fill=UInt8(0))
        # BIOCGDLT = 0x4004426A; DLT_EN10MB = 1
        rc = external_call["ioctl", c_int, num_fixed_args=3](
            c_int(fd), UInt64(0x4004426A), UInt64(Int(dlt.unsafe_ptr()))
        )
        if rc != 0 or read_u32_le(dlt.unsafe_ptr().as_imm(), 0) != UInt32(1):
            _ = external_call["close", c_int](c_int(fd))
            raise HalError(
                kind=HalErrorKind.not_supported,
                detail="BPF: la interfaz no es Ethernet",
                device=-1,
            )
        var got = Array[UInt8, 4](fill=UInt8(0))
        # BIOCGBLEN = 0x40044266
        rc = external_call["ioctl", c_int, num_fixed_args=3](
            c_int(fd), UInt64(0x40044266), UInt64(Int(got.unsafe_ptr()))
        )
        if rc != 0:
            _ = external_call["close", c_int](c_int(fd))
            raise HalError(
                kind=HalErrorKind.device_fault,
                detail="BPF BIOCGBLEN falló",
                device=-1,
            )
        var limit = Int(read_u32_le(got.unsafe_ptr().as_imm(), 0))
        if limit <= 0:
            _ = external_call["close", c_int](c_int(fd))
            raise HalError(
                kind=HalErrorKind.device_fault,
                detail="BPF: búfer de recepción nulo",
                device=-1,
            )
        if limit > RAW_L2_BPF_BUFSIZE:
            limit = RAW_L2_BPF_BUFSIZE
        self.bpf_buf = List[UInt8](
            length=RAW_L2_BPF_BUFSIZE, fill=UInt8(0)
        )
        var one = Array[UInt8, 4](fill=UInt8(0))
        write_u32_le(one.unsafe_ptr(), 0, UInt32(1))
        # BIOCIMMEDIATE = 0x80044270
        rc = external_call["ioctl", c_int, num_fixed_args=3](
            c_int(fd), UInt64(0x80044270), UInt64(Int(one.unsafe_ptr()))
        )
        if rc != 0:
            _ = external_call["close", c_int](c_int(fd))
            raise HalError(
                kind=HalErrorKind.device_fault,
                detail="BPF BIOCIMMEDIATE falló",
                device=-1,
            )
        # BIOCSHDRCMPLT = 0x80044275 (el llamador aporta la cabecera Eth)
        _ = external_call["ioctl", c_int, num_fixed_args=3](
            c_int(fd), UInt64(0x80044275), UInt64(Int(one.unsafe_ptr()))
        )
        # BIOCPROMISC = 0x20004269
        if self.promiscuous:
            _ = external_call["ioctl", c_int, num_fixed_args=3](
                c_int(fd), UInt64(0x20004269), UInt64(0)
            )
        if self.ethertype != UInt16(0):
            var insns = Array[UInt8, 40](fill=UInt8(0))
            # 0: ldh [12]
            write_u16_le(insns.unsafe_ptr(), 0, UInt16(0x28))
            write_u32_le(insns.unsafe_ptr(), 4, UInt32(12))
            # 1: jeq #ethertype  jt=2 (->4) jf=0 (->2)
            write_u16_le(insns.unsafe_ptr(), 8, UInt16(0x15))
            insns[10] = UInt8(2)
            insns[11] = UInt8(0)
            write_u32_le(
                insns.unsafe_ptr(), 12, UInt32(self.ethertype)
            )
            # 2: jeq #htons(ethertype) jt=1 (->4) jf=0 (->3)
            write_u16_le(insns.unsafe_ptr(), 16, UInt16(0x15))
            insns[18] = UInt8(1)
            insns[19] = UInt8(0)
            write_u32_le(
                insns.unsafe_ptr(), 20, UInt32(_htons(self.ethertype))
            )
            # 3: ret #0
            write_u16_le(insns.unsafe_ptr(), 24, UInt16(0x06))
            write_u32_le(insns.unsafe_ptr(), 28, UInt32(0))
            # 4: ret #0xFFFFFFFF
            write_u16_le(insns.unsafe_ptr(), 32, UInt16(0x06))
            write_u32_le(
                insns.unsafe_ptr(), 36, UInt32(0xFFFFFFFF)
            )
            var prog = Array[UInt8, 16](fill=UInt8(0))
            write_u32_le(prog.unsafe_ptr(), 0, UInt32(5))
            write_u64_le(
                prog.unsafe_ptr(), 8, UInt64(Int(insns.unsafe_ptr()))
            )
            # BIOCSETF = 0x80104267
            rc = external_call["ioctl", c_int, num_fixed_args=3](
                c_int(fd),
                UInt64(0x80104267),
                UInt64(Int(prog.unsafe_ptr())),
            )
            if rc != 0:
                _ = external_call["close", c_int](c_int(fd))
                raise HalError(
                    kind=HalErrorKind.device_fault,
                    detail="BPF BIOCSETF falló",
                    device=-1,
                )
        self.fd = Int32(fd)
        self.backend = RawL2Backend.bpf
        self.ifindex = Int32(-1)
        self.bpf_limit = limit
        self.bpf_len = 0
        self.bpf_pos = 0
        self.txtime_enabled = False

    def _recv_macos(
        mut self,
        dst: MutPointer[UInt8, _],
        cap: Int,
        timeout_us: Int,
    ) -> Int:
        var deadline = UInt64(0)
        var bounded = timeout_us >= 0
        if bounded and timeout_us > 0:
            deadline = _monotonic_ns() + UInt64(timeout_us) * UInt64(1000)
        while True:
            while self.bpf_pos < self.bpf_len:
                var rec = bpf_next_record(
                    self.bpf_buf.unsafe_ptr().as_imm(),
                    self.bpf_len,
                    self.bpf_pos,
                )
                if not rec[0]:
                    self.bpf_pos = 0
                    self.bpf_len = 0
                    break
                var off = rec[1]
                var caplen = rec[2]
                self.bpf_pos = rec[3]
                if not _ethertype_matches(
                    self.bpf_buf.unsafe_ptr().as_imm(),
                    off,
                    caplen,
                    self.ethertype,
                ):
                    continue
                var copy = caplen
                if copy > cap:
                    copy = cap
                for i in range(copy):
                    dst.unsafe_store(i, self.bpf_buf[off + i])
                return copy
            var wait_us = timeout_us
            if bounded and timeout_us > 0:
                var now = _monotonic_ns()
                if now >= deadline:
                    return 0
                wait_us = Int((deadline - now) // UInt64(1000))
                if wait_us <= 0:
                    wait_us = 1
            if not _wait_readable(self.fd, wait_us):
                return 0
            var n = external_call["read", Int64](
                c_int(self.fd),
                self.bpf_buf.unsafe_ptr(),
                c_size_t(self.bpf_limit),
            )
            if n > 0:
                self.bpf_len = Int(n)
                self.bpf_pos = 0
                continue
            if not bounded or timeout_us == 0:
                return 0
            if _monotonic_ns() >= deadline:
                return 0
