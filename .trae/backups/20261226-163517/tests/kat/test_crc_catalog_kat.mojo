"""Known Answer Tests generados para todas las variantes CRC del catálogo.

Cada variante verifica el vector estándar "123456789" contra su
valor `check` oficial (CRC RevEng). Generado por
tools/crcgen/generate_mojo_crc.py; no editar a mano.
"""

from std.testing import TestSuite, assert_equal, assert_true

from contracts.errors import HalError, HalErrorKind
from tux_framework.crc.catalog import CRC_COUNT, CrcAlgorithm, all_crc_algorithms
from tux_framework.crc.catalog import crc_compute_alg, crc_compute_alg_table
from tux_framework.crc.catalog import crc_compute_named, crc_find, crc_name, crc_params
from tux_framework.crc.engine import crc_compute, crc_compute_table


def _kat_input() -> List[UInt8]:
    """Entrada estándar de los KAT CRC: bytes ASCII de "123456789"."""
    return [49, 50, 51, 52, 53, 54, 55, 56, 57]


def test_crc_3_gsm() raises:
    var data = _kat_input()
    assert_equal(crc_compute_alg(CrcAlgorithm.crc_3_gsm, data.unsafe_ptr(), len(data)), UInt64(0x4))

def test_crc_3_rohc() raises:
    var data = _kat_input()
    assert_equal(crc_compute_alg(CrcAlgorithm.crc_3_rohc, data.unsafe_ptr(), len(data)), UInt64(0x6))

def test_crc_4_g_704() raises:
    var data = _kat_input()
    assert_equal(crc_compute_alg(CrcAlgorithm.crc_4_g_704, data.unsafe_ptr(), len(data)), UInt64(0x7))

def test_crc_4_interlaken() raises:
    var data = _kat_input()
    assert_equal(crc_compute_alg(CrcAlgorithm.crc_4_interlaken, data.unsafe_ptr(), len(data)), UInt64(0xB))

def test_crc_5_epc_c1g2() raises:
    var data = _kat_input()
    assert_equal(crc_compute_alg(CrcAlgorithm.crc_5_epc_c1g2, data.unsafe_ptr(), len(data)), UInt64(0x00))

def test_crc_5_g_704() raises:
    var data = _kat_input()
    assert_equal(crc_compute_alg(CrcAlgorithm.crc_5_g_704, data.unsafe_ptr(), len(data)), UInt64(0x07))

def test_crc_5_usb() raises:
    var data = _kat_input()
    assert_equal(crc_compute_alg(CrcAlgorithm.crc_5_usb, data.unsafe_ptr(), len(data)), UInt64(0x19))

def test_crc_6_cdma2000_a() raises:
    var data = _kat_input()
    assert_equal(crc_compute_alg(CrcAlgorithm.crc_6_cdma2000_a, data.unsafe_ptr(), len(data)), UInt64(0x0D))

def test_crc_6_cdma2000_b() raises:
    var data = _kat_input()
    assert_equal(crc_compute_alg(CrcAlgorithm.crc_6_cdma2000_b, data.unsafe_ptr(), len(data)), UInt64(0x3B))

def test_crc_6_darc() raises:
    var data = _kat_input()
    assert_equal(crc_compute_alg(CrcAlgorithm.crc_6_darc, data.unsafe_ptr(), len(data)), UInt64(0x26))

def test_crc_6_g_704() raises:
    var data = _kat_input()
    assert_equal(crc_compute_alg(CrcAlgorithm.crc_6_g_704, data.unsafe_ptr(), len(data)), UInt64(0x06))

def test_crc_6_gsm() raises:
    var data = _kat_input()
    assert_equal(crc_compute_alg(CrcAlgorithm.crc_6_gsm, data.unsafe_ptr(), len(data)), UInt64(0x13))

def test_crc_7_mmc() raises:
    var data = _kat_input()
    assert_equal(crc_compute_alg(CrcAlgorithm.crc_7_mmc, data.unsafe_ptr(), len(data)), UInt64(0x75))

def test_crc_7_rohc() raises:
    var data = _kat_input()
    assert_equal(crc_compute_alg(CrcAlgorithm.crc_7_rohc, data.unsafe_ptr(), len(data)), UInt64(0x53))

def test_crc_7_umts() raises:
    var data = _kat_input()
    assert_equal(crc_compute_alg(CrcAlgorithm.crc_7_umts, data.unsafe_ptr(), len(data)), UInt64(0x61))

