"""Protocolo POD y cliente UDS del broker de núcleos TuxCoreRT (`tuxcorertd`, v0.4).

Define el contrato binario estable con el daemon `tuxcorertd` (mensaje POD de
704 bytes, sin punteros ni longitud variable) y un cliente UDS reutilizable por
cualquier consumidor del broker de núcleos.

- Transporte: `tux_framework.ipc.uds_client.connect_unix` (socket de dominio Unix).
- Serialización little-endian: `tux_framework.wire.pdu_codec`.
- Comandos v0.4: `HELLO`, `ACQUIRE`, `RELEASE`, `STATUS`, `PING`, `SHUTDOWN`,
  `QUERY`, `COREINFO`, `OS_CAPABILITIES`, `AVAILABLE_COMMANDS`, perfiles de
  protocolo (`ETHERTUX_PROFILE`, `ETHERCAT_PROFILE`, `TUXRT_PROFILE`) y `BENCH`.
- Topología: `COREINFO` (respuesta `CORERT_RSP_CORES`) transporta estado,
  banderas y hermanos SMT en `cpus[]`; `corert_parse_core_topology` los decodifica.

La sesión de alto nivel (lease de núcleo aislado + afinidad SMT + tiempo real)
vive en `tux_framework.rt.corert` y reutiliza este módulo.
"""

from std.collections import Array
from std.ffi import c_int, c_size_t, external_call
from std.format import Writable, Writer
from std.memory import (
    ImmPointer,
    MutPointer,
    unsafe_memcpy,
    unsafe_stack_allocation,
)

from contracts.errors import HalError, HalErrorKind
from tux_framework.ipc.uds_client import connect_unix
from tux_framework.ipc.uds_server import write_all
from tux_framework.sys.fs import path_exists
from tux_framework.wire.pdu_codec import (
    read_u16_le,
    read_u32_le,
    write_u16_le,
    write_u32_le,
)

comptime CORERT_PROTO_MAGIC: UInt32 = 0x54585244
comptime CORERT_PROTO_VERSION: UInt16 = 0x0004
comptime CORERT_MAX_CPUS: Int = 128
comptime CORERT_TEXT_LEN: Int = 128
comptime CORERT_APP_NAME_LEN: Int = 64
comptime CORERT_MSG_BYTES: Int = 704

comptime CORERT_RSP_OK: UInt16 = 128
comptime CORERT_RSP_ERROR: UInt16 = 129
comptime CORERT_RSP_STATUS: UInt16 = 130
comptime CORERT_RSP_CORES: UInt16 = 131
comptime CORERT_RSP_OS_CAPABILITIES: UInt16 = 132
comptime CORERT_RSP_BENCH: UInt16 = 134
comptime CORERT_RSP_COMMAND_LIST: UInt16 = 135
comptime CORERT_FLAG_FORCE: UInt32 = 0x0001
comptime CORERT_COREFLAG_HOUSEKEEPING: UInt32 = 0x0001
comptime CORERT_COREFLAG_ISOLATABLE: UInt32 = 0x0002
comptime CORERT_COREFLAG_SMT: UInt32 = 0x0004

comptime CORERT_SOCKET_PATH_PRIMARY: String = "/run/tuxcorertd.sock"
comptime CORERT_SOCKET_PATH_VAR: String = "/var/run/tuxcorertd.sock"
comptime CORERT_SOCKET_PATH_TMP: String = "/tmp/tuxcorertd.sock"


enum CorertCmd(Equatable, ImplicitlyCopyable, Writable):
    """Comandos de petición del protocolo TuxCoreRT."""

    case hello
    case acquire
    case release
    case status
    case ping
    case shutdown
    case query
    case coreinfo
    case os_capabilities
    case available_commands
    case ethertux_profile
    case ethercat_profile
    case tuxrt_profile
    case bench

    def code(self) -> UInt16:
        """Código numérico del comando."""
        match self:
            case .hello:
                return UInt16(1)
            case .acquire:
                return UInt16(2)
            case .release:
                return UInt16(3)
            case .status:
                return UInt16(4)
            case .ping:
                return UInt16(5)
            case .shutdown:
                return UInt16(6)
            case .query:
                return UInt16(7)
            case .coreinfo:
                return UInt16(8)
            case .os_capabilities:
                return UInt16(9)
            case .available_commands:
                return UInt16(10)
            case .ethertux_profile:
                return UInt16(11)
            case .ethercat_profile:
                return UInt16(12)
            case .tuxrt_profile:
                return UInt16(13)
            case .bench:
                return UInt16(14)

    def write_to(self, mut writer: Some[Writer]):
        writer.write("corert_cmd({})".format(self.code()))


