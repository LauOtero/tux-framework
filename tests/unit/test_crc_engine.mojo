"""Pruebas del motor CRC: validación, slicing-by-8, plan y hardware."""

from std.testing import TestSuite, assert_equal, assert_false, assert_true

import tux_framework.api.hal as hal
from contracts.capabilities import CapabilitySet
from contracts.errors import HalError, HalErrorKind
from tux_framework.crc.catalog import CrcAlgorithm, all_crc_algorithms, crc_params
from tux_framework.crc.clmul import clmul_available_compiled, crc_compute_clmul
from tux_framework.crc.clmul import crc_compute_clmul_alg
from tux_framework.crc.engine import crc_compute, crc_compute_auto, crc_compute_checked
from tux_framework.crc.engine import crc_compute_table, crc_validate_params
from tux_framework.crc.engine import is_crc32c_reflected, is_crc32_ieee_reflected
from tux_framework.crc.hw import CrcPath, CrcPlan, crc32c_hardware, crc_compute_alg_plan
from tux_framework.crc.hw import crc_compute_named_plan, crc_compute_plan
from tux_framework.crc.hw import crc_hardware_available
from tux_framework.crc.params import CrcParams
from tux_framework.crc.software import crc32_ieee_slicing8, crc32c_slicing8
from tux_framework.backend.cpu_simd import crc32c as cpu_crc32c


def _crc32c_params() -> CrcParams:
    return CrcParams(
        32,
        UInt64(0x1EDC6F41),
        UInt64(0xFFFFFFFF),
        True,
        True,
        UInt64(0xFFFFFFFF),
        UInt64(0xE3069283),
    )


def _crc32c_custom_params() -> CrcParams:
    return CrcParams(
        32,
        UInt64(0x1EDC6F41),
        UInt64(0x12345678),
        True,
        True,
        UInt64(0x9ABCDEF0),
        UInt64(0),
    )


def _crc32_ieee_params() -> CrcParams:
    return CrcParams(
        32,
        UInt64(0x04C11DB7),
        UInt64(0xFFFFFFFF),
        True,
        True,
        UInt64(0xFFFFFFFF),
        UInt64(0xCBF43926),
    )


def _make_pattern(n: Int) -> List[UInt8]:
    var buf = List[UInt8](length=n, fill=0)
    for i in range(n):
        buf[i] = UInt8((i * 131 + 7) & 0xFF)
    return buf^


def test_validate_params_and_checked_errors() raises:
    var params = _crc32c_params()
    crc_validate_params(params)
    assert_true(is_crc32c_reflected(params))
    assert_false(is_crc32_ieee_reflected(params))
    assert_true(is_crc32_ieee_reflected(_crc32_ieee_params()))

    var bad_width = CrcParams(0, UInt64(0), UInt64(0), True, True, UInt64(0), UInt64(0))
    var raised = False
    try:
        crc_validate_params(bad_width)
    except HalError as error:
        raised = error.kind == HalErrorKind.invalid_argument
    assert_true(raised)

    var bad_high = CrcParams(
        32,
        UInt64(0x100000000),
        UInt64(0),
        True,
        True,
        UInt64(0),
        UInt64(0),
    )
    raised = False
    try:
        crc_validate_params(bad_high)
    except HalError as error:
        raised = error.kind == HalErrorKind.invalid_argument
    assert_true(raised)

    var data: List[UInt8] = [1, 2, 3]
    raised = False
    try:
        _ = crc_compute_checked(params, data.unsafe_ptr(), -1)
    except HalError as error:
        raised = error.kind == HalErrorKind.invalid_argument
    assert_true(raised)

    # Anchuras inválidas no deben leer memoria ni abortar.
    assert_equal(crc_compute(bad_width, data.unsafe_ptr(), 3), UInt64(0))
    assert_equal(crc_compute_auto(bad_width, data.unsafe_ptr(), 3), UInt64(0))