def test_crc_8_autosar() raises:
    var data = _kat_input()
    assert_equal(crc_compute_alg(CrcAlgorithm.crc_8_autosar, data.unsafe_ptr(), len(data)), UInt64(0xDF))

def test_crc_8_bluetooth() raises:
    var data = _kat_input()
    assert_equal(crc_compute_alg(CrcAlgorithm.crc_8_bluetooth, data.unsafe_ptr(), len(data)), UInt64(0x26))

def test_crc_8_cdma2000() raises:
    var data = _kat_input()
    assert_equal(crc_compute_alg(CrcAlgorithm.crc_8_cdma2000, data.unsafe_ptr(), len(data)), UInt64(0xDA))

def test_crc_8_darc() raises:
    var data = _kat_input()
    assert_equal(crc_compute_alg(CrcAlgorithm.crc_8_darc, data.unsafe_ptr(), len(data)), UInt64(0x15))

def test_crc_8_dvb_s2() raises:
    var data = _kat_input()
    assert_equal(crc_compute_alg(CrcAlgorithm.crc_8_dvb_s2, data.unsafe_ptr(), len(data)), UInt64(0xBC))

def test_crc_8_gsm_a() raises:
    var data = _kat_input()
    assert_equal(crc_compute_alg(CrcAlgorithm.crc_8_gsm_a, data.unsafe_ptr(), len(data)), UInt64(0x37))

def test_crc_8_gsm_b() raises:
    var data = _kat_input()
    assert_equal(crc_compute_alg(CrcAlgorithm.crc_8_gsm_b, data.unsafe_ptr(), len(data)), UInt64(0x94))

def test_crc_8_hitag() raises:
    var data = _kat_input()
    assert_equal(crc_compute_alg(CrcAlgorithm.crc_8_hitag, data.unsafe_ptr(), len(data)), UInt64(0xB4))

def test_crc_8_i_432_1() raises:
    var data = _kat_input()
    assert_equal(crc_compute_alg(CrcAlgorithm.crc_8_i_432_1, data.unsafe_ptr(), len(data)), UInt64(0xA1))

def test_crc_8_i_code() raises:
    var data = _kat_input()
    assert_equal(crc_compute_alg(CrcAlgorithm.crc_8_i_code, data.unsafe_ptr(), len(data)), UInt64(0x7E))

def test_crc_8_lte() raises:
    var data = _kat_input()
    assert_equal(crc_compute_alg(CrcAlgorithm.crc_8_lte, data.unsafe_ptr(), len(data)), UInt64(0xEA))

def test_crc_8_maxim_dow() raises:
    var data = _kat_input()
    assert_equal(crc_compute_alg(CrcAlgorithm.crc_8_maxim_dow, data.unsafe_ptr(), len(data)), UInt64(0xA1))

def test_crc_8_mifare_mad() raises:
    var data = _kat_input()
    assert_equal(crc_compute_alg(CrcAlgorithm.crc_8_mifare_mad, data.unsafe_ptr(), len(data)), UInt64(0x99))

def test_crc_8_nrsc_5() raises:
    var data = _kat_input()
    assert_equal(crc_compute_alg(CrcAlgorithm.crc_8_nrsc_5, data.unsafe_ptr(), len(data)), UInt64(0xF7))

def test_crc_8_opensafety() raises:
    var data = _kat_input()
    assert_equal(crc_compute_alg(CrcAlgorithm.crc_8_opensafety, data.unsafe_ptr(), len(data)), UInt64(0x3E))

def test_crc_8_rohc() raises:
    var data = _kat_input()
    assert_equal(crc_compute_alg(CrcAlgorithm.crc_8_rohc, data.unsafe_ptr(), len(data)), UInt64(0xD0))

def test_crc_8_sae_j1850() raises:
    var data = _kat_input()
    assert_equal(crc_compute_alg(CrcAlgorithm.crc_8_sae_j1850, data.unsafe_ptr(), len(data)), UInt64(0x4B))

def test_crc_8_smbus() raises:
    var data = _kat_input()
    assert_equal(crc_compute_alg(CrcAlgorithm.crc_8_smbus, data.unsafe_ptr(), len(data)), UInt64(0xF4))

