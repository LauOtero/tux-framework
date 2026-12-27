"""Pruebas del protocolo UDS TuxCoreRT v0.1 y de `CorertSession`."""

from std.collections import Array
from std.testing import TestSuite, assert_equal, assert_false, assert_true

from tux_framework.ipc.corert import (
    CORERT_APP_NAME_LEN,
    CORERT_COREFLAG_ISOLATABLE,
    CORERT_COREFLAG_SMT,
    CORERT_FLAG_FORCE,
    CORERT_MAX_CPUS,
    CORERT_MSG_BYTES,
    CORERT_PROTO_MAGIC,
    CORERT_PROTO_VERSION,
    CORERT_RSP_BENCH,
    CORERT_RSP_COMMAND_LIST,
    CORERT_RSP_CORES,
    CORERT_RSP_ERROR,
    CORERT_RSP_OK,
    CORERT_RSP_OS_CAPABILITIES,
    CORERT_RSP_STATUS,
    CORERT_SOCKET_PATH_PRIMARY,
    CORERT_SOCKET_PATH_TMP,
    CORERT_SOCKET_PATH_VAR,
    CORERT_TEXT_LEN,
    CorertClient,
    CorertCmd,
    CorertCoreState,
    CorertError,
    CorertProfile,
    CorertState,
    corert_msg_decode,
    corert_msg_encode,
    corert_msg_init,
    corert_msg_set_text,
    corert_msg_valid,
    corert_parse_core_topology,
    corert_strerror,
    corert_app_name_to_string,
    corert_cmd_from_code,
    corert_core_state_name,
    corert_error_response,
    corert_ok_response,
    corert_profile_name,
    corert_set_app_name_from_string,
    corert_state_name,
    corert_text_from_msg,
)
from tux_framework.rt.corert import CorertSession
from tux_framework.ipc.uds_client import connect_unix
from tux_framework.ipc.uds_server import (
    accept_client,
    build_listen_socket,
    close_fd,
    get_peer_credentials,
    unlink_path,
)


def test_corert_protocol_constants_and_enums() raises:
    assert_equal(CORERT_PROTO_MAGIC, UInt32(0x54585244))
    assert_equal(CORERT_PROTO_VERSION, UInt16(0x0004))
    assert_equal(CORERT_MSG_BYTES, 704)
    assert_equal(CORERT_MAX_CPUS, 128)
    assert_equal(CORERT_TEXT_LEN, 128)
    assert_equal(CORERT_APP_NAME_LEN, 64)
    assert_equal(CORERT_RSP_OK, UInt16(128))
    assert_equal(CORERT_RSP_ERROR, UInt16(129))
    assert_equal(CORERT_RSP_STATUS, UInt16(130))
    assert_equal(CORERT_RSP_CORES, UInt16(131))
    assert_equal(CORERT_RSP_OS_CAPABILITIES, UInt16(132))
    assert_equal(CORERT_RSP_BENCH, UInt16(134))
    assert_equal(CORERT_RSP_COMMAND_LIST, UInt16(135))
    assert_equal(CORERT_FLAG_FORCE, UInt32(1))
    assert_equal(CORERT_COREFLAG_ISOLATABLE, UInt32(2))
    assert_equal(CORERT_COREFLAG_SMT, UInt32(4))
    assert_equal(CORERT_SOCKET_PATH_PRIMARY, String("/run/tuxcorertd.sock"))
    assert_equal(CORERT_SOCKET_PATH_VAR, String("/var/run/tuxcorertd.sock"))
    assert_equal(CORERT_SOCKET_PATH_TMP, String("/tmp/tuxcorertd.sock"))
    assert_equal(CorertCmd.hello.code(), UInt16(1))
    assert_equal(CorertCmd.acquire.code(), UInt16(2))
    assert_equal(CorertCmd.release.code(), UInt16(3))
    assert_equal(CorertCmd.query.code(), UInt16(7))
    assert_equal(CorertCmd.coreinfo.code(), UInt16(8))
    assert_equal(CorertCmd.os_capabilities.code(), UInt16(9))
    assert_equal(CorertCmd.available_commands.code(), UInt16(10))
    assert_equal(CorertCmd.ethertux_profile.code(), UInt16(11))
    assert_equal(CorertCmd.ethercat_profile.code(), UInt16(12))
    assert_equal(CorertCmd.tuxrt_profile.code(), UInt16(13))
    assert_equal(CorertCmd.bench.code(), UInt16(14))
    assert_equal(CorertProfile.none.code(), UInt32(0))
    assert_equal(CorertProfile.low_latency.code(), UInt32(1))
    assert_equal(CorertProfile.throughput.code(), UInt32(2))
    assert_equal(CorertState.off.code(), UInt32(0))
    assert_equal(CorertState.ok.code(), UInt32(1))
    assert_equal(CorertState.degraded.code(), UInt32(2))
    assert_equal(CorertCoreState.free.code(), UInt32(0))
    assert_equal(CorertCoreState.used.code(), UInt32(1))
    assert_equal(CorertCoreState.housekeeping.code(), UInt32(2))
    assert_equal(CorertError.ok.code(), 0)
    assert_equal(CorertError.version.code(), -2)
    assert_equal(CorertError.busy.code(), -6)
    assert_equal(CorertError.internal.code(), -9)
    assert_equal(corert_strerror(0), String("ok"))
    assert_equal(corert_strerror(-2), String("versión no soportada"))
    assert_equal(corert_strerror(-6), String("recurso ocupado"))