enum CorertProfile(Equatable, ImplicitlyCopyable, Writable):
    """Perfil de rendimiento solicitado al broker de núcleos."""

    case none
    case low_latency
    case throughput

    def code(self) -> UInt32:
        """Código numérico del perfil."""
        match self:
            case .none:
                return UInt32(0)
            case .low_latency:
                return UInt32(1)
            case .throughput:
                return UInt32(2)

    def write_to(self, mut writer: Some[Writer]):
        match self:
            case .none:
                writer.write("none")
            case .low_latency:
                writer.write("low_latency")
            case .throughput:
                writer.write("throughput")


enum CorertState(Equatable, ImplicitlyCopyable, Writable):
    """Estado agregado del broker."""

    case off
    case ok
    case degraded

    def code(self) -> UInt32:
        """Código numérico del estado."""
        match self:
            case .off:
                return UInt32(0)
            case .ok:
                return UInt32(1)
            case .degraded:
                return UInt32(2)

    def write_to(self, mut writer: Some[Writer]):
        match self:
            case .off:
                writer.write("off")
            case .ok:
                writer.write("ok")
            case .degraded:
                writer.write("degraded")


enum CorertCoreState(Equatable, ImplicitlyCopyable, Writable):
    """Estado de un núcleo según `COREINFO`."""

    case free
    case used
    case housekeeping

    def code(self) -> UInt32:
        """Código numérico del estado del núcleo."""
        match self:
            case .free:
                return UInt32(0)
            case .used:
                return UInt32(1)
            case .housekeeping:
                return UInt32(2)

    def write_to(self, mut writer: Some[Writer]):
        match self:
            case .free:
                writer.write("free")
            case .used:
                writer.write("used")
            case .housekeeping:
                writer.write("housekeeping")


enum CorertError(Equatable, ImplicitlyCopyable, Writable):
    """Códigos de error del protocolo TuxCoreRT."""

    case ok
    case proto
    case version
    case invalid
    case notsup
    case perm
    case busy
    case io
    case notfound
    case internal

    def code(self) -> Int:
        """Código negativo compatible con `tuxcorertd_err_t`."""
        match self:
            case .ok:
                return 0
            case .proto:
                return -1
            case .version:
                return -2
            case .invalid:
                return -3
            case .notsup:
                return -4
            case .perm:
                return -5
            case .busy:
                return -6
            case .io:
                return -7
            case .notfound:
                return -8
            case .internal:
                return -9

    def write_to(self, mut writer: Some[Writer]):
        writer.write("corert_err({})".format(self.code()))


def _to_raw32(value: Int) -> UInt32:
    var v = value
    if v < 0:
        v += 1 << 32
    return UInt32(v)


def _from_raw32(raw: UInt32) -> Int:
    var v = Int(raw)
    if v > 0x7FFFFFFF:
        v -= 1 << 32
    return v


@fieldwise_init
struct CorertMsg(Movable):
    """Mensaje POD de 704 bytes del protocolo TuxCoreRT v0.1."""

    var magic: UInt32
    var version: UInt16
    var cmd: UInt16
    var seq: UInt32
    var status: Int
    var profile: UInt32
    var session: UInt32
    var flags: UInt32
    var pid: Int
    var state: UInt32
    var n_cpus: UInt32
    var cpus: Array[UInt32, CORERT_MAX_CPUS]
    var text: Array[UInt8, CORERT_TEXT_LEN]
    var os_id: UInt32
    var os_version_major: UInt32
    var os_version_minor: UInt32
    var supported_features: UInt32
    var compatibility_level: UInt32
    var limitations: UInt32


