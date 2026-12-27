"""Pruebas de la detección extendida de capacidades (VAES, VPCLMUL, SHA…).

Cubre:
- Parsers puros de tokens Linux x86, macOS x86 y ARM64.
- Aislamiento de tokens (no coincidencias por subcadena).
- Compuertas de compilación de intrínsecos (``-Dvaes``/``-Dsha_ni``) y su
  coherencia con ``CryptoPlan``/``ShaPlan``.
"""

from std.collections import Array
from std.testing import TestSuite, assert_false, assert_true

from contracts.capabilities import CapabilitySet
from tux_framework.crypto.engine import CryptoBackend, CryptoPlan
from tux_framework.crypto.sha import ShaPath, ShaPlan, sha_ni_compiled
from tux_framework.sys.hwcaps import (
    parse_arm_features_text,
    parse_macos_features_text,
    parse_riscv_isa_text,
    parse_x86_features_text,
    has_sha_ni,
    has_vaes,
    has_vpclmulqdq,
)


def test_x86_parser_extended_tokens() raises:
    var text = String(
        "flags : fpu sse4_2 pclmulqdq avx avx2 avx512f aes vaes"
        " vpclmulqdq sha_ni sha512\n"
    )
    var caps = parse_x86_features_text(text)
    assert_true(caps.has(CapabilitySet.CRC32_HW))
    assert_true(caps.has(CapabilitySet.PCLMUL))
    assert_true(caps.has(CapabilitySet.AVX))
    assert_true(caps.has(CapabilitySet.AVX2))
    assert_true(caps.has(CapabilitySet.AVX512))
    assert_true(caps.has(CapabilitySet.AES_HW))
    assert_true(caps.has(CapabilitySet.VAES))
    assert_true(caps.has(CapabilitySet.VPCLMUL))
    assert_true(caps.has(CapabilitySet.SHA_HW))
    assert_true(caps.has(CapabilitySet.SHA512_HW))


def test_x86_parser_token_isolation() raises:
    # Subcadenas dentro de otros tokens no deben activar capacidades.
    var caps = parse_x86_features_text(String("flags : xvaes myaes sha_ni_x\n"))
    assert_false(caps.has(CapabilitySet.AES_HW))
    assert_false(caps.has(CapabilitySet.VAES))
    assert_false(caps.has(CapabilitySet.SHA_HW))


def test_macos_parser_uppercase_tokens() raises:
    var text = String(
        "FPU VME DE PSE TSC MMX SSE SSE2 SSE4.1 SSE4.2 PCLMULQDQ"
        " AVX1.0 AES VAES VPCLMULQDQ\n"
    )
    var caps = parse_macos_features_text(text)
    assert_true(caps.has(CapabilitySet.CRC32_HW))
    assert_true(caps.has(CapabilitySet.PCLMUL))
    assert_true(caps.has(CapabilitySet.AVX))
    assert_true(caps.has(CapabilitySet.AES_HW))
    assert_true(caps.has(CapabilitySet.VAES))
    assert_true(caps.has(CapabilitySet.VPCLMUL))

    var leaf7 = parse_macos_features_text(
        String("AVX2 BMI1 BMI2 SHA AVX512F\n")
    )
    assert_true(leaf7.has(CapabilitySet.AVX2))
    assert_true(leaf7.has(CapabilitySet.SHA_HW))
    assert_true(leaf7.has(CapabilitySet.AVX512))


def test_arm_parser_crypto_tokens() raises:
    var caps = parse_arm_features_text(
        String("fp asimd evtstrm aes pmull sha1 sha2 sha512 crc32 sve2")
    )
    assert_true(caps.has(CapabilitySet.NEON))
    assert_true(caps.has(CapabilitySet.AES_HW))
    assert_true(caps.has(CapabilitySet.PMULL))
    assert_true(caps.has(CapabilitySet.SHA_HW))
    assert_true(caps.has(CapabilitySet.SHA512_HW))
    assert_true(caps.has(CapabilitySet.CRC32_HW))
    assert_true(caps.has(CapabilitySet.SVE))
    assert_true(caps.has(CapabilitySet.SVE2))


def test_riscv_parser_crypto_tokens() raises:
    var caps = parse_riscv_isa_text(
        String("isa : rv64gcv_zba_zbb_zkne_zknd_zknh\n")
    )
    assert_true(caps.has(CapabilitySet.RVV))
    assert_true(caps.has(CapabilitySet.AES_HW))
    assert_true(caps.has(CapabilitySet.SHA_HW))

    var no_crypto = parse_riscv_isa_text(String("isa : rv64imafdc\n"))
    assert_false(no_crypto.has(CapabilitySet.AES_HW))
    assert_false(no_crypto.has(CapabilitySet.SHA_HW))
    assert_false(no_crypto.has(CapabilitySet.RVV))


def test_compile_time_gates_are_consistent() raises:
    # Los predicados públicos reflejan el estado de compilación.
    assert_true(has_sha_ni() == sha_ni_compiled())

    var sha_caps = CapabilitySet(0).add(CapabilitySet.SHA_HW)
    var sha_plan = ShaPlan.from_caps(sha_caps)
    if has_sha_ni():
        assert_true(sha_plan.path == ShaPath.sha_ni)
    else:
        assert_true(sha_plan.path == ShaPath.software)
    assert_true(ShaPlan.from_caps(CapabilitySet(0)).path == ShaPath.software)

    # VAES se usa solo si el binario lo compiló y la CPU lo declara.
    var caps_aes = CapabilitySet(0).add(CapabilitySet.AES_HW)
    var caps_vaes = caps_aes.add(CapabilitySet.VAES)
    var plan_no = CryptoPlan.from_caps(caps_aes)
    var plan_yes = CryptoPlan.from_caps(caps_vaes)
    if has_vaes():
        assert_true(plan_no.backend != CryptoBackend.x86_vaes)
        assert_true(plan_yes.backend == CryptoBackend.x86_vaes)
    else:
        assert_true(plan_yes.backend != CryptoBackend.x86_vaes)
    # VPCLMULQDQ compilado implica AVX2/VAES compilados en x86.
    if has_vpclmulqdq():
        assert_true(has_vaes())


def test_expected_capability_bits_are_distinct() raises:
    var bits = Array[UInt64, 6](
        fill=UInt64(0)
    )
    bits[0] = CapabilitySet.AES_HW
    bits[1] = CapabilitySet.VAES
    bits[2] = CapabilitySet.SHA_HW
    bits[3] = CapabilitySet.VPCLMUL
    bits[4] = CapabilitySet.SHA512_HW
    bits[5] = CapabilitySet.PCLMUL
    for i in range(6):
        assert_true(bits[i] != UInt64(0))
        for j in range(i + 1, 6):
            assert_true((bits[i] & bits[j]) == UInt64(0))


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
