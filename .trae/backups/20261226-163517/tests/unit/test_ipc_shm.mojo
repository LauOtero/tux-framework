"""Pruebas del canal SHM SPSC y del cliente UDS (`tux_framework.ipc`)."""

from std.sys.info import CompilationTarget, size_of
from std.testing import TestSuite, assert_equal, assert_false, assert_true

from contracts.errors import HalError, HalErrorKind
from memory.arena import ArenaAllocator
from tux_framework.ipc.shm_channel import (
    SHM_ABI_VERSION,
    SHM_HEADER_BYTES,
    SHM_MAGIC,
    SHM_PAYLOAD_BYTES,
    SHM_RING_CTRL_BYTES,
    SHM_SLOTS_OFFSET,
    SHM_SLOT_BYTES,
    ShmChannel,
    ShmHeader,
    ShmRingCtrl,
    ShmSlot,
    ShmSlotMeta,
    shm_header_new,
)
from tux_framework.ipc.uds_client import (
    DEFAULT_UDS_PATH,
    SOCKADDR_UN_BYTES,
    UdsClient,
    build_sockaddr_un,
    sol_socket,
)

comptime REGION_BYTES: Int = SHM_SLOTS_OFFSET + 4 * SHM_SLOT_BYTES


def _write_u32(region: MutPointer[UInt8, _], off: Int, value: UInt32):
    region.unsafe_offset(off).unsafe_bitcast[UInt32]().unsafe_store(0, value)


def _init_region(region: MutPointer[UInt8, _], mask: UInt32 = 3):
    for i in range(REGION_BYTES):
        region.unsafe_store(i, UInt8(0))
    _write_u32(region, 0, SHM_MAGIC)
    _write_u32(region, 4, SHM_ABI_VERSION)
    _write_u32(region, 8, mask)
    _write_u32(region, 12, UInt32(SHM_SLOT_BYTES))


def test_shm_abi_sizes_and_header() raises:
    assert_equal(size_of[ShmHeader](), SHM_HEADER_BYTES)
    assert_equal(size_of[ShmRingCtrl](), SHM_RING_CTRL_BYTES)
    assert_equal(size_of[ShmSlot](), SHM_SLOT_BYTES)
    assert_equal(SHM_HEADER_BYTES, 64)
    assert_equal(SHM_RING_CTRL_BYTES, 128)
    assert_equal(SHM_SLOT_BYTES, 1600)
    assert_equal(SHM_PAYLOAD_BYTES, 1536)
    assert_equal(SOCKADDR_UN_BYTES, 110)
    assert_true(sol_socket() == 1 or sol_socket() == 65535)

    var hdr = shm_header_new(UInt32(15), UInt64(2_400_000_000))
    assert_equal(hdr.magic, SHM_MAGIC)
    assert_equal(hdr.abi_version, SHM_ABI_VERSION)
    assert_equal(SHM_ABI_VERSION, UInt32(0x000230))
    assert_equal(hdr.ring_mask, UInt32(15))
    assert_equal(hdr.slot_stride, UInt32(SHM_SLOT_BYTES))
    assert_equal(hdr.tsc_freq_hz, UInt64(2_400_000_000))