def corert_msg_init(cmd: CorertCmd) -> CorertMsg:
    """Construye un mensaje con cabecera válida y campos a cero."""
    return CorertMsg(
        magic=CORERT_PROTO_MAGIC,
        version=CORERT_PROTO_VERSION,
        cmd=cmd.code(),
        seq=UInt32(0),
        status=0,
        profile=UInt32(0),
        session=UInt32(0),
        flags=UInt32(0),
        pid=0,
        state=UInt32(0),
        n_cpus=UInt32(0),
        cpus=Array[UInt32, CORERT_MAX_CPUS](fill=UInt32(0)),
        text=Array[UInt8, CORERT_TEXT_LEN](fill=UInt8(0)),
        os_id=UInt32(0),
        os_version_major=UInt32(0),
        os_version_minor=UInt32(0),
        supported_features=UInt32(0),
        compatibility_level=UInt32(0),
        limitations=UInt32(0),
    )


def corert_msg_valid(msg: CorertMsg) -> Bool:
    """Valida magic, versión y rango de `n_cpus`."""
    if msg.magic != CORERT_PROTO_MAGIC:
        return False
    if msg.version != CORERT_PROTO_VERSION:
        return False
    return Int(msg.n_cpus) <= CORERT_MAX_CPUS


def corert_msg_set_text(mut msg: CorertMsg, value: String):
    """Copia `value` en `text` (truncando a 127 bytes) y termina en NUL."""
    for i in range(CORERT_TEXT_LEN):
        msg.text[i] = UInt8(0)
    var bytes = value.as_bytes()
    var n = len(bytes)
    var limit = CORERT_TEXT_LEN - 1
    if n > limit:
        n = limit
    for i in range(n):
        msg.text[i] = UInt8(bytes[i])


def corert_msg_encode(msg: CorertMsg, dst: MutPointer[UInt8, _]) -> Int:
    """Serializa el mensaje en layout POD de 704 bytes."""
    write_u32_le(dst, 0, msg.magic)
    write_u16_le(dst, 4, msg.version)
    write_u16_le(dst, 6, msg.cmd)
    write_u32_le(dst, 8, msg.seq)
    write_u32_le(dst, 12, _to_raw32(msg.status))
    write_u32_le(dst, 16, msg.profile)
    write_u32_le(dst, 20, msg.session)
    write_u32_le(dst, 24, msg.flags)
    write_u32_le(dst, 28, _to_raw32(msg.pid))
    write_u32_le(dst, 32, msg.state)
    write_u32_le(dst, 36, msg.n_cpus)
    # Todos los objetivos soportados son little-endian: el layout en memoria de
    # `cpus`/`text` coincide con el wire, así que se copian en bloque.
    unsafe_memcpy(
        dest=dst.unsafe_offset(40),
        src=msg.cpus.unsafe_ptr().unsafe_bitcast[UInt8](),
        count=CORERT_MAX_CPUS * 4,
    )
    unsafe_memcpy(
        dest=dst.unsafe_offset(552),
        src=msg.text.unsafe_ptr().unsafe_bitcast[UInt8](),
        count=CORERT_TEXT_LEN,
    )
    write_u32_le(dst, 680, msg.os_id)
    write_u32_le(dst, 684, msg.os_version_major)
    write_u32_le(dst, 688, msg.os_version_minor)
    write_u32_le(dst, 692, msg.supported_features)
    write_u32_le(dst, 696, msg.compatibility_level)
    write_u32_le(dst, 700, msg.limitations)
    return CORERT_MSG_BYTES


def corert_msg_decode(
    src: ImmPointer[UInt8, _], length: Int
) raises HalError -> CorertMsg:
    """Deserializa y valida un mensaje de 704 bytes."""
    if length < CORERT_MSG_BYTES:
        raise HalError(
            kind=HalErrorKind.invalid_argument,
            detail="mensaje corert truncado",
            device=-1,
        )
    var cpus = Array[UInt32, CORERT_MAX_CPUS](fill=UInt32(0))
    unsafe_memcpy(
        dest=cpus.unsafe_ptr().unsafe_bitcast[UInt8](),
        src=src.unsafe_offset(40),
        count=CORERT_MAX_CPUS * 4,
    )
    var text = Array[UInt8, CORERT_TEXT_LEN](fill=UInt8(0))
    unsafe_memcpy(
        dest=text.unsafe_ptr(),
        src=src.unsafe_offset(552),
        count=CORERT_TEXT_LEN,
    )
    var msg = CorertMsg(
        magic=read_u32_le(src, 0),
        version=read_u16_le(src, 4),
        cmd=read_u16_le(src, 6),
        seq=read_u32_le(src, 8),
        status=_from_raw32(read_u32_le(src, 12)),
        profile=read_u32_le(src, 16),
        session=read_u32_le(src, 20),
        flags=read_u32_le(src, 24),
        pid=_from_raw32(read_u32_le(src, 28)),
        state=read_u32_le(src, 32),
        n_cpus=read_u32_le(src, 36),
        cpus=cpus^,
        text=text^,
        os_id=read_u32_le(src, 680),
        os_version_major=read_u32_le(src, 684),
        os_version_minor=read_u32_le(src, 688),
        supported_features=read_u32_le(src, 692),
        compatibility_level=read_u32_le(src, 696),
        limitations=read_u32_le(src, 700),
    )
    if not corert_msg_valid(msg):
        raise HalError(
            kind=HalErrorKind.device_fault,
            detail="mensaje corert inválido (magic/version/n_cpus)",
            device=-1,
        )
    return msg^