def test_crc_8_tech_3250() raises:
    var data = _kat_input()
    assert_equal(crc_compute_alg(CrcAlgorithm.crc_8_tech_3250, data.unsafe_ptr(), len(data)), UInt64(0x97))

def test_crc_8_wcdma() raises:
    var data = _kat_input()
    assert_equal(crc_compute_alg(CrcAlgorithm.crc_8_wcdma, data.unsafe_ptr(), len(data)), UInt64(0x25))

def test_crc_10_atm() raises:
    var data = _kat_input()
    assert_equal(crc_compute_alg(CrcAlgorithm.crc_10_atm, data.unsafe_ptr(), len(data)), UInt64(0x199))

def test_crc_10_cdma2000() raises:
    var data = _kat_input()
    assert_equal(crc_compute_alg(CrcAlgorithm.crc_10_cdma2000, data.unsafe_ptr(), len(data)), UInt64(0x233))

def test_crc_10_gsm() raises:
    var data = _kat_input()
    assert_equal(crc_compute_alg(CrcAlgorithm.crc_10_gsm, data.unsafe_ptr(), len(data)), UInt64(0x12A))

def test_crc_11_flexray() raises:
    var data = _kat_input()
    assert_equal(crc_compute_alg(CrcAlgorithm.crc_11_flexray, data.unsafe_ptr(), len(data)), UInt64(0x5A3))

def test_crc_11_umts() raises:
    var data = _kat_input()
    assert_equal(crc_compute_alg(CrcAlgorithm.crc_11_umts, data.unsafe_ptr(), len(data)), UInt64(0x061))

def test_crc_12_cdma2000() raises:
    var data = _kat_input()
    assert_equal(crc_compute_alg(CrcAlgorithm.crc_12_cdma2000, data.unsafe_ptr(), len(data)), UInt64(0xD4D))

def test_crc_12_dect() raises:
    var data = _kat_input()
    assert_equal(crc_compute_alg(CrcAlgorithm.crc_12_dect, data.unsafe_ptr(), len(data)), UInt64(0xF5B))

def test_crc_12_gsm() raises:
    var data = _kat_input()
    assert_equal(crc_compute_alg(CrcAlgorithm.crc_12_gsm, data.unsafe_ptr(), len(data)), UInt64(0xB34))

def test_crc_12_umts() raises:
    var data = _kat_input()
    assert_equal(crc_compute_alg(CrcAlgorithm.crc_12_umts, data.unsafe_ptr(), len(data)), UInt64(0xDAF))

def test_crc_13_bbc() raises:
    var data = _kat_input()
    assert_equal(crc_compute_alg(CrcAlgorithm.crc_13_bbc, data.unsafe_ptr(), len(data)), UInt64(0x04FA))

def test_crc_14_darc() raises:
    var data = _kat_input()
    assert_equal(crc_compute_alg(CrcAlgorithm.crc_14_darc, data.unsafe_ptr(), len(data)), UInt64(0x082D))

def test_crc_14_gsm() raises:
    var data = _kat_input()
    assert_equal(crc_compute_alg(CrcAlgorithm.crc_14_gsm, data.unsafe_ptr(), len(data)), UInt64(0x30AE))

def test_crc_15_can() raises:
    var data = _kat_input()
    assert_equal(crc_compute_alg(CrcAlgorithm.crc_15_can, data.unsafe_ptr(), len(data)), UInt64(0x059E))

def test_crc_15_mpt1327() raises:
    var data = _kat_input()
    assert_equal(crc_compute_alg(CrcAlgorithm.crc_15_mpt1327, data.unsafe_ptr(), len(data)), UInt64(0x2566))

def test_crc_16_arc() raises:
    var data = _kat_input()
    assert_equal(crc_compute_alg(CrcAlgorithm.crc_16_arc, data.unsafe_ptr(), len(data)), UInt64(0xBB3D))

def test_crc_16_cdma2000() raises:
    var data = _kat_input()
    assert_equal(crc_compute_alg(CrcAlgorithm.crc_16_cdma2000, data.unsafe_ptr(), len(data)), UInt64(0x4C06))

def test_crc_16_cms() raises:
    var data = _kat_input()
    assert_equal(crc_compute_alg(CrcAlgorithm.crc_16_cms, data.unsafe_ptr(), len(data)), UInt64(0xAEE7))

def test_crc_16_dds_110() raises:
    var data = _kat_input()
    assert_equal(crc_compute_alg(CrcAlgorithm.crc_16_dds_110, data.unsafe_ptr(), len(data)), UInt64(0x9ECF))