def test_corert_msg_roundtrip_and_validation() raises:
    var req = corert_msg_init(CorertCmd.acquire)
    req.seq = UInt32(7)
    req.profile = CorertProfile.low_latency.code()
    req.session = UInt32(42)
    req.flags = CORERT_FLAG_FORCE
    req.pid = 1234
    req.state = CorertState.ok.code()
    req.n_cpus = UInt32(2)
    req.cpus[0] = UInt32(14)
    req.cpus[1] = UInt32(15)
    req.os_id = UInt32(1)
    req.os_version_major = UInt32(6)
    req.os_version_minor = UInt32(8)
    req.supported_features = UInt32(0x0F)
    req.compatibility_level = UInt32(3)
    req.limitations = UInt32(2)
    corert_msg_set_text(req, String("app"))
    var buf = Array[UInt8, CORERT_MSG_BYTES](fill=UInt8(0))
    assert_equal(corert_msg_encode(req, buf.unsafe_ptr()), 704)
    var dec = corert_msg_decode(buf.unsafe_ptr().as_imm(), 704)
    assert_equal(dec.magic, CORERT_PROTO_MAGIC)
    assert_equal(dec.version, CORERT_PROTO_VERSION)
    assert_equal(dec.cmd, CorertCmd.acquire.code())
    assert_equal(dec.seq, UInt32(7))
    assert_equal(dec.profile, UInt32(1))
    assert_equal(dec.session, UInt32(42))
    assert_equal(dec.flags, CORERT_FLAG_FORCE)
    assert_equal(dec.pid, 1234)
    assert_equal(dec.state, UInt32(1))
    assert_equal(dec.n_cpus, UInt32(2))
    assert_equal(dec.cpus[0], UInt32(14))
    assert_equal(dec.cpus[1], UInt32(15))
    assert_equal(dec.os_id, UInt32(1))
    assert_equal(dec.os_version_major, UInt32(6))
    assert_equal(dec.os_version_minor, UInt32(8))
    assert_equal(dec.supported_features, UInt32(0x0F))
    assert_equal(dec.compatibility_level, UInt32(3))
    assert_equal(dec.limitations, UInt32(2))
    # Texto NUL-terminado.
    assert_equal(dec.text[0], UInt8(97))
    assert_equal(dec.text[2], UInt8(112))
    assert_equal(dec.text[3], UInt8(0))
    assert_equal(dec.text[127], UInt8(0))
    assert_true(corert_msg_valid(dec))
    # Validación de cabecera y truncado.
    dec.version = UInt16(0x0002)
    assert_false(corert_msg_valid(dec))
    dec.version = CORERT_PROTO_VERSION
    dec.n_cpus = UInt32(CORERT_MAX_CPUS + 1)
    assert_false(corert_msg_valid(dec))
    var truncated = False
    try:
        _ = corert_msg_decode(buf.unsafe_ptr().as_imm(), 680)
    except:
        truncated = True
    assert_true(truncated)