def corert_msg_send(fd: Int32, msg: CorertMsg) -> Bool:
    """Serializa `msg` (704 B) y lo escribe completo en el descriptor `fd`."""
    var buf = unsafe_stack_allocation[CORERT_MSG_BYTES, UInt8]()
    _ = corert_msg_encode(msg, buf)
    return write_all(fd, buf.as_imm(), CORERT_MSG_BYTES)


def corert_response_init(cmd: UInt16) -> CorertMsg:
    """Crea una respuesta con cabecera válida y `cmd` explícito."""
    var msg = corert_msg_init(CorertCmd.hello)
    msg.cmd = cmd
    return msg^


def corert_ok_response() -> CorertMsg:
    """Respuesta `RSP_OK` vacía."""
    return corert_response_init(CORERT_RSP_OK)


def corert_error_response(status: Int, text: String) -> CorertMsg:
    """Respuesta `RSP_ERROR` con código de error y texto legible."""
    var msg = corert_response_init(CORERT_RSP_ERROR)
    msg.status = status
    corert_msg_set_text(msg, text)
    return msg^


def corert_cmd_from_code(code: UInt16) -> Optional[CorertCmd]:
    """Traduce el código de wire de un comando a `CorertCmd`."""
    if code == UInt16(1):
        return CorertCmd.hello
    if code == UInt16(2):
        return CorertCmd.acquire
    if code == UInt16(3):
        return CorertCmd.release
    if code == UInt16(4):
        return CorertCmd.status
    if code == UInt16(5):
        return CorertCmd.ping
    if code == UInt16(6):
        return CorertCmd.shutdown
    if code == UInt16(7):
        return CorertCmd.query
    if code == UInt16(8):
        return CorertCmd.coreinfo
    if code == UInt16(9):
        return CorertCmd.os_capabilities
    if code == UInt16(10):
        return CorertCmd.available_commands
    if code == UInt16(11):
        return CorertCmd.ethertux_profile
    if code == UInt16(12):
        return CorertCmd.ethercat_profile
    if code == UInt16(13):
        return CorertCmd.tuxrt_profile
    if code == UInt16(14):
        return CorertCmd.bench
    return None


def corert_text_from_msg(msg: CorertMsg) -> String:
    """Extrae el texto NUL-terminado del campo `text` del mensaje."""
    try:
        var raw = String(from_utf8=Span[UInt8](msg.text))
        var parts = raw.split("\0")
        if len(parts) > 0:
            return String(parts[0])
        return String("")
    except:
        var out = String("")
        for i in range(CORERT_TEXT_LEN):
            var b = Int(msg.text[i])
            if b == 0:
                break
            if b < 128:
                out += chr(b)
        return out^


def corert_set_text_from_app_name(
    mut msg: CorertMsg, name: Array[UInt8, CORERT_APP_NAME_LEN]
):
    """Copia un nombre de aplicación fijo a `msg.text` (con NUL final)."""
    for i in range(CORERT_TEXT_LEN):
        msg.text[i] = UInt8(0)
    for i in range(CORERT_APP_NAME_LEN):
        if name[i] == 0:
            break
        msg.text[i] = name[i]


def corert_set_text_from_detail(
    mut msg: CorertMsg, detail: Array[UInt8, CORERT_TEXT_LEN]
):
    """Copia un detalle fijo de 128 bytes a `msg.text`."""
    for i in range(CORERT_TEXT_LEN):
        msg.text[i] = detail[i]
    msg.text[CORERT_TEXT_LEN - 1] = UInt8(0)