def test_slicing8_matches_canonical_lengths_and_custom_params() raises:
    var n = 9000
    var buf = _make_pattern(n)
    var lengths = [
        0, 1, 2, 3, 7, 8, 9, 15, 16, 17, 63, 64, 65, 511, 512, 513, 4095, 4096,
        4097, 8192,
    ]
    var params_std = _crc32c_params()
    var params_custom = _crc32c_custom_params()
    var params_ieee = _crc32_ieee_params()
    for n_i in lengths:
        var expected = crc_compute(params_std, buf.unsafe_ptr(), n_i)
        assert_equal(
            crc_compute_auto(params_std, buf.unsafe_ptr(), n_i),
            expected,
            msg=String("CRC-32C n=", n_i),
        )
        assert_equal(
            crc_compute(params_custom, buf.unsafe_ptr(), n_i),
            crc_compute_auto(params_custom, buf.unsafe_ptr(), n_i),
            msg=String("CRC-32C init personalizado n=", n_i),
        )
        assert_equal(
            crc_compute_auto(params_ieee, buf.unsafe_ptr(), n_i),
            crc_compute(params_ieee, buf.unsafe_ptr(), n_i),
            msg=String("CRC-32 IEEE n=", n_i),
        )
        assert_equal(
            crc_compute_table(params_std, buf.unsafe_ptr(), n_i),
            expected,
            msg=String("tabla CRC-32C n=", n_i),
        )
    assert_equal(
        crc_compute(params_custom, buf.unsafe_ptr(), 4097),
        UInt64(crc32c_slicing8(buf.unsafe_ptr(), 4097, UInt32(0x1E6A2C48), UInt32(0x9ABCDEF0))),
    )
    assert_equal(
        crc32_ieee_slicing8(buf.unsafe_ptr(), 4097),
        UInt32(crc_compute(params_ieee, buf.unsafe_ptr(), 4097) & UInt64(0xFFFFFFFF)),
    )
    # Desalineado: mismo resultado con offset 1 y 7.
    for off in [1, 7]:
        var ptr = buf.unsafe_ptr().unsafe_offset(off)
        var m = 500
        assert_equal(
            crc_compute_auto(params_std, ptr, m),
            crc_compute(params_std, ptr, m),
        )


def test_plan_software_and_bitwise_match() raises:
    var n = 5000
    var buf = _make_pattern(n)
    var sw = CrcPlan.from_caps(CapabilitySet(0))
    var bw = CrcPlan.constant_time()
    assert_equal(sw.path, CrcPath.slicing8)
    assert_equal(bw.path, CrcPath.bitwise)
    assert_true(CrcPlan.software().path == CrcPath.slicing8)

    var variants: List[CrcAlgorithm] = [
        CrcAlgorithm.crc_32_iscsi,
        CrcAlgorithm.crc_32_iso_hdlc,
        CrcAlgorithm.crc_16_modbus,
        CrcAlgorithm.crc_64_xz,
        CrcAlgorithm.crc_15_can,
    ]
    for i in range(len(variants)):
        var alg = variants[i]
        var params = crc_params(alg)
        for n_i in [0, 1, 9, 513, 4097]:
            var expected = crc_compute(params, buf.unsafe_ptr(), n_i)
            assert_equal(
                crc_compute_plan(sw, params, buf.unsafe_ptr(), n_i),
                expected,
                msg=String("plan software n=", n_i),
            )
            assert_equal(
                crc_compute_plan(bw, params, buf.unsafe_ptr(), n_i),
                expected,
                msg=String("plan bitwise n=", n_i),
            )
            assert_equal(crc_compute_alg_plan(sw, alg, buf.unsafe_ptr(), n_i), expected)

    var data: List[UInt8] = [49, 50, 51, 52, 53, 54, 55, 56, 57]
    assert_equal(
        crc_compute_named_plan(sw, "CRC-32C", data.unsafe_ptr(), len(data)),
        UInt64(0xE3069283),
    )
    var raised = False
    try:
        _ = crc_compute_named_plan(sw, "CRC-99/NO-EXISTE", data.unsafe_ptr(), len(data))
    except HalError as error:
        raised = error.kind == HalErrorKind.not_found
    assert_true(raised)


def test_slicing8_direct_semantics() raises:
    var data: List[UInt8] = [49, 50, 51, 52, 53, 54, 55, 56, 57]
    assert_equal(crc32c_slicing8(data.unsafe_ptr(), len(data)), UInt32(0xE3069283))
    assert_equal(crc32_ieee_slicing8(data.unsafe_ptr(), len(data)), UInt32(0xCBF43926))
    assert_equal(crc32c_slicing8(data.unsafe_ptr(), 0), UInt32(0))
    assert_equal(crc32_ieee_slicing8(data.unsafe_ptr(), 0), UInt32(0))
    assert_equal(
        crc32c_slicing8(data.unsafe_ptr(), len(data), UInt32(0x12345678), UInt32(0)),
        cpu_crc32c(data.unsafe_ptr(), len(data), UInt32(0x12345678), UInt32(0)),
    )