def test_shm_channel_validation() raises:
    var arena = ArenaAllocator(capacity=32768, alignment=64)
    var region = arena.allocate(REGION_BYTES, 64)
    _init_region(region)
    var ch = ShmChannel.init_from_region(region)
    assert_equal(ch.capacity(), 4)
    assert_equal(ch.producer_index(), UInt64(0))
    assert_equal(ch.consumer_index(), UInt64(0))
    assert_false(Bool(ch.peek_slot()))

    # Magic inválido.
    _write_u32(region, 0, UInt32(0xDEADBEEF))
    var raised = False
    var kind = HalErrorKind.invalid_argument
    try:
        var bad = ShmChannel.init_from_region(region)
        _ = bad.capacity()
    except HalError as err:
        raised = True
        kind = err.kind
    assert_true(raised)
    assert_true(kind == HalErrorKind.device_fault)

    # Versión no soportada (< 0x000230) y versión superior compatible.
    _write_u32(region, 0, SHM_MAGIC)
    _write_u32(region, 4, UInt32(99))
    raised = False
    try:
        var bad = ShmChannel.init_from_region(region)
        _ = bad.capacity()
    except HalError as err:
        raised = True
        kind = err.kind
    assert_true(raised)
    assert_true(kind == HalErrorKind.not_supported)
    _write_u32(region, 4, UInt32(0x000231))
    var newer = ShmChannel.init_from_region(region)
    assert_equal(newer.capacity(), 4)
    _write_u32(region, 4, SHM_ABI_VERSION)

    # Stride inesperado.
    _write_u32(region, 4, SHM_ABI_VERSION)
    _write_u32(region, 12, UInt32(1024))
    raised = False
    try:
        var bad = ShmChannel.init_from_region(region)
        _ = bad.capacity()
    except HalError as err:
        raised = True
        kind = err.kind
    assert_true(raised)
    assert_true(kind == HalErrorKind.device_fault)

    # ring_mask no power-of-two-minus-one.
    _write_u32(region, 12, UInt32(SHM_SLOT_BYTES))
    _write_u32(region, 8, UInt32(5))
    raised = False
    try:
        var bad = ShmChannel.init_from_region(region)
        _ = bad.capacity()
    except HalError as err:
        raised = True
        kind = err.kind
    assert_true(raised)
    assert_true(kind == HalErrorKind.invalid_argument)


def test_shm_ring_roundtrip_wraparound_and_full() raises:
    var arena = ArenaAllocator(capacity=32768, alignment=64)
    var region = arena.allocate(REGION_BYTES, 64)
    _init_region(region)
    var ch = ShmChannel.init_from_region(region)

    # 6 mensajes en anillo de 4: el índice envuelve (m % 4).
    for m in range(6):
        var t = ch.claim_slot()
        assert_true(Bool(t))
        var ticket = t.value()
        assert_equal(ticket.index, m % 4)
        var payload = List[UInt8](length=8, fill=0)
        for i in range(8):
            payload[i] = UInt8(m * 10 + i)
        var meta = ShmSlotMeta(
            UInt64(1000 + m), UInt32(m), UInt16(8), UInt8(1), UInt8(2)
        )
        ch.write_slot(ticket, meta, payload.unsafe_ptr())
        assert_true(ch.commit_slot())

        var p = ch.peek_slot()
        assert_true(Bool(p))
        var rx = p.value()
        assert_equal(rx.index, m % 4)
        var rm = ch.read_slot_meta(rx)
        assert_equal(rm.seq_num, UInt32(m))
        assert_equal(rm.timestamp_tsc, UInt64(1000 + m))
        assert_equal(rm.payload_len, UInt16(8))
        assert_equal(rm.protocol, UInt8(1))
        assert_equal(rm.priority_or_cmd, UInt8(2))
        var pp = ch.slot_payload_ptr(rx)
        for i in range(8):
            assert_equal(pp.unsafe_load(i), UInt8(m * 10 + i))
        assert_true(ch.release_slot())
        assert_false(Bool(ch.peek_slot()))

    # Llenar sin consumir: la quinta reclamación falla.
    for _ in range(4):
        assert_true(Bool(ch.claim_slot()))
        assert_true(ch.commit_slot())
    assert_false(Bool(ch.claim_slot()))
    assert_true(ch.release_slot())
    assert_true(Bool(ch.claim_slot()))
    assert_true(ch.commit_slot())


def test_shm_slot_payload_bounds() raises:
    var arena = ArenaAllocator(capacity=32768, alignment=64)
    var region = arena.allocate(REGION_BYTES, 64)
    _init_region(region)
    var ch = ShmChannel.init_from_region(region)
    var ticket = ch.claim_slot().value()
    var big = List[UInt8](length=SHM_PAYLOAD_BYTES + 1, fill=0)
    var meta = ShmSlotMeta(UInt64(0), UInt32(0), UInt16(SHM_PAYLOAD_BYTES + 1), UInt8(0), UInt8(0))
    var raised = False
    var kind = HalErrorKind.device_fault
    try:
        ch.write_slot(ticket, meta, big.unsafe_ptr())
    except HalError as err:
        raised = True
        kind = err.kind
    assert_true(raised)
    assert_true(kind == HalErrorKind.invalid_argument)