def corert_app_name_from_msg(
    msg: CorertMsg,
) -> Array[UInt8, CORERT_APP_NAME_LEN]:
    """Extrae el nombre de aplicación de `msg.text` (máx. 63 bytes + NUL)."""
    var out = Array[UInt8, CORERT_APP_NAME_LEN](fill=UInt8(0))
    for i in range(CORERT_APP_NAME_LEN - 1):
        var b = msg.text[i]
        if b == 0:
            break
        out[i] = b
    return out^


def corert_set_app_name_from_string(
    mut dst: Array[UInt8, CORERT_APP_NAME_LEN], value: String
):
    """Copia `value` a un nombre de aplicación fijo, truncando a 63 bytes."""
    for i in range(CORERT_APP_NAME_LEN):
        dst[i] = UInt8(0)
    var bytes = value.as_bytes()
    var n = len(bytes)
    if n > CORERT_APP_NAME_LEN - 1:
        n = CORERT_APP_NAME_LEN - 1
    for i in range(n):
        dst[i] = UInt8(bytes[i])


def corert_set_detail_from_string(
    mut dst: Array[UInt8, CORERT_TEXT_LEN], value: String
):
    """Copia `value` a un detalle fijo, truncando a 127 bytes + NUL."""
    for i in range(CORERT_TEXT_LEN):
        dst[i] = UInt8(0)
    var bytes = value.as_bytes()
    var n = len(bytes)
    if n > CORERT_TEXT_LEN - 1:
        n = CORERT_TEXT_LEN - 1
    for i in range(n):
        dst[i] = UInt8(bytes[i])


def corert_app_name_to_string(
    name: Array[UInt8, CORERT_APP_NAME_LEN]
) -> String:
    """Convierte un nombre de aplicación fijo a `String` (best-effort)."""
    try:
        var raw = String(from_utf8=Span[UInt8](name))
        var parts = raw.split("\0")
        if len(parts) > 0:
            return String(parts[0])
        return String("")
    except:
        var out = String("")
        for i in range(CORERT_APP_NAME_LEN):
            var b = Int(name[i])
            if b == 0:
                break
            if b < 128:
                out += chr(b)
        return out^


def corert_detail_to_string(detail: Array[UInt8, CORERT_TEXT_LEN]) -> String:
    """Convierte un detalle fijo de 128 bytes a `String` (best-effort)."""
    try:
        var raw = String(from_utf8=Span[UInt8](detail))
        var parts = raw.split("\0")
        if len(parts) > 0:
            return String(parts[0])
        return String("")
    except:
        var out = String("")
        for i in range(CORERT_TEXT_LEN):
            var b = Int(detail[i])
            if b == 0:
                break
            if b < 128:
                out += chr(b)
        return out^


def corert_profile_name(code: UInt32) -> String:
    """Nombre legible de un perfil base del protocolo."""
    if code == CorertProfile.low_latency.code():
        return String("low-latency")
    if code == CorertProfile.throughput.code():
        return String("throughput")
    return String("none")


def corert_state_name(code: UInt32) -> String:
    """Nombre legible de un estado agregado del broker."""
    if code == CorertState.ok.code():
        return String("OK")
    if code == CorertState.degraded.code():
        return String("DEGRADED")
    return String("OFF")


def corert_core_state_name(code: UInt32) -> String:
    """Nombre legible del estado de uso de un núcleo."""
    if code == CorertCoreState.free.code():
        return String("FREE")
    if code == CorertCoreState.used.code():
        return String("USED")
    if code == CorertCoreState.housekeeping.code():
        return String("HOUSEKEEPING")
    return String("?")


def corert_socket_path() -> String:
    """Primera ruta de socket TuxCoreRT existente (vacía si ninguna)."""
    if path_exists(CORERT_SOCKET_PATH_PRIMARY):
        return String(CORERT_SOCKET_PATH_PRIMARY)
    if path_exists(CORERT_SOCKET_PATH_VAR):
        return String(CORERT_SOCKET_PATH_VAR)
    if path_exists(CORERT_SOCKET_PATH_TMP):
        return String(CORERT_SOCKET_PATH_TMP)
    return String("")


def corert_available() -> Bool:
    """True si existe algún socket de `tuxcorertd` en el sistema."""
    return corert_socket_path().byte_length() > 0