def test_hardware_path_if_available() raises:
    var rt = hal.discover()
    var caps = rt.graph.first_cpu().caps
    var plan = CrcPlan.from_caps(caps)
    var params = _crc32c_params()
    var custom = _crc32c_custom_params()
    var data: List[UInt8] = [49, 50, 51, 52, 53, 54, 55, 56, 57]

    if hal.has_crc_hw(rt):
        assert_true(plan.path == CrcPath.hardware)
        assert_true(crc_hardware_available(caps))
        assert_equal(crc32c_hardware(data.unsafe_ptr(), len(data)), UInt32(0xE3069283))
        assert_equal(
            UInt32(crc_compute_plan(plan, params, data.unsafe_ptr(), len(data))),
            UInt32(0xE3069283),
        )

        var maxn = 70000
        var buf = _make_pattern(maxn)
        var lengths = [
            0, 1, 2, 7, 8, 9, 15, 16, 17, 31, 32, 63, 64, 65, 255, 256, 257,
            511, 512, 513, 1023, 1024, 1025, 4095, 4096, 4097, 4104, 8192,
            65537,
        ]
        for n_i in lengths:
            assert_equal(
                crc_compute_plan(plan, params, buf.unsafe_ptr(), n_i),
                crc_compute(params, buf.unsafe_ptr(), n_i),
                msg=String("hardware CRC-32C n=", n_i),
            )
        for off in [1, 3, 7]:
            var ptr = buf.unsafe_ptr().unsafe_offset(off)
            assert_equal(
                crc_compute_plan(plan, custom, ptr, 4100),
                crc_compute(custom, ptr, 4100),
                msg=String("hardware init personalizado offset=", off),
            )
        # La ruta hardware solo se aplica a CRC-32C; IEEE degrada a software.
        var ieee = _crc32_ieee_params()
        assert_equal(
            crc_compute_plan(plan, ieee, buf.unsafe_ptr(), 4100),
            crc_compute(ieee, buf.unsafe_ptr(), 4100),
        )
        # Fachada Tier 0 enrutada por capacidades.
        assert_equal(hal.crc_backend(rt), CrcPath.hardware)
        assert_equal(
            hal.crc32c(rt, buf.unsafe_ptr(), 4100),
            UInt32(crc_compute(params, buf.unsafe_ptr(), 4100)),
        )
    else:
        assert_false(crc_hardware_available(caps))
        assert_true(plan.path == CrcPath.slicing8)
        assert_equal(
            UInt32(crc_compute_plan(plan, params, data.unsafe_ptr(), len(data))),
            UInt32(0xE3069283),
        )
        assert_true(hal.crc_backend(rt) == CrcPath.slicing8)


def test_plan_repeated_calls_are_deterministic() raises:
    var n = 4104
    var buf = _make_pattern(n)
    var params = _crc32c_params()
    var rt = hal.discover()
    var hw_plan = CrcPlan.from_caps(rt.graph.first_cpu().caps)
    var sw_plan = CrcPlan.software()
    var expected = crc_compute(params, buf.unsafe_ptr(), n)
    for _ in range(5):
        assert_equal(crc_compute_plan(sw_plan, params, buf.unsafe_ptr(), n), expected)
        if hw_plan.path == CrcPath.hardware:
            assert_equal(crc_compute_plan(hw_plan, params, buf.unsafe_ptr(), n), expected)
        assert_equal(crc_compute(params, buf.unsafe_ptr(), n), expected)


def test_clmul_matches_bitwise_all_catalog_variants() raises:
    var n = 4200
    var buf = _make_pattern(n)
    var algs = all_crc_algorithms()
    var lengths = [
        0, 1, 7, 8, 9, 15, 16, 17, 31, 32, 33, 63, 64, 65, 127, 128, 129,
        255, 256, 257, 511, 512, 513, 4095, 4096, 4097,
    ]
    for ai in range(len(algs)):
        var alg = algs[ai]
        var params = crc_params(alg)
        for li in range(len(lengths)):
            var n_i = lengths[li]
            assert_equal(
                crc_compute_clmul_alg(alg, buf.unsafe_ptr(), n_i),
                crc_compute(params, buf.unsafe_ptr(), n_i),
                msg="clmul alg={} n={}".format(ai, n_i),
            )


