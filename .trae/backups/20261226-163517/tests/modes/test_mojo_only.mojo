"""Modo Mojo-only: usa sólo `tux-framework` + `tux-framework-common` (sin `max.*`).

Se ejecuta con `-I src/tux_framework_common -I src` (ver `scripts/run-modes.sh`).
"""

from std.testing import TestSuite, assert_almost_equal, assert_equal, assert_true

import tux_framework.api.hal as hal
from contracts.domain import MemorySpace
from integrity.fec.gf256 import gf8_inv, gf8_mul
from memory.arena import ArenaAllocator
from tux_framework.backend.cpu_simd import crc32c
from tux_framework.gpu.driver import NativeGpuDriver
from tux_framework.ipc.shm_channel import (
    SHM_ABI_VERSION,
    SHM_MAGIC,
    SHM_SLOTS_OFFSET,
    SHM_SLOT_BYTES,
    ShmChannel,
)
from tux_framework.wire.pdu_codec import (
    crc32_ieee_two_segments,
    read_u32_le,
    write_u32_le,
)


def test_discover_and_cpu_paths() raises:
    var rt = hal.discover()
    assert_true(hal.device_count(rt) >= 1)
    assert_true(not rt.gpu_backend)
    assert_true(hal.diagnose(rt).byte_length() > 0)

    var n = 128
    var src = List[Float32](length=n, fill=0.0)
    var dst = List[Float32](length=n, fill=0.0)
    for i in range(n):
        src[i] = Float32(i)
    hal.scale_f32(rt, src.unsafe_ptr(), dst.unsafe_ptr(), n, 2.0)
    assert_equal(dst[n - 1], Float32((n - 1) * 2))
    assert_equal(hal.reduce_f32(rt, src.unsafe_ptr(), n), Float32(127 * 128 // 2))


def test_shared_integrity_and_memory() raises:
    assert_equal(gf8_mul(2, 2), 4)
    assert_equal(gf8_mul(37, gf8_inv(37)), 1)
    var msg: List[UInt8] = [49, 50, 51, 52, 53, 54, 55, 56, 57]
    assert_equal(crc32c(msg.unsafe_ptr(), len(msg)), UInt32(0xE3069283))

    var arena = ArenaAllocator(capacity=1024, alignment=64)
    var buf = arena.allocate_buffer[DType.float32, MemorySpace.host](len=8)
    buf.fill(1.5)
    assert_almost_equal(buf.unsafe_ptr().unsafe_load(7), 1.5)


def test_wire_codec_available() raises:
    var buf = List[UInt8](length=8, fill=0)
    write_u32_le(buf.unsafe_ptr(), 0, UInt32(0xDEADBEEF))
    assert_equal(read_u32_le(buf.unsafe_ptr(), 0), UInt32(0xDEADBEEF))
    var msg: List[UInt8] = [49, 50, 51, 52, 53, 54, 55, 56, 57]
    assert_equal(
        crc32_ieee_two_segments(msg.unsafe_ptr(), 4, msg.unsafe_ptr().unsafe_offset(4), 5),
        UInt32(0xCBF43926),
    )


def test_shm_ring_minimal() raises:
    comptime REGION = SHM_SLOTS_OFFSET + SHM_SLOT_BYTES
    var arena = ArenaAllocator(capacity=4096, alignment=64)
    var region = arena.allocate(REGION, 64)
    for i in range(REGION):
        region.unsafe_store(i, UInt8(0))
    region.unsafe_offset(0).unsafe_bitcast[UInt32]().unsafe_store(0, SHM_MAGIC)
    region.unsafe_offset(4).unsafe_bitcast[UInt32]().unsafe_store(0, SHM_ABI_VERSION)
    region.unsafe_offset(8).unsafe_bitcast[UInt32]().unsafe_store(0, UInt32(0))
    region.unsafe_offset(12).unsafe_bitcast[UInt32]().unsafe_store(0, UInt32(SHM_SLOT_BYTES))
    var ch = ShmChannel.init_from_region(region)
    assert_equal(ch.capacity(), 1)
    assert_true(Bool(ch.claim_slot()))
    assert_true(ch.commit_slot())
    assert_true(Bool(ch.peek_slot()))
    assert_true(ch.release_slot())
    assert_true(not Bool(ch.peek_slot()))


def test_native_gpu_driver_simd() raises:
    var drv = NativeGpuDriver.create()
    var n = 17
    var src = List[Float32](length=n, fill=0.0)
    var dst = List[Float32](length=n, fill=0.0)
    for i in range(n):
        src[i] = Float32(i) * 0.5
    assert_true(drv.fuse_linear_f32(src.unsafe_ptr(), dst.unsafe_ptr(), n, 2.0, 1.0))
    assert_almost_equal(dst[n - 1], src[n - 1] * 2.0 + 1.0, atol=1e-5)
    _ = len(src)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