def corert_strerror(status: Int) -> String:
    """Descripción legible de un código de error del protocolo."""
    if status == 0:
        return String("ok")
    if status == -1:
        return String("error de protocolo")
    if status == -2:
        return String("versión no soportada")
    if status == -3:
        return String("argumento inválido")
    if status == -4:
        return String("operación no soportada")
    if status == -5:
        return String("permiso denegado")
    if status == -6:
        return String("recurso ocupado")
    if status == -7:
        return String("error de E/S")
    if status == -8:
        return String("núcleo no encontrado")
    return String("error interno")


def _kind_for_status(status: Int) -> HalErrorKind:
    if status == -2 or status == -4:
        return HalErrorKind.not_supported
    if status == -3:
        return HalErrorKind.invalid_argument
    if status == -8:
        return HalErrorKind.not_found
    if status == -6:
        return HalErrorKind.timeout
    return HalErrorKind.device_fault


@fieldwise_init
struct CorertCoreTopology(Copyable, Movable):
    """Topología SMT, estado y banderas de un núcleo (`COREINFO`)."""

    var cpu: UInt32
    var uid: UInt32
    var n_siblings: UInt32
    var siblings: Array[UInt32, CORERT_MAX_CPUS]
    var state: UInt32
    var flags: UInt32
    var profile: UInt32
    var pid: Int
    var session: UInt32


def corert_parse_core_topology(
    resp: CorertMsg,
) raises HalError -> CorertCoreTopology:
    """Decodifica la respuesta `COREINFO` en `CorertCoreTopology`."""
    if resp.cmd == CORERT_RSP_ERROR or resp.status != 0:
        raise HalError(
            kind=_kind_for_status(resp.status),
            detail=corert_strerror(resp.status),
            device=-1,
        )
    if Int(resp.n_cpus) < 3:
        raise HalError(
            kind=HalErrorKind.device_fault,
            detail="COREINFO sin topología SMT",
            device=-1,
        )
    var ns = resp.cpus[2]
    var count = Int(ns)
    if count > CORERT_MAX_CPUS - 3:
        count = CORERT_MAX_CPUS - 3
    var siblings = Array[UInt32, CORERT_MAX_CPUS](fill=UInt32(0))
    for i in range(count):
        siblings[i] = resp.cpus[3 + i]
    return CorertCoreTopology(
        cpu=resp.cpus[0],
        uid=resp.cpus[1],
        n_siblings=ns,
        siblings=siblings^,
        state=resp.state,
        flags=resp.flags,
        profile=resp.profile,
        pid=resp.pid,
        session=resp.session,
    )