def test_clmul_custom_params_and_fallback() raises:
    var n = 4200
    var buf = _make_pattern(n)
    var custom = _crc32c_custom_params()
    var lengths = [0, 1, 15, 16, 17, 31, 63, 64, 127, 513, 4097]
    for n_i in lengths:
        assert_equal(
            crc_compute_clmul(custom, buf.unsafe_ptr(), n_i),
            crc_compute(custom, buf.unsafe_ptr(), n_i),
            msg="clmul custom n={}".format(n_i),
        )
    # Parámetro con polinomio par: CLMUL delega en software sin leer fuera.
    var even = CrcParams(
        8, UInt64(0x02), UInt64(0), False, False, UInt64(0), UInt64(0)
    )
    assert_equal(
        crc_compute_clmul(even, buf.unsafe_ptr(), 64),
        crc_compute(even, buf.unsafe_ptr(), 64),
    )
    var bad = CrcParams(
        0, UInt64(0), UInt64(0), False, False, UInt64(0), UInt64(0)
    )
    assert_equal(crc_compute_clmul(bad, buf.unsafe_ptr(), 64), UInt64(0))


def test_clmul_plan_selection_and_protocol_variants() raises:
    var caps_clmul = CapabilitySet(0).add(CapabilitySet.PCLMUL)
    var caps_pmull = CapabilitySet(0).add(CapabilitySet.PMULL)
    var plan_clmul = CrcPlan.from_caps(caps_clmul)
    var plan_pmull = CrcPlan.from_caps(caps_pmull)
    if clmul_available_compiled():
        assert_equal(plan_clmul.path, CrcPath.clmul)
        assert_equal(plan_pmull.path, CrcPath.clmul)
        assert_true(plan_clmul.is_hardware())
        assert_true(crc_hardware_available(caps_clmul))
    else:
        assert_equal(plan_clmul.path, CrcPath.slicing8)
        assert_false(plan_clmul.is_hardware())
        assert_false(crc_hardware_available(caps_clmul))

    # CRC32_HW tiene prioridad para CRC-32C; el resto usa CLMUL en el plan.
    var caps_hw = caps_clmul.add(CapabilitySet.CRC32_HW)
    var plan_hw = CrcPlan.from_caps(caps_hw)
    if clmul_available_compiled():
        assert_equal(plan_hw.path, CrcPath.hardware)

    var protocol: List[CrcAlgorithm] = [
        CrcAlgorithm.crc_8_smbus,
        CrcAlgorithm.crc_8_autosar,
        CrcAlgorithm.crc_15_can,
        CrcAlgorithm.crc_16_modbus,
        CrcAlgorithm.crc_16_ibm_sdlc,
        CrcAlgorithm.crc_17_can_fd,
        CrcAlgorithm.crc_21_can_fd,
        CrcAlgorithm.crc_24_openpgp,
        CrcAlgorithm.crc_32_iso_hdlc,
        CrcAlgorithm.crc_32_iscsi,
        CrcAlgorithm.crc_64_xz,
    ]
    var n = 4200
    var buf = _make_pattern(n)
    var lengths = [0, 1, 8, 16, 32, 64, 512, 4096]
    for si in range(len(protocol)):
        var alg = protocol[si]
        var params = crc_params(alg)
        for off in [0, 1, 7]:
            var ptr = buf.unsafe_ptr().unsafe_offset(off)
            for li in range(len(lengths)):
                var n_i = lengths[li]
                var expected = crc_compute(params, ptr, n_i)
                assert_equal(
                    crc_compute_alg_plan(plan_clmul, alg, ptr, n_i),
                    expected,
                    msg="plan clmul alg={} n={}".format(si, n_i),
                )
                assert_equal(
                    crc_compute_plan(plan_clmul, params, ptr, n_i),
                    expected,
                    msg="plan clmul params alg={} n={}".format(si, n_i),
                )
                if plan_hw.path == CrcPath.hardware:
                    assert_equal(
                        crc_compute_alg_plan(plan_hw, alg, ptr, n_i),
                        expected,
                        msg="plan hardware alg={} n={}".format(si, n_i),
                    )

    # Fachada Tier 0 genérica según CPU detectada.
    var rt = hal.discover()
    var data: List[UInt8] = [49, 50, 51, 52, 53, 54, 55, 56, 57]
    for si in range(len(protocol)):
        var alg = protocol[si]
        assert_equal(
            hal.crc(rt, alg, data.unsafe_ptr(), len(data)),
            crc_params(alg).check,
            msg="hal.crc alg={}".format(si),
        )
    var raised = False
    try:
        _ = hal.crc(rt, CrcAlgorithm.crc_16_modbus, data.unsafe_ptr(), -1)
    except HalError as error:
        raised = error.kind == HalErrorKind.invalid_argument
    assert_true(raised)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