def test_corert_core_topology_parse() raises:
    # COREINFO: cpus[2]=nº hermanos SMT, cpus[3..]=índices, cpus[1]=UID dueño.
    var info = corert_msg_init(CorertCmd.coreinfo)
    info.cmd = CORERT_RSP_CORES
    info.cpus[0] = UInt32(14)
    info.cpus[1] = UInt32(1000)
    info.cpus[2] = UInt32(2)
    info.cpus[3] = UInt32(14)
    info.cpus[4] = UInt32(15)
    info.n_cpus = UInt32(5)
    info.state = CorertCoreState.used.code()
    info.flags = CORERT_COREFLAG_ISOLATABLE | CORERT_COREFLAG_SMT
    info.profile = CorertProfile.low_latency.code()
    info.pid = 4321
    info.session = UInt32(9)
    var topo = corert_parse_core_topology(info)
    assert_equal(topo.cpu, UInt32(14))
    assert_equal(topo.uid, UInt32(1000))
    assert_equal(topo.n_siblings, UInt32(2))
    assert_equal(topo.siblings[0], UInt32(14))
    assert_equal(topo.siblings[1], UInt32(15))
    assert_equal(topo.state, UInt32(1))
    assert_equal(topo.flags, UInt32(6))
    assert_equal(topo.profile, UInt32(1))
    assert_equal(topo.pid, 4321)
    assert_equal(topo.session, UInt32(9))
    # Respuesta de error y topología incompleta.
    var err = corert_msg_init(CorertCmd.coreinfo)
    err.cmd = CORERT_RSP_ERROR
    err.status = -3
    var raised = False
    try:
        _ = corert_parse_core_topology(err)
    except:
        raised = True
    assert_true(raised)
    var incomplete = corert_msg_init(CorertCmd.coreinfo)
    incomplete.cmd = CORERT_RSP_CORES
    incomplete.n_cpus = UInt32(2)
    raised = False
    try:
        _ = corert_parse_core_topology(incomplete)
    except:
        raised = True
    assert_true(raised)


def test_corert_protocol_helpers() raises:
    var ok = corert_ok_response()
    assert_equal(ok.cmd, CORERT_RSP_OK)
    var err = corert_error_response(-3, String("arg"))
    assert_equal(err.cmd, CORERT_RSP_ERROR)
    assert_equal(err.status, -3)
    assert_equal(corert_text_from_msg(err), String("arg"))
    var cmd_opt = corert_cmd_from_code(UInt16(5))
    if case .some(cmd) = cmd_opt:
        assert_equal(cmd, CorertCmd.ping)
    else:
        assert_true(False)
    var unknown = corert_cmd_from_code(UInt16(99))
    if case .none = unknown:
        pass
    else:
        assert_true(False)
    var app = Array[UInt8, CORERT_APP_NAME_LEN](fill=UInt8(0))
    corert_set_app_name_from_string(app, String("app-x"))
    assert_equal(corert_app_name_to_string(app), String("app-x"))
    assert_equal(corert_profile_name(UInt32(1)), String("low-latency"))
    assert_equal(corert_state_name(UInt32(2)), String("DEGRADED"))
    assert_equal(corert_core_state_name(UInt32(2)), String("HOUSEKEEPING"))


def test_uds_server_listen_accept_and_credentials() raises:
    var path = String("/tmp/tux_framework_uds_srv_test.sock")
    var lfd = build_listen_socket(path, 8, 432)
    assert_true(lfd >= 0)
    var cfd = connect_unix(path)
    var afd = accept_client(lfd)
    assert_true(afd >= 0)
    var cred = get_peer_credentials(afd)
    assert_true(cred.pid > 0 or cred.uid == UInt32(0))
    close_fd(cfd)
    close_fd(afd)
    close_fd(lfd)
    unlink_path(path)


def test_corert_session_and_client_degrade_without_broker() raises:
    var session = CorertSession()
    assert_false(session.attempted())
    assert_false(session.active())
    assert_equal(session.session(), UInt32(0))
    assert_equal(session.primary_cpu, -1)
    # Broker inexistente: intenta conectar y degrada sin lanzar.
    session.acquire(
        String("/tmp/__tux_framework_corertd_inexistente__.sock"),
        -1,
        True,
        True,
        String("tux-framework-test"),
    )
    assert_true(session.attempted())
    assert_false(session.active())
    assert_equal(session.primary_cpu, -1)
    session.close()
    # Sin aislamiento automático ni core explícito: ni siquiera intenta.
    var disabled = CorertSession()
    disabled.acquire(String(""), -1, True, False)
    assert_false(disabled.attempted())
    assert_false(disabled.active())
    disabled.close()
    # El cliente directo propaga error tipado si el socket no existe.
    var client = CorertClient()
    var raised = False
    try:
        client.connect(String("/tmp/__tux_framework_corertd_inexistente__.sock"))
    except:
        raised = True
    assert_true(raised)
    client.disconnect()


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