struct CorertClient(Movable):
    """Cliente UDS del broker de núcleos TuxCoreRT (mensajes de 704 B)."""

    var fd: Int32
    var session: UInt32
    var profile: UInt32
    var state: UInt32
    var connected: Bool

    def __init__(out self):
        self.fd = Int32(-1)
        self.session = UInt32(0)
        self.profile = UInt32(0)
        self.state = UInt32(0)
        self.connected = False

    def connect(mut self, path: String = "") raises HalError:
        """Conecta al socket UDS de `tuxcorertd`.

        Si `path` está vacío o es la ruta primaria inexistente, descubre el
        socket en `/run`, `/var/run` o `/tmp`.
        """
        if self.connected:
            raise HalError(
                kind=HalErrorKind.invalid_argument,
                detail="cliente corert ya conectado",
                device=-1,
            )
        var chosen = path
        if chosen.byte_length() == 0:
            chosen = corert_socket_path()
        elif chosen == CORERT_SOCKET_PATH_PRIMARY and not path_exists(chosen):
            chosen = corert_socket_path()
        if chosen.byte_length() == 0:
            raise HalError(
                kind=HalErrorKind.not_found,
                detail="socket corert no encontrado",
                device=-1,
            )
        var sock = connect_unix(chosen)
        self.fd = sock
        self.connected = True

    def _write_all(
        mut self, data: ImmPointer[UInt8, _], n: Int
    ) raises HalError:
        var done = 0
        while done < n:
            var chunk = external_call["write", Int64](
                c_int(self.fd),
                data.unsafe_offset(done),
                c_size_t(n - done),
            )
            if chunk <= 0:
                raise HalError(
                    kind=HalErrorKind.device_fault,
                    detail="write UDS corert falló",
                    device=-1,
                )
            done += Int(chunk)

    def _read_all(mut self, dst: MutPointer[UInt8, _], n: Int) raises HalError:
        var done = 0
        while done < n:
            var chunk = external_call["read", Int64](
                c_int(self.fd),
                dst.unsafe_offset(done),
                c_size_t(n - done),
            )
            if chunk <= 0:
                raise HalError(
                    kind=HalErrorKind.device_fault,
                    detail="read UDS corert falló",
                    device=-1,
                )
            done += Int(chunk)

    def transact(mut self, req: CorertMsg) raises HalError -> CorertMsg:
        """Envía una petición y devuelve la respuesta deserializada."""
        if not self.connected:
            raise HalError(
                kind=HalErrorKind.invalid_argument,
                detail="cliente corert no conectado",
                device=-1,
            )
        var out = unsafe_stack_allocation[CORERT_MSG_BYTES, UInt8]()
        _ = corert_msg_encode(req, out)
        self._write_all(out.as_imm(), CORERT_MSG_BYTES)
        var inp = unsafe_stack_allocation[CORERT_MSG_BYTES, UInt8]()
        self._read_all(inp, CORERT_MSG_BYTES)
        return corert_msg_decode(inp.as_imm(), CORERT_MSG_BYTES)

    def acquire(
        mut self,
        profile: CorertProfile,
        app_name: String,
        cpus: ImmPointer[UInt32, _],
        n_cpus: Int,
    ) raises HalError -> CorertMsg:
        """Solicita un lease de `n_cpus` núcleos con el perfil indicado."""
        if n_cpus < 0 or n_cpus > CORERT_MAX_CPUS:
            raise HalError(
                kind=HalErrorKind.invalid_argument,
                detail="n_cpus fuera de rango",
                device=-1,
            )
        var req = corert_msg_init(CorertCmd.acquire)
        var prof = profile
        if prof == CorertProfile.none:
            prof = CorertProfile.low_latency
        req.profile = prof.code()
        req.pid = Int(Int32(external_call["getpid", c_int]()))
        req.n_cpus = UInt32(n_cpus)
        for i in range(n_cpus):
            req.cpus[i] = cpus.unsafe_load(i)
        corert_msg_set_text(req, app_name)
        var resp = self.transact(req)
        if resp.cmd == CORERT_RSP_ERROR or resp.status != 0:
            raise HalError(
                kind=_kind_for_status(resp.status),
                detail=corert_strerror(resp.status),
                device=-1,
            )
        self.session = resp.session
        self.profile = resp.profile
        self.state = resp.state
        return resp^

    def restore_kernel(mut self) raises HalError -> CorertMsg:
        """Libera el lease activo (restaura el estado de núcleos del kernel)."""
        var req = corert_msg_init(CorertCmd.release)
        req.session = self.session
        var resp = self.transact(req)
        if resp.cmd == CORERT_RSP_ERROR or resp.status != 0:
            raise HalError(
                kind=_kind_for_status(resp.status),
                detail=corert_strerror(resp.status),
                device=-1,
            )
        self.session = UInt32(0)
        self.profile = UInt32(0)
        return resp^

    def status(mut self) raises HalError -> CorertMsg:
        """Consulta el estado agregado del broker."""
        return self.transact(corert_msg_init(CorertCmd.status))

    def query(mut self) raises HalError -> CorertMsg:
        """Consulta los núcleos libres (`CORERT_RSP_CORES`)."""
        return self.transact(corert_msg_init(CorertCmd.query))

    def core_info(mut self, cpu: UInt32) raises HalError -> CorertMsg:
        """Consulta el detalle de un núcleo (`COREINFO`)."""
        var req = corert_msg_init(CorertCmd.coreinfo)
        req.cpus[0] = cpu
        req.n_cpus = UInt32(1)
        return self.transact(req)

    def core_topology(
        mut self, cpu: UInt32
    ) raises HalError -> CorertCoreTopology:
        """Consulta `COREINFO` y extrae hermanos SMT, estado y banderas."""
        var resp = self.core_info(cpu)
        return corert_parse_core_topology(resp)

    def disconnect(mut self):
        """Libera el lease best-effort y cierra el socket."""
        if self.connected and self.session != UInt32(0):
            try:
                _ = self.restore_kernel()
            except:
                pass
        if self.connected:
            _ = external_call["close", c_int](c_int(self.fd))
        self.fd = Int32(-1)
        self.session = UInt32(0)
        self.profile = UInt32(0)
        self.state = UInt32(0)
        self.connected = False
