"""Pruebas del componente compartido `tux-framework-common` (runtime-agnóstico)."""

from std.testing import (
    TestSuite,
    assert_almost_equal,
    assert_equal,
    assert_false,
    assert_true,
)

from memory.arena import ArenaAllocator
from memory.buffer import Buffer
from contracts.capabilities import CapabilitySet, DeviceGraph, empty_device
from contracts.config import Config
from contracts.domain import BackendId, DeviceKind, MemorySpace, MemorySpaceMask
from contracts.errors import HalError, HalErrorKind
from integrity.fec.gf256 import GF_POLY, gf8_exp, gf8_inv, gf8_mul, gf8_muladd_vec
from integrity.fec.reed_solomon import (
    FEC_MODE_LIGHT,
    FEC_MODE_OFF,
    FEC_MODE_ROBUST,
    RS_TILE,
    cauchy_coeff,
    cauchy_table_get,
    fec_overhead_percent,
    rs_decode,
    rs_encode,
    rs_mode_dims,
    rs_verify,
)
from contracts.logging import LogLevel, LogSink, format_log
from contracts.placement import PlacementPolicy, choose_policy


def test_gf256_field_laws() raises:
    assert_equal(GF_POLY, 0x11D)
    # α^8 = 0x1D con el polinomio 0x11D.
    assert_equal(gf8_exp(8), 29)
    assert_equal(gf8_exp(0), 1)
    assert_equal(gf8_mul(2, 2), 4)
    assert_equal(gf8_mul(0, 123), 0)
    assert_equal(gf8_mul(123, 0), 0)
    assert_equal(gf8_inv(0), 0)
    for a in range(1, 256):
        var inv = gf8_inv(UInt8(a))
        assert_equal(gf8_mul(UInt8(a), inv), 1)
    # Conmutatividad y asociatividad en una muestra.
    assert_equal(gf8_mul(37, 91), gf8_mul(91, 37))
    assert_equal(
        gf8_mul(gf8_mul(37, 91), 13), gf8_mul(37, gf8_mul(91, 13))
    )


def _rs_fill(n: Int) -> List[UInt8]:
    var data = List[UInt8](length=n, fill=0)
    for i in range(n):
        data[i] = UInt8((i * 37 + 11) & 0xFF)
    return data^


def test_rs_modes_and_cauchy() raises:
    var d_off = rs_mode_dims(FEC_MODE_OFF)
    assert_equal(d_off[0], 0)
    assert_equal(d_off[1], 0)
    var d_light = rs_mode_dims(FEC_MODE_LIGHT)
    assert_equal(d_light[0], 8)
    assert_equal(d_light[1], 10)
    var d_robust = rs_mode_dims(FEC_MODE_ROBUST)
    assert_equal(d_robust[0], 8)
    assert_equal(d_robust[1], 16)
    assert_equal(fec_overhead_percent(8, 10), 25)
    assert_equal(fec_overhead_percent(8, 16), 100)
    assert_equal(cauchy_coeff(8, 0, 0), gf8_inv(8))
    assert_equal(cauchy_coeff(8, 0, 1), gf8_inv(9))
    assert_equal(cauchy_coeff(8, 2, 5), gf8_inv(UInt8(10 ^ 5)))


def test_rs_light_roundtrip_with_erasures() raises:
    comptime K = 8
    comptime N = 10
    comptime BL = 64
    var data = _rs_fill(K * BL)
    var parity = List[UInt8](length=(N - K) * BL, fill=0)
    assert_equal(rs_encode(K, N, data.unsafe_ptr(), parity.unsafe_ptr(), BL), 0)

    var blocks = List[UInt8](length=N * BL, fill=0)
    var expected = List[UInt8](length=N * BL, fill=0)
    for i in range(K * BL):
        blocks[i] = data[i]
        expected[i] = data[i]
    for i in range((N - K) * BL):
        blocks[K * BL + i] = parity[i]
        expected[K * BL + i] = parity[i]

    # Borrar 1 bloque de datos y 1 de paridad; RS(10,8) recupera hasta 2.
    var present = List[UInt8](length=N, fill=1)
    present[1] = 0
    present[9] = 0
    for i in range(BL):
        blocks[1 * BL + i] = 0
        blocks[9 * BL + i] = 0
    assert_equal(rs_decode(K, N, blocks.unsafe_ptr(), present.unsafe_ptr(), BL), 0)
    for i in range(N * BL):
        assert_equal(blocks[i], expected[i])

    # Demasiados borrados (3 > n-k): debe fallar sin corromper.
    var too_many = List[UInt8](length=N, fill=1)
    too_many[0] = 0
    too_many[2] = 0
    too_many[4] = 0
    assert_equal(rs_decode(K, N, blocks.unsafe_ptr(), too_many.unsafe_ptr(), BL), -1)