def test_crc_16_dect_r() raises:
    var data = _kat_input()
    assert_equal(crc_compute_alg(CrcAlgorithm.crc_16_dect_r, data.unsafe_ptr(), len(data)), UInt64(0x007E))

def test_crc_16_dect_x() raises:
    var data = _kat_input()
    assert_equal(crc_compute_alg(CrcAlgorithm.crc_16_dect_x, data.unsafe_ptr(), len(data)), UInt64(0x007F))

def test_crc_16_dnp() raises:
    var data = _kat_input()
    assert_equal(crc_compute_alg(CrcAlgorithm.crc_16_dnp, data.unsafe_ptr(), len(data)), UInt64(0xEA82))

def test_crc_16_en_13757() raises:
    var data = _kat_input()
    assert_equal(crc_compute_alg(CrcAlgorithm.crc_16_en_13757, data.unsafe_ptr(), len(data)), UInt64(0xC2B7))

def test_crc_16_genibus() raises:
    var data = _kat_input()
    assert_equal(crc_compute_alg(CrcAlgorithm.crc_16_genibus, data.unsafe_ptr(), len(data)), UInt64(0xD64E))

def test_crc_16_gsm() raises:
    var data = _kat_input()
    assert_equal(crc_compute_alg(CrcAlgorithm.crc_16_gsm, data.unsafe_ptr(), len(data)), UInt64(0xCE3C))

def test_crc_16_ibm_3740() raises:
    var data = _kat_input()
    assert_equal(crc_compute_alg(CrcAlgorithm.crc_16_ibm_3740, data.unsafe_ptr(), len(data)), UInt64(0x29B1))

def test_crc_16_ibm_sdlc() raises:
    var data = _kat_input()
    assert_equal(crc_compute_alg(CrcAlgorithm.crc_16_ibm_sdlc, data.unsafe_ptr(), len(data)), UInt64(0x906E))

def test_crc_16_iso_iec_14443_3_a() raises:
    var data = _kat_input()
    assert_equal(crc_compute_alg(CrcAlgorithm.crc_16_iso_iec_14443_3_a, data.unsafe_ptr(), len(data)), UInt64(0xBF05))

def test_crc_16_kermit() raises:
    var data = _kat_input()
    assert_equal(crc_compute_alg(CrcAlgorithm.crc_16_kermit, data.unsafe_ptr(), len(data)), UInt64(0x2189))

def test_crc_16_lj1200() raises:
    var data = _kat_input()
    assert_equal(crc_compute_alg(CrcAlgorithm.crc_16_lj1200, data.unsafe_ptr(), len(data)), UInt64(0xBDF4))

def test_crc_16_m17() raises:
    var data = _kat_input()
    assert_equal(crc_compute_alg(CrcAlgorithm.crc_16_m17, data.unsafe_ptr(), len(data)), UInt64(0x772B))

def test_crc_16_maxim_dow() raises:
    var data = _kat_input()
    assert_equal(crc_compute_alg(CrcAlgorithm.crc_16_maxim_dow, data.unsafe_ptr(), len(data)), UInt64(0x44C2))

def test_crc_16_mcrf4xx() raises:
    var data = _kat_input()
    assert_equal(crc_compute_alg(CrcAlgorithm.crc_16_mcrf4xx, data.unsafe_ptr(), len(data)), UInt64(0x6F91))

def test_crc_16_modbus() raises:
    var data = _kat_input()
    assert_equal(crc_compute_alg(CrcAlgorithm.crc_16_modbus, data.unsafe_ptr(), len(data)), UInt64(0x4B37))

def test_crc_16_nrsc_5() raises:
    var data = _kat_input()
    assert_equal(crc_compute_alg(CrcAlgorithm.crc_16_nrsc_5, data.unsafe_ptr(), len(data)), UInt64(0xA066))

def test_crc_16_opensafety_a() raises:
    var data = _kat_input()
    assert_equal(crc_compute_alg(CrcAlgorithm.crc_16_opensafety_a, data.unsafe_ptr(), len(data)), UInt64(0x5D38))

def test_crc_16_opensafety_b() raises:
    var data = _kat_input()
    assert_equal(crc_compute_alg(CrcAlgorithm.crc_16_opensafety_b, data.unsafe_ptr(), len(data)), UInt64(0x20FE))

