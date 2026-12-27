"""Known Answer Tests de CRC-32C (Castagnoli)."""

from std.testing import TestSuite, assert_equal

from tux_framework.backend.cpu_simd import crc32c


def test_crc32c_check_value() raises:
    var data: List[UInt8] = [49, 50, 51, 52, 53, 54, 55, 56, 57]
    assert_equal(crc32c(data.unsafe_ptr(), len(data)), UInt32(0xE3069283))


def test_crc32c_empty() raises:
    var data: List[UInt8] = []
    assert_equal(crc32c(data.unsafe_ptr(), 0), UInt32(0))


def test_crc32c_fox() raises:
    var data: List[UInt8] = [
        84, 104, 101, 32, 113, 117, 105, 99, 107, 32, 98, 114, 111, 119, 110,
        32, 102, 111, 120, 32, 106, 117, 109, 112, 115, 32, 111, 118, 101,
        114, 32, 116, 104, 101, 32, 108, 97, 122, 121, 32, 100, 111, 103,
    ]
    assert_equal(crc32c(data.unsafe_ptr(), len(data)), UInt32(0x22620404))


def test_crc32c_tux_framework() raises:
    var data: List[UInt8] = [84, 117, 120, 72, 65, 76]
    assert_equal(crc32c(data.unsafe_ptr(), len(data)), UInt32(0x2C42E4AA))


def test_crc32c_custom_init_xorout() raises:
    # Mismo init estándar sin complemento final: 0xE3069283 ^ 0xFFFFFFFF.
    var data: List[UInt8] = [49, 50, 51, 52, 53, 54, 55, 56, 57]
    var raw = crc32c(data.unsafe_ptr(), len(data), UInt32(0xFFFFFFFF), UInt32(0))
    assert_equal(raw, UInt32(0x1CF96D7C))


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
