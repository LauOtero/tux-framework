"""Modo MAX-only: usa sólo `tux-framework-gpu` + `tux-framework-common` (sin `tux-framework`).

Se ejecuta con `-I src/tux_framework_common -I src/tux_framework_gpu` (ver `scripts/run-modes.sh`).
"""

from std.origin import MutUntrackedOrigin
from std.testing import TestSuite, assert_almost_equal, assert_equal, assert_true

from contracts.tensor import QuantFormat
from facade import (
    create_session,
    detect_quantization,
    engine_status,
    fuse_linear_f32,
    gpu_available,
    gpu_profile,
    reduce_f32,
    scale_f32,
)
from integrity.fec.gf256 import gf8_inv, gf8_mul
from integrity.fec.reed_solomon import FEC_MODE_LIGHT, rs_decode, rs_encode


def test_gpu_component_autonomous() raises:
    var gpu = create_session()
    assert_equal(gpu.available(), gpu_available())
    assert_true(gpu_profile().byte_length() > 0)
    assert_true(engine_status().startswith("max.engine:"))
    assert_true(
        detect_quantization("tests/fixtures/model_fp8_ident.mef")
        == QuantFormat.mxfp8
    )


def test_operators_without_mojo_hal() raises:
    var n = 256
    var src = List[Float32](length=n, fill=0.0)
    for i in range(n):
        src[i] = Float32(i % 17) * 0.5
    var dst = List[Float32](length=n, fill=0.0)
    var expected_sum = Float32(0)
    for i in range(n):
        expected_sum += src[i]

    var ran = scale_f32(src.unsafe_ptr(), dst.unsafe_ptr(), n, 3.0)
    if ran:
        for i in range(n):
            assert_almost_equal(dst[i], src[i] * 3.0, atol=1e-4)
    ran = fuse_linear_f32(src.unsafe_ptr(), dst.unsafe_ptr(), n, 2.0, 1.0)
    if ran:
        for i in range(n):
            assert_almost_equal(dst[i], src[i] * 2.0 + 1.0, atol=1e-4)
    var total = reduce_f32(src.unsafe_ptr(), n)
    if Bool(total):
        assert_almost_equal(total.value(), expected_sum, atol=1e-2)
    _ = len(src)


def test_common_services_from_max() raises:
    assert_equal(gf8_mul(2, 2), 4)
    assert_equal(gf8_mul(37, gf8_inv(37)), 1)
    # RS(10,8): codifica y recupera un borrado desde el componente MAX.
    comptime K = 8
    comptime N = 10
    comptime BL = 32
    var data = List[UInt8](length=K * BL, fill=0)
    for i in range(K * BL):
        data[i] = UInt8((i * 13 + 7) & 0xFF)
    var parity = List[UInt8](length=(N - K) * BL, fill=0)
    assert_equal(rs_encode(K, N, data.unsafe_ptr(), parity.unsafe_ptr(), BL), 0)
    var blocks = List[UInt8](length=N * BL, fill=0)
    for i in range(K * BL):
        blocks[i] = data[i]
    for i in range((N - K) * BL):
        blocks[K * BL + i] = parity[i]
    var present = List[UInt8](length=N, fill=1)
    present[0] = 0
    for i in range(BL):
        blocks[i] = 0
    assert_equal(rs_decode(K, N, blocks.unsafe_ptr(), present.unsafe_ptr(), BL), 0)
    for i in range(BL):
        assert_equal(blocks[i], data[i])
    _ = FEC_MODE_LIGHT


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