def test_crc_16_profibus() raises:
    var data = _kat_input()
    assert_equal(crc_compute_alg(CrcAlgorithm.crc_16_profibus, data.unsafe_ptr(), len(data)), UInt64(0xA819))

def test_crc_16_riello() raises:
    var data = _kat_input()
    assert_equal(crc_compute_alg(CrcAlgorithm.crc_16_riello, data.unsafe_ptr(), len(data)), UInt64(0x63D0))

def test_crc_16_spi_fujitsu() raises:
    var data = _kat_input()
    assert_equal(crc_compute_alg(CrcAlgorithm.crc_16_spi_fujitsu, data.unsafe_ptr(), len(data)), UInt64(0xE5CC))

def test_crc_16_t10_dif() raises:
    var data = _kat_input()
    assert_equal(crc_compute_alg(CrcAlgorithm.crc_16_t10_dif, data.unsafe_ptr(), len(data)), UInt64(0xD0DB))

def test_crc_16_teledisk() raises:
    var data = _kat_input()
    assert_equal(crc_compute_alg(CrcAlgorithm.crc_16_teledisk, data.unsafe_ptr(), len(data)), UInt64(0x0FB3))

def test_crc_16_tms37157() raises:
    var data = _kat_input()
    assert_equal(crc_compute_alg(CrcAlgorithm.crc_16_tms37157, data.unsafe_ptr(), len(data)), UInt64(0x26B1))

def test_crc_16_umts() raises:
    var data = _kat_input()
    assert_equal(crc_compute_alg(CrcAlgorithm.crc_16_umts, data.unsafe_ptr(), len(data)), UInt64(0xFEE8))

def test_crc_16_usb() raises:
    var data = _kat_input()
    assert_equal(crc_compute_alg(CrcAlgorithm.crc_16_usb, data.unsafe_ptr(), len(data)), UInt64(0xB4C8))

def test_crc_16_xmodem() raises:
    var data = _kat_input()
    assert_equal(crc_compute_alg(CrcAlgorithm.crc_16_xmodem, data.unsafe_ptr(), len(data)), UInt64(0x31C3))

def test_crc_17_can_fd() raises:
    var data = _kat_input()
    assert_equal(crc_compute_alg(CrcAlgorithm.crc_17_can_fd, data.unsafe_ptr(), len(data)), UInt64(0x04F03))

def test_crc_21_can_fd() raises:
    var data = _kat_input()
    assert_equal(crc_compute_alg(CrcAlgorithm.crc_21_can_fd, data.unsafe_ptr(), len(data)), UInt64(0x0ED841))

def test_crc_24_ble() raises:
    var data = _kat_input()
    assert_equal(crc_compute_alg(CrcAlgorithm.crc_24_ble, data.unsafe_ptr(), len(data)), UInt64(0xC25A56))

def test_crc_24_flexray_a() raises:
    var data = _kat_input()
    assert_equal(crc_compute_alg(CrcAlgorithm.crc_24_flexray_a, data.unsafe_ptr(), len(data)), UInt64(0x7979BD))

def test_crc_24_flexray_b() raises:
    var data = _kat_input()
    assert_equal(crc_compute_alg(CrcAlgorithm.crc_24_flexray_b, data.unsafe_ptr(), len(data)), UInt64(0x1F23B8))

def test_crc_24_interlaken() raises:
    var data = _kat_input()
    assert_equal(crc_compute_alg(CrcAlgorithm.crc_24_interlaken, data.unsafe_ptr(), len(data)), UInt64(0xB4F3E6))

def test_crc_24_lte_a() raises:
    var data = _kat_input()
    assert_equal(crc_compute_alg(CrcAlgorithm.crc_24_lte_a, data.unsafe_ptr(), len(data)), UInt64(0xCDE703))

def test_crc_24_lte_b() raises:
    var data = _kat_input()
    assert_equal(crc_compute_alg(CrcAlgorithm.crc_24_lte_b, data.unsafe_ptr(), len(data)), UInt64(0x23EF52))

def test_crc_24_openpgp() raises:
    var data = _kat_input()
    assert_equal(crc_compute_alg(CrcAlgorithm.crc_24_openpgp, data.unsafe_ptr(), len(data)), UInt64(0x21CF02))