def test_rs_robust_full_erasure_solve() raises:
    comptime K = 8
    comptime N = 16
    comptime BL = 48
    var data = _rs_fill(K * BL)
    var parity = List[UInt8](length=(N - K) * BL, fill=0)
    assert_equal(rs_encode(K, N, data.unsafe_ptr(), parity.unsafe_ptr(), BL), 0)

    var blocks = List[UInt8](length=N * BL, fill=0)
    var expected = List[UInt8](length=N * BL, fill=0)
    for i in range(K * BL):
        blocks[i] = data[i]
        expected[i] = data[i]
    for i in range((N - K) * BL):
        blocks[K * BL + i] = parity[i]
        expected[K * BL + i] = parity[i]

    # 8 borrados mezclados (4 datos + 4 paridad): sistema k×k no trivial.
    var present = List[UInt8](length=N, fill=1)
    var erase_idx: List[Int] = [0, 2, 4, 6, 9, 11, 13, 15]
    for e in range(len(erase_idx)):
        var idx = erase_idx[e]
        present[idx] = 0
        for i in range(BL):
            blocks[idx * BL + i] = 0
    assert_equal(rs_decode(K, N, blocks.unsafe_ptr(), present.unsafe_ptr(), BL), 0)
    for i in range(N * BL):
        assert_equal(blocks[i], expected[i])

    # Borrar los 8 bloques de paridad: se recomputan desde los datos.
    var data_only = List[UInt8](length=N, fill=1)
    for j in range(K, N):
        data_only[j] = 0
        for i in range(BL):
            blocks[j * BL + i] = 0
    # Restaurar los bloques de datos que el test anterior dejó intactos.
    for m in range(K):
        for i in range(BL):
            blocks[m * BL + i] = data[m * BL + i]
    assert_equal(rs_decode(K, N, blocks.unsafe_ptr(), data_only.unsafe_ptr(), BL), 0)
    for i in range(N * BL):
        assert_equal(blocks[i], expected[i])


def test_rs_invalid_arguments() raises:
    var data = List[UInt8](length=256, fill=0)
    var parity = List[UInt8](length=256, fill=0)
    var present = List[UInt8](length=16, fill=1)
    assert_equal(rs_encode(0, 10, data.unsafe_ptr(), parity.unsafe_ptr(), 16), -1)
    assert_equal(rs_encode(10, 10, data.unsafe_ptr(), parity.unsafe_ptr(), 16), -1)
    assert_equal(rs_encode(8, 10, data.unsafe_ptr(), parity.unsafe_ptr(), -1), -1)
    assert_equal(rs_decode(8, 8, data.unsafe_ptr(), present.unsafe_ptr(), 16), -1)
    for i in range(9):
        present[i] = 0
    assert_equal(rs_decode(8, 10, data.unsafe_ptr(), present.unsafe_ptr(), 16), -1)


def test_config_placement_capabilities() raises:
    var cfg = Config.auto()
    assert_true(cfg.policy == PlacementPolicy.auto)
    assert_false(cfg.realtime)
    var rt = cfg.as_realtime()
    assert_true(rt.realtime)
    assert_true(rt.policy == PlacementPolicy.staging)
    assert_true(rt.with_prefer(BackendId.cpu_simd).prefer == BackendId.cpu_simd)
    assert_true(
        choose_policy(MemorySpaceMask.MANAGED, False)
        == PlacementPolicy.managed
    )
    assert_true(
        choose_policy(MemorySpaceMask.DMABUF, False)
        == PlacementPolicy.zerocopy
    )
    assert_true(choose_policy(MemorySpaceMask.MANAGED, True) == PlacementPolicy.staging)

    var caps = CapabilitySet(0).add(CapabilitySet.AVX2)
    assert_true(caps.has(CapabilitySet.AVX2))
    assert_false(caps.has(CapabilitySet.AVX512))
    assert_true(caps.join(CapabilitySet(0).add(CapabilitySet.AVX512)).has(CapabilitySet.AVX512))

    var graph = DeviceGraph()
    var gpu = empty_device()
    gpu.id = 1
    gpu.kind = DeviceKind.gpu
    gpu.backend = BackendId.cuda
    gpu.healthy = True
    graph.add(gpu)
    graph.add(empty_device())
    assert_equal(graph.len(), 2)
    assert_true(graph.has_kind(DeviceKind.gpu))
    assert_true(graph.preferred(DeviceKind.gpu).backend == BackendId.cuda)
    assert_true(graph.backend_of(1) == BackendId.cuda)
    assert_true(graph.quarantine(1))
    assert_false(graph.has_kind(DeviceKind.gpu))
    assert_false(graph.quarantine(99))