def test_uds_sockaddr_and_connect_errors() raises:
    var addr = List[UInt8](length=SOCKADDR_UN_BYTES, fill=0)
    var path = String("/tmp/tx")
    var alen = build_sockaddr_un(path, addr.unsafe_ptr())
    assert_equal(alen, Int32(2 + path.byte_length() + 1))
    comptime if CompilationTarget.is_macos():
        assert_equal(addr[0], UInt8(2 + path.byte_length() + 1))
        assert_equal(addr[1], UInt8(1))
    else:
        assert_equal(addr[0], UInt8(1))
        assert_equal(addr[1], UInt8(0))
    assert_equal(addr[2], UInt8(47))  # "/"
    assert_equal(addr[2 + path.byte_length()], UInt8(0))

    var raised = False
    var kind = HalErrorKind.device_fault
    try:
        _ = build_sockaddr_un("", addr.unsafe_ptr())
    except HalError as err:
        raised = True
        kind = err.kind
    assert_true(raised)
    assert_true(kind == HalErrorKind.invalid_argument)

    var long_path = String()
    for _ in range(108):
        long_path += "x"
    raised = False
    try:
        _ = build_sockaddr_un(long_path, addr.unsafe_ptr())
    except HalError as err:
        raised = True
        kind = err.kind
    assert_true(raised)
    assert_true(kind == HalErrorKind.invalid_argument)

    # Conectar a un socket inexistente degrada con error tipado (no aborta).
    raised = False
    try:
        var client = UdsClient.connect("/tmp/tux_framework_no_socket_xyz.sock")
        client.close()
    except HalError as err:
        raised = True
        kind = err.kind
    assert_true(raised)
    assert_true(kind == HalErrorKind.device_fault)

    var idle = UdsClient()
    idle.close()
    idle.close()
    assert_true(DEFAULT_UDS_PATH.byte_length() > 0)


def test_shm_header_heartbeat_and_copy() raises:
    var arena = ArenaAllocator(capacity=32768, alignment=64)
    var region = arena.allocate(REGION_BYTES, 64)
    _init_region(region)
    _write_u32(region, 16, UInt32(2_400_000_000))
    _write_u32(region, 24, UInt32(12345))  # daemon_hb bajo
    _write_u32(region, 32, UInt32(0))      # client_hb
    region.unsafe_store(40, UInt8(1))
    var ch = ShmChannel.init_from_region(region)
    assert_equal(ch.tsc_freq_hz(), UInt64(2_400_000_000))
    assert_equal(ch.slot_stride(), UInt32(SHM_SLOT_BYTES))
    assert_equal(ch.sync_mode(), UInt8(1))
    assert_equal(ch.read_daemon_hb(), UInt64(12345))
    ch.write_client_hb(UInt64(0xAABBCCDDEEFF0011))
    assert_equal(ch.read_daemon_hb(), UInt64(12345))
    assert_equal(
        region.as_imm().unsafe_offset(32).unsafe_bitcast[UInt64]().unsafe_load(0),
        UInt64(0xAABBCCDDEEFF0011),
    )
    # Copia del payload en bloques de 8 B y lectura de vuelta.
    var ticket = ch.claim_slot().value()
    var payload = List[UInt8](length=23, fill=0)
    for i in range(23):
        payload[i] = UInt8((i * 9 + 1) & 0xFF)
    var meta = ShmSlotMeta(UInt64(7), UInt32(3), UInt16(23), UInt8(1), UInt8(0))
    ch.write_slot(ticket, meta, payload.unsafe_ptr())
    _ = ch.commit_slot()
    var rx = ch.peek_slot().value()
    var out = List[UInt8](length=23, fill=0)
    ch.copy_slot_payload(rx, out.unsafe_ptr(), 23)
    for i in range(23):
        assert_equal(out[i], payload[i])
    _ = ch.release_slot()


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