def test_crc_24_os_9() raises:
    var data = _kat_input()
    assert_equal(crc_compute_alg(CrcAlgorithm.crc_24_os_9, data.unsafe_ptr(), len(data)), UInt64(0x200FA5))

def test_crc_30_cdma() raises:
    var data = _kat_input()
    assert_equal(crc_compute_alg(CrcAlgorithm.crc_30_cdma, data.unsafe_ptr(), len(data)), UInt64(0x04C34ABF))

def test_crc_31_philips() raises:
    var data = _kat_input()
    assert_equal(crc_compute_alg(CrcAlgorithm.crc_31_philips, data.unsafe_ptr(), len(data)), UInt64(0x0CE9E46C))

def test_crc_32_aixm() raises:
    var data = _kat_input()
    assert_equal(crc_compute_alg(CrcAlgorithm.crc_32_aixm, data.unsafe_ptr(), len(data)), UInt64(0x3010BF7F))

def test_crc_32_autosar() raises:
    var data = _kat_input()
    assert_equal(crc_compute_alg(CrcAlgorithm.crc_32_autosar, data.unsafe_ptr(), len(data)), UInt64(0x1697D06A))

def test_crc_32_base91_d() raises:
    var data = _kat_input()
    assert_equal(crc_compute_alg(CrcAlgorithm.crc_32_base91_d, data.unsafe_ptr(), len(data)), UInt64(0x87315576))

def test_crc_32_bzip2() raises:
    var data = _kat_input()
    assert_equal(crc_compute_alg(CrcAlgorithm.crc_32_bzip2, data.unsafe_ptr(), len(data)), UInt64(0xFC891918))

def test_crc_32_cd_rom_edc() raises:
    var data = _kat_input()
    assert_equal(crc_compute_alg(CrcAlgorithm.crc_32_cd_rom_edc, data.unsafe_ptr(), len(data)), UInt64(0x6EC2EDC4))

def test_crc_32_cksum() raises:
    var data = _kat_input()
    assert_equal(crc_compute_alg(CrcAlgorithm.crc_32_cksum, data.unsafe_ptr(), len(data)), UInt64(0x765E7680))

def test_crc_32_iscsi() raises:
    var data = _kat_input()
    assert_equal(crc_compute_alg(CrcAlgorithm.crc_32_iscsi, data.unsafe_ptr(), len(data)), UInt64(0xE3069283))

def test_crc_32_iso_hdlc() raises:
    var data = _kat_input()
    assert_equal(crc_compute_alg(CrcAlgorithm.crc_32_iso_hdlc, data.unsafe_ptr(), len(data)), UInt64(0xCBF43926))

def test_crc_32_jamcrc() raises:
    var data = _kat_input()
    assert_equal(crc_compute_alg(CrcAlgorithm.crc_32_jamcrc, data.unsafe_ptr(), len(data)), UInt64(0x340BC6D9))

def test_crc_32_mef() raises:
    var data = _kat_input()
    assert_equal(crc_compute_alg(CrcAlgorithm.crc_32_mef, data.unsafe_ptr(), len(data)), UInt64(0xD2C22F51))

def test_crc_32_mpeg_2() raises:
    var data = _kat_input()
    assert_equal(crc_compute_alg(CrcAlgorithm.crc_32_mpeg_2, data.unsafe_ptr(), len(data)), UInt64(0x0376E6E7))

def test_crc_32_xfer() raises:
    var data = _kat_input()
    assert_equal(crc_compute_alg(CrcAlgorithm.crc_32_xfer, data.unsafe_ptr(), len(data)), UInt64(0xBD0BE338))

def test_crc_40_gsm() raises:
    var data = _kat_input()
    assert_equal(crc_compute_alg(CrcAlgorithm.crc_40_gsm, data.unsafe_ptr(), len(data)), UInt64(0xD4164FC646))

def test_crc_64_ecma_182() raises:
    var data = _kat_input()
    assert_equal(crc_compute_alg(CrcAlgorithm.crc_64_ecma_182, data.unsafe_ptr(), len(data)), UInt64(0x6C40DF5F0B497347))

def test_crc_64_go_iso() raises:
    var data = _kat_input()
    assert_equal(crc_compute_alg(CrcAlgorithm.crc_64_go_iso, data.unsafe_ptr(), len(data)), UInt64(0xB90956C775A41001))