def test_buffer_and_arena() raises:
    var arena = ArenaAllocator(capacity=1024, alignment=64)
    var src = arena.allocate_buffer[DType.float32, MemorySpace.host](len=8)
    var dst = arena.allocate_buffer[DType.float32, MemorySpace.host](len=8)
    for i in range(8):
        src.unsafe_ptr().unsafe_store(i, Float32(i + 1))
    dst.copy_from(src.unsafe_ptr())
    assert_equal(dst.unsafe_ptr().unsafe_load(7), 8.0)
    assert_equal(dst.version(), UInt32(0))
    dst.bump_version()
    assert_equal(dst.version(), UInt32(1))
    dst.fill(2.5)
    assert_almost_equal(dst.unsafe_ptr().unsafe_load(0), 2.5)
    assert_false(dst.is_device())
    assert_false(dst.has_device_buffer())

    var raised = False
    try:
        _ = arena.allocate(bytes=4096, align=64)
    except HalError as err:
        raised = err.kind == HalErrorKind.out_of_memory
    assert_true(raised)


def test_logging_and_errors() raises:
    assert_equal(
        format_log(LogLevel.warn, "tux-framework", "offload degradado"),
        "[WARN] tux-framework: offload degradado",
    )
    var sink = LogSink(LogLevel.warn)
    assert_false(sink.would_emit(LogLevel.info))
    assert_true(sink.emit(LogLevel.warn, "m", "x"))
    assert_false(sink.emit(LogLevel.debug, "m", "y"))
    assert_equal(sink.emitted, UInt64(1))
    var err = HalError(
        kind=HalErrorKind.invalid_argument, detail="prueba", device=-1
    )
    assert_true(err.kind == HalErrorKind.invalid_argument)
    assert_equal(err.detail, "prueba")
    assert_equal(err.device, Int32(-1))


def test_gf8_muladd_vec_matches_scalar() raises:
    var sizes: List[Int] = [0, 1, 7, 15, 31, 32, 33, 63, 64, 65, 257]
    var cs: List[UInt8] = [0, 1, 2, 3, 17, 54, 255]
    for si in range(len(sizes)):
        var n = sizes[si]
        var src = List[UInt8](length=n, fill=0)
        for i in range(n):
            src[i] = UInt8((i * 29 + 7) & 0xFF)
        for ci in range(len(cs)):
            var c = cs[ci]
            var dst = List[UInt8](length=n, fill=0)
            for i in range(n):
                dst[i] = UInt8((i * 5 + 2) & 0xFF)
            var expected = List[UInt8](length=n, fill=0)
            for i in range(n):
                expected[i] = dst[i] ^ gf8_mul(c, src[i])
            gf8_muladd_vec(c, src.unsafe_ptr(), dst.unsafe_ptr(), n)
            for i in range(n):
                assert_equal(dst[i], expected[i])


def test_rs_cauchy_tables_and_tile_verify() raises:
    for j in range(2):
        for m in range(8):
            assert_equal(cauchy_table_get(8, 10, j, m), cauchy_coeff(8, j, m))
    for j in range(8):
        for m in range(8):
            assert_equal(cauchy_table_get(8, 16, j, m), cauchy_coeff(8, j, m))

    comptime K = 8
    comptime N = 16
    var bl = RS_TILE + 44
    var data = _rs_fill(K * bl)
    var parity = List[UInt8](length=(N - K) * bl, fill=0)
    assert_equal(rs_encode(K, N, data.unsafe_ptr(), parity.unsafe_ptr(), bl), 0)
    assert_true(rs_verify(K, N, data.unsafe_ptr(), parity.unsafe_ptr().as_imm(), bl))

    var blocks = List[UInt8](length=N * bl, fill=0)
    var expected = List[UInt8](length=N * bl, fill=0)
    for i in range(K * bl):
        blocks[i] = data[i]
        expected[i] = data[i]
    for i in range((N - K) * bl):
        blocks[K * bl + i] = parity[i]
        expected[K * bl + i] = parity[i]

    # Dos bloques ausentes (datos + paridad) con block_len > RS_TILE.
    var present = List[UInt8](length=N, fill=1)
    present[0] = 0
    present[5] = 0
    for i in range(bl):
        blocks[0 * bl + i] = 0
        blocks[5 * bl + i] = 0
    assert_equal(rs_decode(K, N, blocks.unsafe_ptr(), present.unsafe_ptr(), bl), 0)
    for i in range(N * bl):
        assert_equal(blocks[i], expected[i])

    # Corromper una paridad presentada y borrar un dato: la verificación falla.
    var bad_present = List[UInt8](length=N, fill=1)
    bad_present[0] = 0
    for i in range(bl):
        blocks[0 * bl + i] = 0
    blocks[K * bl] ^= UInt8(0xFF)
    assert_equal(rs_decode(K, N, blocks.unsafe_ptr(), bad_present.unsafe_ptr(), bl), -1)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