def test_crc_64_ms() raises:
    var data = _kat_input()
    assert_equal(crc_compute_alg(CrcAlgorithm.crc_64_ms, data.unsafe_ptr(), len(data)), UInt64(0x75D4B74F024ECEEA))

def test_crc_64_nvme() raises:
    var data = _kat_input()
    assert_equal(crc_compute_alg(CrcAlgorithm.crc_64_nvme, data.unsafe_ptr(), len(data)), UInt64(0xAE8B14860A799888))

def test_crc_64_redis() raises:
    var data = _kat_input()
    assert_equal(crc_compute_alg(CrcAlgorithm.crc_64_redis, data.unsafe_ptr(), len(data)), UInt64(0xE9C6D914C4B8D9CA))

def test_crc_64_we() raises:
    var data = _kat_input()
    assert_equal(crc_compute_alg(CrcAlgorithm.crc_64_we, data.unsafe_ptr(), len(data)), UInt64(0x62EC59E3F1A4F00A))

def test_crc_64_xz() raises:
    var data = _kat_input()
    assert_equal(crc_compute_alg(CrcAlgorithm.crc_64_xz, data.unsafe_ptr(), len(data)), UInt64(0x995DC9BBDF1939FA))

def test_crc_catalog_metadata() raises:
    assert_equal(CRC_COUNT, 112)
    var algorithms = all_crc_algorithms()
    assert_equal(len(algorithms), CRC_COUNT)
    for i in range(len(algorithms)):
        var alg = algorithms[i]
        assert_true(String(crc_name(alg)).startswith("CRC-"))
        var params = crc_params(alg)
        assert_true(params.width >= 1 and params.width <= 64)


def test_crc_table_path_matches_bitwise() raises:
    var data = _kat_input()
    var algorithms = all_crc_algorithms()
    var aligned = 0
    for i in range(len(algorithms)):
        var alg = algorithms[i]
        var params = crc_params(alg)
        if params.width >= 8 and (params.width % 8) == 0:
            aligned += 1
            assert_equal(crc_compute_table(params, data.unsafe_ptr(), len(data)), params.check)
            assert_equal(crc_compute_alg_table(alg, data.unsafe_ptr(), len(data)), params.check)
    assert_true(aligned >= 70)


def test_crc_find_and_compute_named() raises:
    var data = _kat_input()
    assert_true(crc_find("CRC-32/ISO-HDLC") == CrcAlgorithm.crc_32_iso_hdlc)
    assert_true(crc_find("CRC-32C") == CrcAlgorithm.crc_32_iscsi)
    assert_true(crc_find("CRC-16/CCITT-FALSE") == CrcAlgorithm.crc_16_ibm_3740)
    assert_equal(crc_compute_named("CRC-32/ISO-HDLC", data.unsafe_ptr(), len(data)), UInt64(0xCBF43926))
    assert_equal(crc_compute_named("CRC-16/MODBUS", data.unsafe_ptr(), len(data)), UInt64(0x4B37))
    assert_equal(crc_compute_named("CRC-24/OPENPGP", data.unsafe_ptr(), len(data)), UInt64(0x21CF02))
    var raised = False
    try:
        _ = crc_find("CRC-99/INEXISTENTE")
    except HalError as error:
        raised = error.kind == HalErrorKind.not_found
    assert_true(raised)


def test_crc_empty_input_all_variants() raises:
    var empty: List[UInt8] = []
    var algorithms = all_crc_algorithms()
    for i in range(len(algorithms)):
        var alg = algorithms[i]
        var params = crc_params(alg)
        var mask = params.mask()
        var expected = params.init & mask
        var got = crc_compute_alg(alg, empty.unsafe_ptr(), 0)
        # La entrada vacía no procesa bits, pero sí aplica refout y xorout.
        if params.refout:
            var rev = UInt64(0)
            for b in range(params.width):
                if ((expected >> UInt64(b)) & UInt64(1)) != 0:
                    rev = rev | (UInt64(1) << UInt64(params.width - 1 - b))
            expected = rev
        expected = (expected ^ params.xorout) & mask
        assert_equal(got, expected)


def test_crc32_existing_backend_matches_catalog() raises:
    var data = _kat_input()
    var got = crc_compute_alg(CrcAlgorithm.crc_32_iscsi, data.unsafe_ptr(), len(data))
    assert_equal(got, UInt64(0xE3069283))
    assert_equal(got, crc_params(CrcAlgorithm.crc_32_iscsi).check)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
