"""Catálogo generado de variantes CRC estándar (catálogo CRC RevEng).

Fuente: tools/crcgen/crc_catalog.csv (CRC RevEng, actualizado 2024-12-11).
Cubre los 112 algoritmos con ancho de 3 a 64 bits; CRC-82/DARC se excluye
porque el registro del motor es UInt64. Generado por:
tools/crcgen/generate_mojo_crc.py; no editar a mano.
"""

from std.collections import Array
from std.memory import ImmPointer

from contracts.errors import HalError, HalErrorKind
from tux_framework.crc.engine import crc_compute_auto, crc_compute_table
from tux_framework.crc.params import CrcParams

comptime CRC_COUNT = 112


enum CrcAlgorithm(Equatable, ImplicitlyCopyable):
    case crc_3_gsm
    case crc_3_rohc
    case crc_4_g_704
    case crc_4_interlaken
    case crc_5_epc_c1g2
    case crc_5_g_704
    case crc_5_usb
    case crc_6_cdma2000_a
    case crc_6_cdma2000_b
    case crc_6_darc
    case crc_6_g_704
    case crc_6_gsm
    case crc_7_mmc
    case crc_7_rohc
    case crc_7_umts
    case crc_8_autosar
    case crc_8_bluetooth
    case crc_8_cdma2000
    case crc_8_darc
    case crc_8_dvb_s2
    case crc_8_gsm_a
    case crc_8_gsm_b
    case crc_8_hitag
    case crc_8_i_432_1
    case crc_8_i_code
    case crc_8_lte
    case crc_8_maxim_dow
    case crc_8_mifare_mad
    case crc_8_nrsc_5
    case crc_8_opensafety
    case crc_8_rohc
    case crc_8_sae_j1850
    case crc_8_smbus
    case crc_8_tech_3250
    case crc_8_wcdma
    case crc_10_atm
    case crc_10_cdma2000
    case crc_10_gsm
    case crc_11_flexray
    case crc_11_umts
    case crc_12_cdma2000
    case crc_12_dect
    case crc_12_gsm
    case crc_12_umts
    case crc_13_bbc
    case crc_14_darc
    case crc_14_gsm
    case crc_15_can
    case crc_15_mpt1327
    case crc_16_arc
    case crc_16_cdma2000
    case crc_16_cms
    case crc_16_dds_110
    case crc_16_dect_r
    case crc_16_dect_x
    case crc_16_dnp
    case crc_16_en_13757
    case crc_16_genibus
    case crc_16_gsm
    case crc_16_ibm_3740
    case crc_16_ibm_sdlc
    case crc_16_iso_iec_14443_3_a
    case crc_16_kermit
    case crc_16_lj1200
    case crc_16_m17
    case crc_16_maxim_dow
    case crc_16_mcrf4xx
    case crc_16_modbus
    case crc_16_nrsc_5
    case crc_16_opensafety_a
    case crc_16_opensafety_b
    case crc_16_profibus
    case crc_16_riello
    case crc_16_spi_fujitsu
    case crc_16_t10_dif
    case crc_16_teledisk
    case crc_16_tms37157
    case crc_16_umts
    case crc_16_usb
    case crc_16_xmodem
    case crc_17_can_fd
    case crc_21_can_fd
    case crc_24_ble
    case crc_24_flexray_a
    case crc_24_flexray_b
    case crc_24_interlaken
    case crc_24_lte_a
    case crc_24_lte_b
    case crc_24_openpgp
    case crc_24_os_9
    case crc_30_cdma
    case crc_31_philips
    case crc_32_aixm
    case crc_32_autosar
    case crc_32_base91_d
    case crc_32_bzip2
    case crc_32_cd_rom_edc
    case crc_32_cksum
    case crc_32_iscsi
    case crc_32_iso_hdlc
    case crc_32_jamcrc
    case crc_32_mef
    case crc_32_mpeg_2
    case crc_32_xfer
    case crc_40_gsm
    case crc_64_ecma_182
    case crc_64_go_iso
    case crc_64_ms
    case crc_64_nvme
    case crc_64_redis
    case crc_64_we
    case crc_64_xz


def all_crc_algorithms() -> Array[CrcAlgorithm, CRC_COUNT]:
    """Devuelve todas las variantes registradas en orden del catálogo."""
    return [
        CrcAlgorithm.crc_3_gsm,
        CrcAlgorithm.crc_3_rohc,
        CrcAlgorithm.crc_4_g_704,
        CrcAlgorithm.crc_4_interlaken,
        CrcAlgorithm.crc_5_epc_c1g2,
        CrcAlgorithm.crc_5_g_704,
        CrcAlgorithm.crc_5_usb,
        CrcAlgorithm.crc_6_cdma2000_a,
        CrcAlgorithm.crc_6_cdma2000_b,
        CrcAlgorithm.crc_6_darc,
        CrcAlgorithm.crc_6_g_704,
        CrcAlgorithm.crc_6_gsm,
        CrcAlgorithm.crc_7_mmc,
        CrcAlgorithm.crc_7_rohc,
        CrcAlgorithm.crc_7_umts,
        CrcAlgorithm.crc_8_autosar,
        CrcAlgorithm.crc_8_bluetooth,
        CrcAlgorithm.crc_8_cdma2000,
        CrcAlgorithm.crc_8_darc,
        CrcAlgorithm.crc_8_dvb_s2,
        CrcAlgorithm.crc_8_gsm_a,
        CrcAlgorithm.crc_8_gsm_b,
        CrcAlgorithm.crc_8_hitag,
        CrcAlgorithm.crc_8_i_432_1,
        CrcAlgorithm.crc_8_i_code,
        CrcAlgorithm.crc_8_lte,
        CrcAlgorithm.crc_8_maxim_dow,
        CrcAlgorithm.crc_8_mifare_mad,
        CrcAlgorithm.crc_8_nrsc_5,
        CrcAlgorithm.crc_8_opensafety,
        CrcAlgorithm.crc_8_rohc,
        CrcAlgorithm.crc_8_sae_j1850,
        CrcAlgorithm.crc_8_smbus,
        CrcAlgorithm.crc_8_tech_3250,
        CrcAlgorithm.crc_8_wcdma,
        CrcAlgorithm.crc_10_atm,
        CrcAlgorithm.crc_10_cdma2000,
        CrcAlgorithm.crc_10_gsm,
        CrcAlgorithm.crc_11_flexray,
        CrcAlgorithm.crc_11_umts,
        CrcAlgorithm.crc_12_cdma2000,
        CrcAlgorithm.crc_12_dect,
        CrcAlgorithm.crc_12_gsm,
        CrcAlgorithm.crc_12_umts,
        CrcAlgorithm.crc_13_bbc,
        CrcAlgorithm.crc_14_darc,
        CrcAlgorithm.crc_14_gsm,
        CrcAlgorithm.crc_15_can,
        CrcAlgorithm.crc_15_mpt1327,
        CrcAlgorithm.crc_16_arc,
        CrcAlgorithm.crc_16_cdma2000,
        CrcAlgorithm.crc_16_cms,
        CrcAlgorithm.crc_16_dds_110,
        CrcAlgorithm.crc_16_dect_r,
        CrcAlgorithm.crc_16_dect_x,
        CrcAlgorithm.crc_16_dnp,
        CrcAlgorithm.crc_16_en_13757,
        CrcAlgorithm.crc_16_genibus,
        CrcAlgorithm.crc_16_gsm,
        CrcAlgorithm.crc_16_ibm_3740,
        CrcAlgorithm.crc_16_ibm_sdlc,
        CrcAlgorithm.crc_16_iso_iec_14443_3_a,
        CrcAlgorithm.crc_16_kermit,
        CrcAlgorithm.crc_16_lj1200,
        CrcAlgorithm.crc_16_m17,
        CrcAlgorithm.crc_16_maxim_dow,
        CrcAlgorithm.crc_16_mcrf4xx,
        CrcAlgorithm.crc_16_modbus,
        CrcAlgorithm.crc_16_nrsc_5,
        CrcAlgorithm.crc_16_opensafety_a,
        CrcAlgorithm.crc_16_opensafety_b,
        CrcAlgorithm.crc_16_profibus,
        CrcAlgorithm.crc_16_riello,
        CrcAlgorithm.crc_16_spi_fujitsu,
        CrcAlgorithm.crc_16_t10_dif,
        CrcAlgorithm.crc_16_teledisk,
        CrcAlgorithm.crc_16_tms37157,
        CrcAlgorithm.crc_16_umts,
        CrcAlgorithm.crc_16_usb,
        CrcAlgorithm.crc_16_xmodem,
        CrcAlgorithm.crc_17_can_fd,
        CrcAlgorithm.crc_21_can_fd,
        CrcAlgorithm.crc_24_ble,
        CrcAlgorithm.crc_24_flexray_a,
        CrcAlgorithm.crc_24_flexray_b,
        CrcAlgorithm.crc_24_interlaken,
        CrcAlgorithm.crc_24_lte_a,
        CrcAlgorithm.crc_24_lte_b,
        CrcAlgorithm.crc_24_openpgp,
        CrcAlgorithm.crc_24_os_9,
        CrcAlgorithm.crc_30_cdma,
        CrcAlgorithm.crc_31_philips,
        CrcAlgorithm.crc_32_aixm,
        CrcAlgorithm.crc_32_autosar,
        CrcAlgorithm.crc_32_base91_d,
        CrcAlgorithm.crc_32_bzip2,
        CrcAlgorithm.crc_32_cd_rom_edc,
        CrcAlgorithm.crc_32_cksum,
        CrcAlgorithm.crc_32_iscsi,
        CrcAlgorithm.crc_32_iso_hdlc,
        CrcAlgorithm.crc_32_jamcrc,
        CrcAlgorithm.crc_32_mef,
        CrcAlgorithm.crc_32_mpeg_2,
        CrcAlgorithm.crc_32_xfer,
        CrcAlgorithm.crc_40_gsm,
        CrcAlgorithm.crc_64_ecma_182,
        CrcAlgorithm.crc_64_go_iso,
        CrcAlgorithm.crc_64_ms,
        CrcAlgorithm.crc_64_nvme,
        CrcAlgorithm.crc_64_redis,
        CrcAlgorithm.crc_64_we,
        CrcAlgorithm.crc_64_xz,
    ]


def crc_name(alg: CrcAlgorithm) -> StaticString:
    """Nombre canónico de la variante (según CRC RevEng)."""
    match alg:
        case .crc_3_gsm:
            return "CRC-3/GSM"
        case .crc_3_rohc:
            return "CRC-3/ROHC"
        case .crc_4_g_704:
            return "CRC-4/G-704"
        case .crc_4_interlaken:
            return "CRC-4/INTERLAKEN"
        case .crc_5_epc_c1g2:
            return "CRC-5/EPC-C1G2"
        case .crc_5_g_704:
            return "CRC-5/G-704"
        case .crc_5_usb:
            return "CRC-5/USB"
        case .crc_6_cdma2000_a:
            return "CRC-6/CDMA2000-A"
        case .crc_6_cdma2000_b:
            return "CRC-6/CDMA2000-B"
        case .crc_6_darc:
            return "CRC-6/DARC"
        case .crc_6_g_704:
            return "CRC-6/G-704"
        case .crc_6_gsm:
            return "CRC-6/GSM"
        case .crc_7_mmc:
            return "CRC-7/MMC"
        case .crc_7_rohc:
            return "CRC-7/ROHC"
        case .crc_7_umts:
            return "CRC-7/UMTS"
        case .crc_8_autosar:
            return "CRC-8/AUTOSAR"
        case .crc_8_bluetooth:
            return "CRC-8/BLUETOOTH"
        case .crc_8_cdma2000:
            return "CRC-8/CDMA2000"
        case .crc_8_darc:
            return "CRC-8/DARC"
        case .crc_8_dvb_s2:
            return "CRC-8/DVB-S2"
        case .crc_8_gsm_a:
            return "CRC-8/GSM-A"
        case .crc_8_gsm_b:
            return "CRC-8/GSM-B"
        case .crc_8_hitag:
            return "CRC-8/HITAG"
        case .crc_8_i_432_1:
            return "CRC-8/I-432-1"
        case .crc_8_i_code:
            return "CRC-8/I-CODE"
        case .crc_8_lte:
            return "CRC-8/LTE"
        case .crc_8_maxim_dow:
            return "CRC-8/MAXIM-DOW"
        case .crc_8_mifare_mad:
            return "CRC-8/MIFARE-MAD"
        case .crc_8_nrsc_5:
            return "CRC-8/NRSC-5"
        case .crc_8_opensafety:
            return "CRC-8/OPENSAFETY"
        case .crc_8_rohc:
            return "CRC-8/ROHC"
        case .crc_8_sae_j1850:
            return "CRC-8/SAE-J1850"
        case .crc_8_smbus:
            return "CRC-8/SMBUS"
        case .crc_8_tech_3250:
            return "CRC-8/TECH-3250"
        case .crc_8_wcdma:
            return "CRC-8/WCDMA"
        case .crc_10_atm:
            return "CRC-10/ATM"
        case .crc_10_cdma2000:
            return "CRC-10/CDMA2000"
        case .crc_10_gsm:
            return "CRC-10/GSM"
        case .crc_11_flexray:
            return "CRC-11/FLEXRAY"
        case .crc_11_umts:
            return "CRC-11/UMTS"
        case .crc_12_cdma2000:
            return "CRC-12/CDMA2000"
        case .crc_12_dect:
            return "CRC-12/DECT"
        case .crc_12_gsm:
            return "CRC-12/GSM"
        case .crc_12_umts:
            return "CRC-12/UMTS"
        case .crc_13_bbc:
            return "CRC-13/BBC"
        case .crc_14_darc:
            return "CRC-14/DARC"
        case .crc_14_gsm:
            return "CRC-14/GSM"
        case .crc_15_can:
            return "CRC-15/CAN"
        case .crc_15_mpt1327:
            return "CRC-15/MPT1327"
        case .crc_16_arc:
            return "CRC-16/ARC"
        case .crc_16_cdma2000:
            return "CRC-16/CDMA2000"
        case .crc_16_cms:
            return "CRC-16/CMS"
        case .crc_16_dds_110:
            return "CRC-16/DDS-110"
        case .crc_16_dect_r:
            return "CRC-16/DECT-R"
        case .crc_16_dect_x:
            return "CRC-16/DECT-X"
        case .crc_16_dnp:
            return "CRC-16/DNP"
        case .crc_16_en_13757:
            return "CRC-16/EN-13757"
        case .crc_16_genibus:
            return "CRC-16/GENIBUS"
        case .crc_16_gsm:
            return "CRC-16/GSM"
        case .crc_16_ibm_3740:
            return "CRC-16/IBM-3740"
        case .crc_16_ibm_sdlc:
            return "CRC-16/IBM-SDLC"
        case .crc_16_iso_iec_14443_3_a:
            return "CRC-16/ISO-IEC-14443-3-A"
        case .crc_16_kermit:
            return "CRC-16/KERMIT"
        case .crc_16_lj1200:
            return "CRC-16/LJ1200"
        case .crc_16_m17:
            return "CRC-16/M17"
        case .crc_16_maxim_dow:
            return "CRC-16/MAXIM-DOW"
        case .crc_16_mcrf4xx:
            return "CRC-16/MCRF4XX"
        case .crc_16_modbus:
            return "CRC-16/MODBUS"
        case .crc_16_nrsc_5:
            return "CRC-16/NRSC-5"
        case .crc_16_opensafety_a:
            return "CRC-16/OPENSAFETY-A"
        case .crc_16_opensafety_b:
            return "CRC-16/OPENSAFETY-B"
        case .crc_16_profibus:
            return "CRC-16/PROFIBUS"
        case .crc_16_riello:
            return "CRC-16/RIELLO"
        case .crc_16_spi_fujitsu:
            return "CRC-16/SPI-FUJITSU"
        case .crc_16_t10_dif:
            return "CRC-16/T10-DIF"
        case .crc_16_teledisk:
            return "CRC-16/TELEDISK"
        case .crc_16_tms37157:
            return "CRC-16/TMS37157"
        case .crc_16_umts:
            return "CRC-16/UMTS"
        case .crc_16_usb:
            return "CRC-16/USB"
        case .crc_16_xmodem:
            return "CRC-16/XMODEM"
        case .crc_17_can_fd:
            return "CRC-17/CAN-FD"
        case .crc_21_can_fd:
            return "CRC-21/CAN-FD"
        case .crc_24_ble:
            return "CRC-24/BLE"
        case .crc_24_flexray_a:
            return "CRC-24/FLEXRAY-A"
        case .crc_24_flexray_b:
            return "CRC-24/FLEXRAY-B"
        case .crc_24_interlaken:
            return "CRC-24/INTERLAKEN"
        case .crc_24_lte_a:
            return "CRC-24/LTE-A"
        case .crc_24_lte_b:
            return "CRC-24/LTE-B"
        case .crc_24_openpgp:
            return "CRC-24/OPENPGP"
        case .crc_24_os_9:
            return "CRC-24/OS-9"
        case .crc_30_cdma:
            return "CRC-30/CDMA"
        case .crc_31_philips:
            return "CRC-31/PHILIPS"
        case .crc_32_aixm:
            return "CRC-32/AIXM"
        case .crc_32_autosar:
            return "CRC-32/AUTOSAR"
        case .crc_32_base91_d:
            return "CRC-32/BASE91-D"
        case .crc_32_bzip2:
            return "CRC-32/BZIP2"
        case .crc_32_cd_rom_edc:
            return "CRC-32/CD-ROM-EDC"
        case .crc_32_cksum:
            return "CRC-32/CKSUM"
        case .crc_32_iscsi:
            return "CRC-32/ISCSI"
        case .crc_32_iso_hdlc:
            return "CRC-32/ISO-HDLC"
        case .crc_32_jamcrc:
            return "CRC-32/JAMCRC"
        case .crc_32_mef:
            return "CRC-32/MEF"
        case .crc_32_mpeg_2:
            return "CRC-32/MPEG-2"
        case .crc_32_xfer:
            return "CRC-32/XFER"
        case .crc_40_gsm:
            return "CRC-40/GSM"
        case .crc_64_ecma_182:
            return "CRC-64/ECMA-182"
        case .crc_64_go_iso:
            return "CRC-64/GO-ISO"
        case .crc_64_ms:
            return "CRC-64/MS"
        case .crc_64_nvme:
            return "CRC-64/NVME"
        case .crc_64_redis:
            return "CRC-64/REDIS"
        case .crc_64_we:
            return "CRC-64/WE"
        case .crc_64_xz:
            return "CRC-64/XZ"


def crc_params(alg: CrcAlgorithm) -> CrcParams:
    """Parámetros oficiales (poly, init, refin, refout, xorout, check)."""
    match alg:
        case .crc_3_gsm:
            return CrcParams(3, UInt64(0x3), UInt64(0x0), False, False, UInt64(0x7), UInt64(0x4))
        case .crc_3_rohc:
            return CrcParams(3, UInt64(0x3), UInt64(0x7), True, True, UInt64(0x0), UInt64(0x6))
        case .crc_4_g_704:
            return CrcParams(4, UInt64(0x3), UInt64(0x0), True, True, UInt64(0x0), UInt64(0x7))
        case .crc_4_interlaken:
            return CrcParams(4, UInt64(0x3), UInt64(0xF), False, False, UInt64(0xF), UInt64(0xB))
        case .crc_5_epc_c1g2:
            return CrcParams(5, UInt64(0x09), UInt64(0x09), False, False, UInt64(0x00), UInt64(0x00))
        case .crc_5_g_704:
            return CrcParams(5, UInt64(0x15), UInt64(0x00), True, True, UInt64(0x00), UInt64(0x07))
        case .crc_5_usb:
            return CrcParams(5, UInt64(0x05), UInt64(0x1F), True, True, UInt64(0x1F), UInt64(0x19))
        case .crc_6_cdma2000_a:
            return CrcParams(6, UInt64(0x27), UInt64(0x3F), False, False, UInt64(0x00), UInt64(0x0D))
        case .crc_6_cdma2000_b:
            return CrcParams(6, UInt64(0x07), UInt64(0x3F), False, False, UInt64(0x00), UInt64(0x3B))
        case .crc_6_darc:
            return CrcParams(6, UInt64(0x19), UInt64(0x00), True, True, UInt64(0x00), UInt64(0x26))
        case .crc_6_g_704:
            return CrcParams(6, UInt64(0x03), UInt64(0x00), True, True, UInt64(0x00), UInt64(0x06))
        case .crc_6_gsm:
            return CrcParams(6, UInt64(0x2F), UInt64(0x00), False, False, UInt64(0x3F), UInt64(0x13))
        case .crc_7_mmc:
            return CrcParams(7, UInt64(0x09), UInt64(0x00), False, False, UInt64(0x00), UInt64(0x75))
        case .crc_7_rohc:
            return CrcParams(7, UInt64(0x4F), UInt64(0x7F), True, True, UInt64(0x00), UInt64(0x53))
        case .crc_7_umts:
            return CrcParams(7, UInt64(0x45), UInt64(0x00), False, False, UInt64(0x00), UInt64(0x61))
        case .crc_8_autosar:
            return CrcParams(8, UInt64(0x2F), UInt64(0xFF), False, False, UInt64(0xFF), UInt64(0xDF))
        case .crc_8_bluetooth:
            return CrcParams(8, UInt64(0xA7), UInt64(0x00), True, True, UInt64(0x00), UInt64(0x26))
        case .crc_8_cdma2000:
            return CrcParams(8, UInt64(0x9B), UInt64(0xFF), False, False, UInt64(0x00), UInt64(0xDA))
        case .crc_8_darc:
            return CrcParams(8, UInt64(0x39), UInt64(0x00), True, True, UInt64(0x00), UInt64(0x15))
        case .crc_8_dvb_s2:
            return CrcParams(8, UInt64(0xD5), UInt64(0x00), False, False, UInt64(0x00), UInt64(0xBC))
        case .crc_8_gsm_a:
            return CrcParams(8, UInt64(0x1D), UInt64(0x00), False, False, UInt64(0x00), UInt64(0x37))
        case .crc_8_gsm_b:
            return CrcParams(8, UInt64(0x49), UInt64(0x00), False, False, UInt64(0xFF), UInt64(0x94))
        case .crc_8_hitag:
            return CrcParams(8, UInt64(0x1D), UInt64(0xFF), False, False, UInt64(0x00), UInt64(0xB4))
        case .crc_8_i_432_1:
            return CrcParams(8, UInt64(0x07), UInt64(0x00), False, False, UInt64(0x55), UInt64(0xA1))
        case .crc_8_i_code:
            return CrcParams(8, UInt64(0x1D), UInt64(0xFD), False, False, UInt64(0x00), UInt64(0x7E))
        case .crc_8_lte:
            return CrcParams(8, UInt64(0x9B), UInt64(0x00), False, False, UInt64(0x00), UInt64(0xEA))
        case .crc_8_maxim_dow:
            return CrcParams(8, UInt64(0x31), UInt64(0x00), True, True, UInt64(0x00), UInt64(0xA1))
        case .crc_8_mifare_mad:
            return CrcParams(8, UInt64(0x1D), UInt64(0xC7), False, False, UInt64(0x00), UInt64(0x99))
        case .crc_8_nrsc_5:
            return CrcParams(8, UInt64(0x31), UInt64(0xFF), False, False, UInt64(0x00), UInt64(0xF7))
        case .crc_8_opensafety:
            return CrcParams(8, UInt64(0x2F), UInt64(0x00), False, False, UInt64(0x00), UInt64(0x3E))
        case .crc_8_rohc:
            return CrcParams(8, UInt64(0x07), UInt64(0xFF), True, True, UInt64(0x00), UInt64(0xD0))
        case .crc_8_sae_j1850:
            return CrcParams(8, UInt64(0x1D), UInt64(0xFF), False, False, UInt64(0xFF), UInt64(0x4B))
        case .crc_8_smbus:
            return CrcParams(8, UInt64(0x07), UInt64(0x00), False, False, UInt64(0x00), UInt64(0xF4))
        case .crc_8_tech_3250:
            return CrcParams(8, UInt64(0x1D), UInt64(0xFF), True, True, UInt64(0x00), UInt64(0x97))
        case .crc_8_wcdma:
            return CrcParams(8, UInt64(0x9B), UInt64(0x00), True, True, UInt64(0x00), UInt64(0x25))
        case .crc_10_atm:
            return CrcParams(10, UInt64(0x233), UInt64(0x000), False, False, UInt64(0x000), UInt64(0x199))
        case .crc_10_cdma2000:
            return CrcParams(10, UInt64(0x3D9), UInt64(0x3FF), False, False, UInt64(0x000), UInt64(0x233))
        case .crc_10_gsm:
            return CrcParams(10, UInt64(0x175), UInt64(0x000), False, False, UInt64(0x3FF), UInt64(0x12A))
        case .crc_11_flexray:
            return CrcParams(11, UInt64(0x385), UInt64(0x01A), False, False, UInt64(0x000), UInt64(0x5A3))
        case .crc_11_umts:
            return CrcParams(11, UInt64(0x307), UInt64(0x000), False, False, UInt64(0x000), UInt64(0x061))
        case .crc_12_cdma2000:
            return CrcParams(12, UInt64(0xF13), UInt64(0xFFF), False, False, UInt64(0x000), UInt64(0xD4D))
        case .crc_12_dect:
            return CrcParams(12, UInt64(0x80F), UInt64(0x000), False, False, UInt64(0x000), UInt64(0xF5B))
        case .crc_12_gsm:
            return CrcParams(12, UInt64(0xD31), UInt64(0x000), False, False, UInt64(0xFFF), UInt64(0xB34))
        case .crc_12_umts:
            return CrcParams(12, UInt64(0x80F), UInt64(0x000), False, True, UInt64(0x000), UInt64(0xDAF))
        case .crc_13_bbc:
            return CrcParams(13, UInt64(0x1CF5), UInt64(0x0000), False, False, UInt64(0x0000), UInt64(0x04FA))
        case .crc_14_darc:
            return CrcParams(14, UInt64(0x0805), UInt64(0x0000), True, True, UInt64(0x0000), UInt64(0x082D))
        case .crc_14_gsm:
            return CrcParams(14, UInt64(0x202D), UInt64(0x0000), False, False, UInt64(0x3FFF), UInt64(0x30AE))
        case .crc_15_can:
            return CrcParams(15, UInt64(0x4599), UInt64(0x0000), False, False, UInt64(0x0000), UInt64(0x059E))
        case .crc_15_mpt1327:
            return CrcParams(15, UInt64(0x6815), UInt64(0x0000), False, False, UInt64(0x0001), UInt64(0x2566))
        case .crc_16_arc:
            return CrcParams(16, UInt64(0x8005), UInt64(0x0000), True, True, UInt64(0x0000), UInt64(0xBB3D))
        case .crc_16_cdma2000:
            return CrcParams(16, UInt64(0xC867), UInt64(0xFFFF), False, False, UInt64(0x0000), UInt64(0x4C06))
        case .crc_16_cms:
            return CrcParams(16, UInt64(0x8005), UInt64(0xFFFF), False, False, UInt64(0x0000), UInt64(0xAEE7))
        case .crc_16_dds_110:
            return CrcParams(16, UInt64(0x8005), UInt64(0x800D), False, False, UInt64(0x0000), UInt64(0x9ECF))
        case .crc_16_dect_r:
            return CrcParams(16, UInt64(0x0589), UInt64(0x0000), False, False, UInt64(0x0001), UInt64(0x007E))
        case .crc_16_dect_x:
            return CrcParams(16, UInt64(0x0589), UInt64(0x0000), False, False, UInt64(0x0000), UInt64(0x007F))
        case .crc_16_dnp:
            return CrcParams(16, UInt64(0x3D65), UInt64(0x0000), True, True, UInt64(0xFFFF), UInt64(0xEA82))
        case .crc_16_en_13757:
            return CrcParams(16, UInt64(0x3D65), UInt64(0x0000), False, False, UInt64(0xFFFF), UInt64(0xC2B7))
        case .crc_16_genibus:
            return CrcParams(16, UInt64(0x1021), UInt64(0xFFFF), False, False, UInt64(0xFFFF), UInt64(0xD64E))
        case .crc_16_gsm:
            return CrcParams(16, UInt64(0x1021), UInt64(0x0000), False, False, UInt64(0xFFFF), UInt64(0xCE3C))
        case .crc_16_ibm_3740:
            return CrcParams(16, UInt64(0x1021), UInt64(0xFFFF), False, False, UInt64(0x0000), UInt64(0x29B1))
        case .crc_16_ibm_sdlc:
            return CrcParams(16, UInt64(0x1021), UInt64(0xFFFF), True, True, UInt64(0xFFFF), UInt64(0x906E))
        case .crc_16_iso_iec_14443_3_a:
            return CrcParams(16, UInt64(0x1021), UInt64(0xC6C6), True, True, UInt64(0x0000), UInt64(0xBF05))
        case .crc_16_kermit:
            return CrcParams(16, UInt64(0x1021), UInt64(0x0000), True, True, UInt64(0x0000), UInt64(0x2189))
        case .crc_16_lj1200:
            return CrcParams(16, UInt64(0x6F63), UInt64(0x0000), False, False, UInt64(0x0000), UInt64(0xBDF4))
        case .crc_16_m17:
            return CrcParams(16, UInt64(0x5935), UInt64(0xFFFF), False, False, UInt64(0x0000), UInt64(0x772B))
        case .crc_16_maxim_dow:
            return CrcParams(16, UInt64(0x8005), UInt64(0x0000), True, True, UInt64(0xFFFF), UInt64(0x44C2))
        case .crc_16_mcrf4xx:
            return CrcParams(16, UInt64(0x1021), UInt64(0xFFFF), True, True, UInt64(0x0000), UInt64(0x6F91))
        case .crc_16_modbus:
            return CrcParams(16, UInt64(0x8005), UInt64(0xFFFF), True, True, UInt64(0x0000), UInt64(0x4B37))
        case .crc_16_nrsc_5:
            return CrcParams(16, UInt64(0x080B), UInt64(0xFFFF), True, True, UInt64(0x0000), UInt64(0xA066))
        case .crc_16_opensafety_a:
            return CrcParams(16, UInt64(0x5935), UInt64(0x0000), False, False, UInt64(0x0000), UInt64(0x5D38))
        case .crc_16_opensafety_b:
            return CrcParams(16, UInt64(0x755B), UInt64(0x0000), False, False, UInt64(0x0000), UInt64(0x20FE))
        case .crc_16_profibus:
            return CrcParams(16, UInt64(0x1DCF), UInt64(0xFFFF), False, False, UInt64(0xFFFF), UInt64(0xA819))
        case .crc_16_riello:
            return CrcParams(16, UInt64(0x1021), UInt64(0xB2AA), True, True, UInt64(0x0000), UInt64(0x63D0))
        case .crc_16_spi_fujitsu:
            return CrcParams(16, UInt64(0x1021), UInt64(0x1D0F), False, False, UInt64(0x0000), UInt64(0xE5CC))
        case .crc_16_t10_dif:
            return CrcParams(16, UInt64(0x8BB7), UInt64(0x0000), False, False, UInt64(0x0000), UInt64(0xD0DB))
        case .crc_16_teledisk:
            return CrcParams(16, UInt64(0xA097), UInt64(0x0000), False, False, UInt64(0x0000), UInt64(0x0FB3))
        case .crc_16_tms37157:
            return CrcParams(16, UInt64(0x1021), UInt64(0x89EC), True, True, UInt64(0x0000), UInt64(0x26B1))
        case .crc_16_umts:
            return CrcParams(16, UInt64(0x8005), UInt64(0x0000), False, False, UInt64(0x0000), UInt64(0xFEE8))
        case .crc_16_usb:
            return CrcParams(16, UInt64(0x8005), UInt64(0xFFFF), True, True, UInt64(0xFFFF), UInt64(0xB4C8))
        case .crc_16_xmodem:
            return CrcParams(16, UInt64(0x1021), UInt64(0x0000), False, False, UInt64(0x0000), UInt64(0x31C3))
        case .crc_17_can_fd:
            return CrcParams(17, UInt64(0x1685B), UInt64(0x00000), False, False, UInt64(0x00000), UInt64(0x04F03))
        case .crc_21_can_fd:
            return CrcParams(21, UInt64(0x102899), UInt64(0x000000), False, False, UInt64(0x000000), UInt64(0x0ED841))
        case .crc_24_ble:
            return CrcParams(24, UInt64(0x00065B), UInt64(0x555555), True, True, UInt64(0x000000), UInt64(0xC25A56))
        case .crc_24_flexray_a:
            return CrcParams(24, UInt64(0x5D6DCB), UInt64(0xFEDCBA), False, False, UInt64(0x000000), UInt64(0x7979BD))
        case .crc_24_flexray_b:
            return CrcParams(24, UInt64(0x5D6DCB), UInt64(0xABCDEF), False, False, UInt64(0x000000), UInt64(0x1F23B8))
        case .crc_24_interlaken:
            return CrcParams(24, UInt64(0x328B63), UInt64(0xFFFFFF), False, False, UInt64(0xFFFFFF), UInt64(0xB4F3E6))
        case .crc_24_lte_a:
            return CrcParams(24, UInt64(0x864CFB), UInt64(0x000000), False, False, UInt64(0x000000), UInt64(0xCDE703))
        case .crc_24_lte_b:
            return CrcParams(24, UInt64(0x800063), UInt64(0x000000), False, False, UInt64(0x000000), UInt64(0x23EF52))
        case .crc_24_openpgp:
            return CrcParams(24, UInt64(0x864CFB), UInt64(0xB704CE), False, False, UInt64(0x000000), UInt64(0x21CF02))
        case .crc_24_os_9:
            return CrcParams(24, UInt64(0x800063), UInt64(0xFFFFFF), False, False, UInt64(0xFFFFFF), UInt64(0x200FA5))
        case .crc_30_cdma:
            return CrcParams(30, UInt64(0x2030B9C7), UInt64(0x3FFFFFFF), False, False, UInt64(0x3FFFFFFF), UInt64(0x04C34ABF))
        case .crc_31_philips:
            return CrcParams(31, UInt64(0x04C11DB7), UInt64(0x7FFFFFFF), False, False, UInt64(0x7FFFFFFF), UInt64(0x0CE9E46C))
        case .crc_32_aixm:
            return CrcParams(32, UInt64(0x814141AB), UInt64(0x00000000), False, False, UInt64(0x00000000), UInt64(0x3010BF7F))
        case .crc_32_autosar:
            return CrcParams(32, UInt64(0xF4ACFB13), UInt64(0xFFFFFFFF), True, True, UInt64(0xFFFFFFFF), UInt64(0x1697D06A))
        case .crc_32_base91_d:
            return CrcParams(32, UInt64(0xA833982B), UInt64(0xFFFFFFFF), True, True, UInt64(0xFFFFFFFF), UInt64(0x87315576))
        case .crc_32_bzip2:
            return CrcParams(32, UInt64(0x04C11DB7), UInt64(0xFFFFFFFF), False, False, UInt64(0xFFFFFFFF), UInt64(0xFC891918))
        case .crc_32_cd_rom_edc:
            return CrcParams(32, UInt64(0x8001801B), UInt64(0x00000000), True, True, UInt64(0x00000000), UInt64(0x6EC2EDC4))
        case .crc_32_cksum:
            return CrcParams(32, UInt64(0x04C11DB7), UInt64(0x00000000), False, False, UInt64(0xFFFFFFFF), UInt64(0x765E7680))
        case .crc_32_iscsi:
            return CrcParams(32, UInt64(0x1EDC6F41), UInt64(0xFFFFFFFF), True, True, UInt64(0xFFFFFFFF), UInt64(0xE3069283))
        case .crc_32_iso_hdlc:
            return CrcParams(32, UInt64(0x04C11DB7), UInt64(0xFFFFFFFF), True, True, UInt64(0xFFFFFFFF), UInt64(0xCBF43926))
        case .crc_32_jamcrc:
            return CrcParams(32, UInt64(0x04C11DB7), UInt64(0xFFFFFFFF), True, True, UInt64(0x00000000), UInt64(0x340BC6D9))
        case .crc_32_mef:
            return CrcParams(32, UInt64(0x741B8CD7), UInt64(0xFFFFFFFF), True, True, UInt64(0x00000000), UInt64(0xD2C22F51))
        case .crc_32_mpeg_2:
            return CrcParams(32, UInt64(0x04C11DB7), UInt64(0xFFFFFFFF), False, False, UInt64(0x00000000), UInt64(0x0376E6E7))
        case .crc_32_xfer:
            return CrcParams(32, UInt64(0x000000AF), UInt64(0x00000000), False, False, UInt64(0x00000000), UInt64(0xBD0BE338))
        case .crc_40_gsm:
            return CrcParams(40, UInt64(0x0004820009), UInt64(0x0000000000), False, False, UInt64(0xFFFFFFFFFF), UInt64(0xD4164FC646))
        case .crc_64_ecma_182:
            return CrcParams(64, UInt64(0x42F0E1EBA9EA3693), UInt64(0x0000000000000000), False, False, UInt64(0x0000000000000000), UInt64(0x6C40DF5F0B497347))
        case .crc_64_go_iso:
            return CrcParams(64, UInt64(0x000000000000001B), UInt64(0xFFFFFFFFFFFFFFFF), True, True, UInt64(0xFFFFFFFFFFFFFFFF), UInt64(0xB90956C775A41001))
        case .crc_64_ms:
            return CrcParams(64, UInt64(0x259C84CBA6426349), UInt64(0xFFFFFFFFFFFFFFFF), True, True, UInt64(0x0000000000000000), UInt64(0x75D4B74F024ECEEA))
        case .crc_64_nvme:
            return CrcParams(64, UInt64(0xAD93D23594C93659), UInt64(0xFFFFFFFFFFFFFFFF), True, True, UInt64(0xFFFFFFFFFFFFFFFF), UInt64(0xAE8B14860A799888))
        case .crc_64_redis:
            return CrcParams(64, UInt64(0xAD93D23594C935A9), UInt64(0x0000000000000000), True, True, UInt64(0x0000000000000000), UInt64(0xE9C6D914C4B8D9CA))
        case .crc_64_we:
            return CrcParams(64, UInt64(0x42F0E1EBA9EA3693), UInt64(0xFFFFFFFFFFFFFFFF), False, False, UInt64(0xFFFFFFFFFFFFFFFF), UInt64(0x62EC59E3F1A4F00A))
        case .crc_64_xz:
            return CrcParams(64, UInt64(0x42F0E1EBA9EA3693), UInt64(0xFFFFFFFFFFFFFFFF), True, True, UInt64(0xFFFFFFFFFFFFFFFF), UInt64(0x995DC9BBDF1939FA))


def crc_clmul_constants(alg: CrcAlgorithm) -> SIMD[DType.uint64, 8]:
    """Constantes CLMUL F^1..F^4: [x^128, x^192, ..., x^512, x^576] mod P."""
    match alg:
        case .crc_3_gsm:
            return SIMD[DType.uint64, 8](UInt64(0x4), UInt64(0x3), UInt64(0x6), UInt64(0x7), UInt64(0x5), UInt64(0x1), UInt64(0x2), UInt64(0x4))
        case .crc_3_rohc:
            return SIMD[DType.uint64, 8](UInt64(0x4), UInt64(0x3), UInt64(0x6), UInt64(0x7), UInt64(0x5), UInt64(0x1), UInt64(0x2), UInt64(0x4))
        case .crc_4_g_704:
            return SIMD[DType.uint64, 8](UInt64(0x5), UInt64(0xf), UInt64(0x2), UInt64(0x6), UInt64(0xa), UInt64(0xd), UInt64(0x4), UInt64(0xc))
        case .crc_4_interlaken:
            return SIMD[DType.uint64, 8](UInt64(0x5), UInt64(0xf), UInt64(0x2), UInt64(0x6), UInt64(0xa), UInt64(0xd), UInt64(0x4), UInt64(0xc))
        case .crc_5_epc_c1g2:
            return SIMD[DType.uint64, 8](UInt64(0x10), UInt64(0x12), UInt64(0x1a), UInt64(0x13), UInt64(0x1e), UInt64(0x3), UInt64(0xc), UInt64(0x19))
        case .crc_5_g_704:
            return SIMD[DType.uint64, 8](UInt64(0x16), UInt64(0x1c), UInt64(0x2), UInt64(0x15), UInt64(0x19), UInt64(0xd), UInt64(0x4), UInt64(0x1f))
        case .crc_5_usb:
            return SIMD[DType.uint64, 8](UInt64(0x10), UInt64(0xa), UInt64(0xd), UInt64(0x11), UInt64(0xe), UInt64(0x1d), UInt64(0x1b), UInt64(0x3))
        case .crc_6_cdma2000_a:
            return SIMD[DType.uint64, 8](UInt64(0x4), UInt64(0x8), UInt64(0x10), UInt64(0x20), UInt64(0x27), UInt64(0x29), UInt64(0x35), UInt64(0xd))
        case .crc_6_cdma2000_b:
            return SIMD[DType.uint64, 8](UInt64(0x10), UInt64(0x7), UInt64(0x1c), UInt64(0x37), UInt64(0x15), UInt64(0x13), UInt64(0xb), UInt64(0x2c))
        case .crc_6_darc:
            return SIMD[DType.uint64, 8](UInt64(0x10), UInt64(0x19), UInt64(0x3d), UInt64(0x1f), UInt64(0x25), UInt64(0x26), UInt64(0x2a), UInt64(0x1a))
        case .crc_6_g_704:
            return SIMD[DType.uint64, 8](UInt64(0x4), UInt64(0x8), UInt64(0x10), UInt64(0x20), UInt64(0x3), UInt64(0x6), UInt64(0xc), UInt64(0x18))
        case .crc_6_gsm:
            return SIMD[DType.uint64, 8](UInt64(0x10), UInt64(0x2f), UInt64(0xd), UInt64(0x34), UInt64(0xe), UInt64(0x38), UInt64(0x3e), UInt64(0x26))
        case .crc_7_mmc:
            return SIMD[DType.uint64, 8](UInt64(0x2), UInt64(0x28), UInt64(0x4), UInt64(0x50), UInt64(0x8), UInt64(0x29), UInt64(0x10), UInt64(0x52))
        case .crc_7_rohc:
            return SIMD[DType.uint64, 8](UInt64(0x4), UInt64(0x15), UInt64(0x10), UInt64(0x54), UInt64(0x40), UInt64(0x1), UInt64(0x51), UInt64(0x4))
        case .crc_7_umts:
            return SIMD[DType.uint64, 8](UInt64(0x4), UInt64(0x8), UInt64(0x10), UInt64(0x20), UInt64(0x40), UInt64(0x45), UInt64(0x4f), UInt64(0x5b))
        case .crc_8_autosar:
            return SIMD[DType.uint64, 8](UInt64(0x2), UInt64(0xc8), UInt64(0x4), UInt64(0xbf), UInt64(0x8), UInt64(0x51), UInt64(0x10), UInt64(0xa2))
        case .crc_8_bluetooth:
            return SIMD[DType.uint64, 8](UInt64(0x2), UInt64(0xc4), UInt64(0x4), UInt64(0x2f), UInt64(0x8), UInt64(0x5e), UInt64(0x10), UInt64(0xbc))
        case .crc_8_cdma2000:
            return SIMD[DType.uint64, 8](UInt64(0x2), UInt64(0xa1), UInt64(0x4), UInt64(0xd9), UInt64(0x8), UInt64(0x29), UInt64(0x10), UInt64(0x52))
        case .crc_8_darc:
            return SIMD[DType.uint64, 8](UInt64(0x72), UInt64(0x20), UInt64(0x2), UInt64(0x27), UInt64(0xe4), UInt64(0x40), UInt64(0x4), UInt64(0x4e))
        case .crc_8_dvb_s2:
            return SIMD[DType.uint64, 8](UInt64(0x57), UInt64(0x40), UInt64(0x92), UInt64(0xb9), UInt64(0x52), UInt64(0xda), UInt64(0x4c), UInt64(0x2c))
        case .crc_8_gsm_a:
            return SIMD[DType.uint64, 8](UInt64(0x85), UInt64(0x82), UInt64(0x2), UInt64(0xbe), UInt64(0x17), UInt64(0x19), UInt64(0x4), UInt64(0x61))
        case .crc_8_gsm_b:
            return SIMD[DType.uint64, 8](UInt64(0xf7), UInt64(0x43), UInt64(0xe3), UInt64(0x20), UInt64(0xf8), UInt64(0x38), UInt64(0xba), UInt64(0x2a))
        case .crc_8_hitag:
            return SIMD[DType.uint64, 8](UInt64(0x85), UInt64(0x82), UInt64(0x2), UInt64(0xbe), UInt64(0x17), UInt64(0x19), UInt64(0x4), UInt64(0x61))
        case .crc_8_i_432_1:
            return SIMD[DType.uint64, 8](UInt64(0x2), UInt64(0x26), UInt64(0x4), UInt64(0x4c), UInt64(0x8), UInt64(0x98), UInt64(0x10), UInt64(0x37))
        case .crc_8_i_code:
            return SIMD[DType.uint64, 8](UInt64(0x85), UInt64(0x82), UInt64(0x2), UInt64(0xbe), UInt64(0x17), UInt64(0x19), UInt64(0x4), UInt64(0x61))
        case .crc_8_lte:
            return SIMD[DType.uint64, 8](UInt64(0x2), UInt64(0xa1), UInt64(0x4), UInt64(0xd9), UInt64(0x8), UInt64(0x29), UInt64(0x10), UInt64(0x52))
        case .crc_8_maxim_dow:
            return SIMD[DType.uint64, 8](UInt64(0x2), UInt64(0x92), UInt64(0x4), UInt64(0x15), UInt64(0x8), UInt64(0x2a), UInt64(0x10), UInt64(0x54))
        case .crc_8_mifare_mad:
            return SIMD[DType.uint64, 8](UInt64(0x85), UInt64(0x82), UInt64(0x2), UInt64(0xbe), UInt64(0x17), UInt64(0x19), UInt64(0x4), UInt64(0x61))
        case .crc_8_nrsc_5:
            return SIMD[DType.uint64, 8](UInt64(0x2), UInt64(0x92), UInt64(0x4), UInt64(0x15), UInt64(0x8), UInt64(0x2a), UInt64(0x10), UInt64(0x54))
        case .crc_8_opensafety:
            return SIMD[DType.uint64, 8](UInt64(0x2), UInt64(0xc8), UInt64(0x4), UInt64(0xbf), UInt64(0x8), UInt64(0x51), UInt64(0x10), UInt64(0xa2))
        case .crc_8_rohc:
            return SIMD[DType.uint64, 8](UInt64(0x2), UInt64(0x26), UInt64(0x4), UInt64(0x4c), UInt64(0x8), UInt64(0x98), UInt64(0x10), UInt64(0x37))
        case .crc_8_sae_j1850:
            return SIMD[DType.uint64, 8](UInt64(0x85), UInt64(0x82), UInt64(0x2), UInt64(0xbe), UInt64(0x17), UInt64(0x19), UInt64(0x4), UInt64(0x61))
        case .crc_8_smbus:
            return SIMD[DType.uint64, 8](UInt64(0x2), UInt64(0x26), UInt64(0x4), UInt64(0x4c), UInt64(0x8), UInt64(0x98), UInt64(0x10), UInt64(0x37))
        case .crc_8_tech_3250:
            return SIMD[DType.uint64, 8](UInt64(0x85), UInt64(0x82), UInt64(0x2), UInt64(0xbe), UInt64(0x17), UInt64(0x19), UInt64(0x4), UInt64(0x61))
        case .crc_8_wcdma:
            return SIMD[DType.uint64, 8](UInt64(0x2), UInt64(0xa1), UInt64(0x4), UInt64(0xd9), UInt64(0x8), UInt64(0x29), UInt64(0x10), UInt64(0x52))
        case .crc_10_atm:
            return SIMD[DType.uint64, 8](UInt64(0x39d), UInt64(0x135), UInt64(0x2b4), UInt64(0x34a), UInt64(0x3e6), UInt64(0x7f), UInt64(0x2), UInt64(0xa4))
        case .crc_10_cdma2000:
            return SIMD[DType.uint64, 8](UInt64(0x227), UInt64(0x182), UInt64(0xef), UInt64(0x11b), UInt64(0x18e), UInt64(0x8a), UInt64(0x2), UInt64(0x3fd))
        case .crc_10_gsm:
            return SIMD[DType.uint64, 8](UInt64(0x1f8), UInt64(0x1f4), UInt64(0x2ea), UInt64(0x20), UInt64(0x2ba), UInt64(0x17c), UInt64(0xfc), UInt64(0xfa))
        case .crc_11_flexray:
            return SIMD[DType.uint64, 8](UInt64(0x10), UInt64(0x40), UInt64(0x100), UInt64(0x400), UInt64(0x70a), UInt64(0xa7), UInt64(0x29c), UInt64(0x1f5))
        case .crc_11_umts:
            return SIMD[DType.uint64, 8](UInt64(0x40c), UInt64(0x1a3), UInt64(0xec), UInt64(0x34a), UInt64(0x3fe), UInt64(0x7d1), UInt64(0x76f), UInt64(0x75))
        case .crc_12_cdma2000:
            return SIMD[DType.uint64, 8](UInt64(0xed7), UInt64(0x9fe), UInt64(0xfa2), UInt64(0x8f5), UInt64(0x499), UInt64(0x43a), UInt64(0xc08), UInt64(0x26))
        case .crc_12_dect:
            return SIMD[DType.uint64, 8](UInt64(0x9e), UInt64(0xba), UInt64(0x979), UInt64(0xce), UInt64(0xd69), UInt64(0xf08), UInt64(0xdff), UInt64(0xd84))
        case .crc_12_gsm:
            return SIMD[DType.uint64, 8](UInt64(0xa79), UInt64(0x9f), UInt64(0xf7a), UInt64(0x81c), UInt64(0xff3), UInt64(0x2c1), UInt64(0x25), UInt64(0x780))
        case .crc_12_umts:
            return SIMD[DType.uint64, 8](UInt64(0x9e), UInt64(0xba), UInt64(0x979), UInt64(0xce), UInt64(0xd69), UInt64(0xf08), UInt64(0xdff), UInt64(0xd84))
        case .crc_13_bbc:
            return SIMD[DType.uint64, 8](UInt64(0x162b), UInt64(0x51f), UInt64(0x1af), UInt64(0x14ea), UInt64(0x38a), UInt64(0x145b), UInt64(0x1536), UInt64(0x13c0))
        case .crc_14_darc:
            return SIMD[DType.uint64, 8](UInt64(0x174f), UInt64(0x2eb3), UInt64(0x2fac), UInt64(0x69b), UInt64(0x2aeb), UInt64(0x1475), UInt64(0xbaa), UInt64(0x1c7b))
        case .crc_14_gsm:
            return SIMD[DType.uint64, 8](UInt64(0x3a7a), UInt64(0x1440), UInt64(0x393b), UInt64(0x282f), UInt64(0x5da), UInt64(0x3cad), UInt64(0x2a82), UInt64(0x2f5f))
        case .crc_15_can:
            return SIMD[DType.uint64, 8](UInt64(0x2), UInt64(0x52f6), UInt64(0x4), UInt64(0x6075), UInt64(0x8), UInt64(0x573), UInt64(0x10), UInt64(0xae6))
        case .crc_15_mpt1327:
            return SIMD[DType.uint64, 8](UInt64(0x4), UInt64(0x8), UInt64(0x10), UInt64(0x20), UInt64(0x40), UInt64(0x80), UInt64(0x100), UInt64(0x200))
        case .crc_16_arc:
            return SIMD[DType.uint64, 8](UInt64(0x106), UInt64(0x1666), UInt64(0x8011), UInt64(0x9323), UInt64(0x926f), UInt64(0x4aaa), UInt64(0x8107), UInt64(0x1446))
        case .crc_16_cdma2000:
            return SIMD[DType.uint64, 8](UInt64(0xbe62), UInt64(0x8a80), UInt64(0x54ad), UInt64(0x9a2c), UInt64(0x8b85), UInt64(0x1381), UInt64(0x9449), UInt64(0x5f9c))
        case .crc_16_cms:
            return SIMD[DType.uint64, 8](UInt64(0x106), UInt64(0x1666), UInt64(0x8011), UInt64(0x9323), UInt64(0x926f), UInt64(0x4aaa), UInt64(0x8107), UInt64(0x1446))
        case .crc_16_dds_110:
            return SIMD[DType.uint64, 8](UInt64(0x106), UInt64(0x1666), UInt64(0x8011), UInt64(0x9323), UInt64(0x926f), UInt64(0x4aaa), UInt64(0x8107), UInt64(0x1446))
        case .crc_16_dect_r:
            return SIMD[DType.uint64, 8](UInt64(0xfc85), UInt64(0x9b74), UInt64(0x4), UInt64(0xcfe6), UInt64(0xfc8f), UInt64(0x66c2), UInt64(0x10), UInt64(0x3103))
        case .crc_16_dect_x:
            return SIMD[DType.uint64, 8](UInt64(0xfc85), UInt64(0x9b74), UInt64(0x4), UInt64(0xcfe6), UInt64(0xfc8f), UInt64(0x66c2), UInt64(0x10), UInt64(0x3103))
        case .crc_16_dnp:
            return SIMD[DType.uint64, 8](UInt64(0x1ef8), UInt64(0x7660), UInt64(0xf8c5), UInt64(0xf594), UInt64(0x398a), UInt64(0xb0f5), UInt64(0x831e), UInt64(0xd11c))
        case .crc_16_en_13757:
            return SIMD[DType.uint64, 8](UInt64(0x1ef8), UInt64(0x7660), UInt64(0xf8c5), UInt64(0xf594), UInt64(0x398a), UInt64(0xb0f5), UInt64(0x831e), UInt64(0xd11c))
        case .crc_16_genibus:
            return SIMD[DType.uint64, 8](UInt64(0xaefc), UInt64(0x650b), UInt64(0x8e29), UInt64(0x26aa), UInt64(0xcde2), UInt64(0x2535), UInt64(0x13fc), UInt64(0x8832))
        case .crc_16_gsm:
            return SIMD[DType.uint64, 8](UInt64(0xaefc), UInt64(0x650b), UInt64(0x8e29), UInt64(0x26aa), UInt64(0xcde2), UInt64(0x2535), UInt64(0x13fc), UInt64(0x8832))
        case .crc_16_ibm_3740:
            return SIMD[DType.uint64, 8](UInt64(0xaefc), UInt64(0x650b), UInt64(0x8e29), UInt64(0x26aa), UInt64(0xcde2), UInt64(0x2535), UInt64(0x13fc), UInt64(0x8832))
        case .crc_16_ibm_sdlc:
            return SIMD[DType.uint64, 8](UInt64(0xaefc), UInt64(0x650b), UInt64(0x8e29), UInt64(0x26aa), UInt64(0xcde2), UInt64(0x2535), UInt64(0x13fc), UInt64(0x8832))
        case .crc_16_iso_iec_14443_3_a:
            return SIMD[DType.uint64, 8](UInt64(0xaefc), UInt64(0x650b), UInt64(0x8e29), UInt64(0x26aa), UInt64(0xcde2), UInt64(0x2535), UInt64(0x13fc), UInt64(0x8832))
        case .crc_16_kermit:
            return SIMD[DType.uint64, 8](UInt64(0xaefc), UInt64(0x650b), UInt64(0x8e29), UInt64(0x26aa), UInt64(0xcde2), UInt64(0x2535), UInt64(0x13fc), UInt64(0x8832))
        case .crc_16_lj1200:
            return SIMD[DType.uint64, 8](UInt64(0xacb8), UInt64(0xbd6f), UInt64(0x2), UInt64(0xdee0), UInt64(0x3613), UInt64(0x15bd), UInt64(0x4), UInt64(0xd2a3))
        case .crc_16_m17:
            return SIMD[DType.uint64, 8](UInt64(0xc68a), UInt64(0x70b0), UInt64(0xac9a), UInt64(0xaa8e), UInt64(0x6345), UInt64(0x3858), UInt64(0x564d), UInt64(0x5547))
        case .crc_16_maxim_dow:
            return SIMD[DType.uint64, 8](UInt64(0x106), UInt64(0x1666), UInt64(0x8011), UInt64(0x9323), UInt64(0x926f), UInt64(0x4aaa), UInt64(0x8107), UInt64(0x1446))
        case .crc_16_mcrf4xx:
            return SIMD[DType.uint64, 8](UInt64(0xaefc), UInt64(0x650b), UInt64(0x8e29), UInt64(0x26aa), UInt64(0xcde2), UInt64(0x2535), UInt64(0x13fc), UInt64(0x8832))
        case .crc_16_modbus:
            return SIMD[DType.uint64, 8](UInt64(0x106), UInt64(0x1666), UInt64(0x8011), UInt64(0x9323), UInt64(0x926f), UInt64(0x4aaa), UInt64(0x8107), UInt64(0x1446))
        case .crc_16_nrsc_5:
            return SIMD[DType.uint64, 8](UInt64(0x290), UInt64(0x775b), UInt64(0x612c), UInt64(0xc9ec), UInt64(0x424d), UInt64(0x1d7c), UInt64(0xbc9c), UInt64(0x303c))
        case .crc_16_opensafety_a:
            return SIMD[DType.uint64, 8](UInt64(0xc68a), UInt64(0x70b0), UInt64(0xac9a), UInt64(0xaa8e), UInt64(0x6345), UInt64(0x3858), UInt64(0x564d), UInt64(0x5547))
        case .crc_16_opensafety_b:
            return SIMD[DType.uint64, 8](UInt64(0xe4ed), UInt64(0xc3dd), UInt64(0xb0d0), UInt64(0xea43), UInt64(0x25bf), UInt64(0xc355), UInt64(0x8e6e), UInt64(0xc8a))
        case .crc_16_profibus:
            return SIMD[DType.uint64, 8](UInt64(0x5b6a), UInt64(0x8a26), UInt64(0x9396), UInt64(0x94db), UInt64(0x58aa), UInt64(0x1d9a), UInt64(0xa87c), UInt64(0x2421))
        case .crc_16_riello:
            return SIMD[DType.uint64, 8](UInt64(0xaefc), UInt64(0x650b), UInt64(0x8e29), UInt64(0x26aa), UInt64(0xcde2), UInt64(0x2535), UInt64(0x13fc), UInt64(0x8832))
        case .crc_16_spi_fujitsu:
            return SIMD[DType.uint64, 8](UInt64(0xaefc), UInt64(0x650b), UInt64(0x8e29), UInt64(0x26aa), UInt64(0xcde2), UInt64(0x2535), UInt64(0x13fc), UInt64(0x8832))
        case .crc_16_t10_dif:
            return SIMD[DType.uint64, 8](UInt64(0xa010), UInt64(0x1faa), UInt64(0x857d), UInt64(0x7acc), UInt64(0x84da), UInt64(0x4a84), UInt64(0x1069), UInt64(0xdd31))
        case .crc_16_teledisk:
            return SIMD[DType.uint64, 8](UInt64(0x668c), UInt64(0xa9a2), UInt64(0xf295), UInt64(0xa79f), UInt64(0x1f1e), UInt64(0xd9ff), UInt64(0xccfb), UInt64(0x4cd4))
        case .crc_16_tms37157:
            return SIMD[DType.uint64, 8](UInt64(0xaefc), UInt64(0x650b), UInt64(0x8e29), UInt64(0x26aa), UInt64(0xcde2), UInt64(0x2535), UInt64(0x13fc), UInt64(0x8832))
        case .crc_16_umts:
            return SIMD[DType.uint64, 8](UInt64(0x106), UInt64(0x1666), UInt64(0x8011), UInt64(0x9323), UInt64(0x926f), UInt64(0x4aaa), UInt64(0x8107), UInt64(0x1446))
        case .crc_16_usb:
            return SIMD[DType.uint64, 8](UInt64(0x106), UInt64(0x1666), UInt64(0x8011), UInt64(0x9323), UInt64(0x926f), UInt64(0x4aaa), UInt64(0x8107), UInt64(0x1446))
        case .crc_16_xmodem:
            return SIMD[DType.uint64, 8](UInt64(0xaefc), UInt64(0x650b), UInt64(0x8e29), UInt64(0x26aa), UInt64(0xcde2), UInt64(0x2535), UInt64(0x13fc), UInt64(0x8832))
        case .crc_17_can_fd:
            return SIMD[DType.uint64, 8](UInt64(0x1a115), UInt64(0x3ee1), UInt64(0x2), UInt64(0x15cdb), UInt64(0x2a71), UInt64(0x7dc2), UInt64(0x4), UInt64(0x1d1ed))
        case .crc_21_can_fd:
            return SIMD[DType.uint64, 8](UInt64(0xf6709), UInt64(0x6606d), UInt64(0x1ae613), UInt64(0xf0f80), UInt64(0x5b003), UInt64(0x6efe4), UInt64(0x1eb0a6), UInt64(0x30ccd))
        case .crc_24_ble:
            return SIMD[DType.uint64, 8](UInt64(0xf30400), UInt64(0xdfcd45), UInt64(0x4c3794), UInt64(0x67d1eb), UInt64(0x93f39d), UInt64(0x2bd9ee), UInt64(0x576aeb), UInt64(0x78fc52))
        case .crc_24_flexray_a:
            return SIMD[DType.uint64, 8](UInt64(0xe762f3), UInt64(0x33fd8b), UInt64(0x69e63f), UInt64(0xa10b79), UInt64(0xd104b2), UInt64(0x5e6f7b), UInt64(0xc40595), UInt64(0xd1c5b))
        case .crc_24_flexray_b:
            return SIMD[DType.uint64, 8](UInt64(0xe762f3), UInt64(0x33fd8b), UInt64(0x69e63f), UInt64(0xa10b79), UInt64(0xd104b2), UInt64(0x5e6f7b), UInt64(0xc40595), UInt64(0xd1c5b))
        case .crc_24_interlaken:
            return SIMD[DType.uint64, 8](UInt64(0x26ceb5), UInt64(0x2fa44), UInt64(0x3de4d2), UInt64(0xd4db79), UInt64(0x8316da), UInt64(0x72817a), UInt64(0x1c29f1), UInt64(0xb876aa))
        case .crc_24_lte_a:
            return SIMD[DType.uint64, 8](UInt64(0x6243da), UInt64(0xb22b31), UInt64(0xcb800e), UInt64(0xd15ed7), UInt64(0x1cd94), UInt64(0x3b20e3), UInt64(0x7db43e), UInt64(0xb937a7))
        case .crc_24_lte_b:
            return SIMD[DType.uint64, 8](UInt64(0x942421), UInt64(0x1104), UInt64(0x562108), UInt64(0x34c72c), UInt64(0x810073), UInt64(0x684b0a), UInt64(0x662840), UInt64(0x81770b))
        case .crc_24_openpgp:
            return SIMD[DType.uint64, 8](UInt64(0x6243da), UInt64(0xb22b31), UInt64(0xcb800e), UInt64(0xd15ed7), UInt64(0x1cd94), UInt64(0x3b20e3), UInt64(0x7db43e), UInt64(0xb937a7))
        case .crc_24_os_9:
            return SIMD[DType.uint64, 8](UInt64(0x942421), UInt64(0x1104), UInt64(0x562108), UInt64(0x34c72c), UInt64(0x810073), UInt64(0x684b0a), UInt64(0x662840), UInt64(0x81770b))
        case .crc_30_cdma:
            return SIMD[DType.uint64, 8](UInt64(0x1a8534ee), UInt64(0x3740d60f), UInt64(0x25506a06), UInt64(0xc5a1df1), UInt64(0x15d1a093), UInt64(0x80aaa4d), UInt64(0x295ca2c7), UInt64(0x2bd788fb))
        case .crc_31_philips:
            return SIMD[DType.uint64, 8](UInt64(0x5ca90a5c), UInt64(0x1a338635), UInt64(0x3c4da576), UInt64(0x57290424), UInt64(0x16f49a2b), UInt64(0x23b785c3), UInt64(0x69e72752), UInt64(0x43f179c5))
        case .crc_32_aixm:
            return SIMD[DType.uint64, 8](UInt64(0xa1fa6bec), UInt64(0x5603a6bc), UInt64(0x2ffc5e91), UInt64(0x505740ef), UInt64(0x251293d7), UInt64(0x7c58233f), UInt64(0x6256aa77), UInt64(0x10115fa6))
        case .crc_32_autosar:
            return SIMD[DType.uint64, 8](UInt64(0x52e2a05), UInt64(0xbda13578), UInt64(0xdcc76058), UInt64(0xf8350d46), UInt64(0x46d30016), UInt64(0x12a0610), UInt64(0xe1d04ae3), UInt64(0x5ecf6cd1))
        case .crc_32_base91_d:
            return SIMD[DType.uint64, 8](UInt64(0x83e729fa), UInt64(0x130cd55), UInt64(0xc124f502), UInt64(0x924ba040), UInt64(0x3090df2c), UInt64(0x16cbc51), UInt64(0x7cb57c62), UInt64(0x1613f105))
        case .crc_32_bzip2:
            return SIMD[DType.uint64, 8](UInt64(0xe8a45605), UInt64(0xc5b9cd4c), UInt64(0x75be46b7), UInt64(0x569700e5), UInt64(0x8c3828a8), UInt64(0x64bf7a9b), UInt64(0xe6228b11), UInt64(0x8833794c))
        case .crc_32_cd_rom_edc:
            return SIMD[DType.uint64, 8](UInt64(0x8000810f), UInt64(0x1071074), UInt64(0x10014), UInt64(0x103152a), UInt64(0x81069471), UInt64(0x51e54ee), UInt64(0x8001810b), UInt64(0x80149437))
        case .crc_32_cksum:
            return SIMD[DType.uint64, 8](UInt64(0xe8a45605), UInt64(0xc5b9cd4c), UInt64(0x75be46b7), UInt64(0x569700e5), UInt64(0x8c3828a8), UInt64(0x64bf7a9b), UInt64(0xe6228b11), UInt64(0x8833794c))
        case .crc_32_iscsi:
            return SIMD[DType.uint64, 8](UInt64(0x18571d18), UInt64(0x6503ea99), UInt64(0x59a3508a), UInt64(0x7bba6798), UInt64(0xe6957b4d), UInt64(0xaa5eec4a), UInt64(0xaa97d41d), UInt64(0xa6955f31))
        case .crc_32_iso_hdlc:
            return SIMD[DType.uint64, 8](UInt64(0xe8a45605), UInt64(0xc5b9cd4c), UInt64(0x75be46b7), UInt64(0x569700e5), UInt64(0x8c3828a8), UInt64(0x64bf7a9b), UInt64(0xe6228b11), UInt64(0x8833794c))
        case .crc_32_jamcrc:
            return SIMD[DType.uint64, 8](UInt64(0xe8a45605), UInt64(0xc5b9cd4c), UInt64(0x75be46b7), UInt64(0x569700e5), UInt64(0x8c3828a8), UInt64(0x64bf7a9b), UInt64(0xe6228b11), UInt64(0x8833794c))
        case .crc_32_mef:
            return SIMD[DType.uint64, 8](UInt64(0x10f9d3fb), UInt64(0x21779771), UInt64(0xb8f4071), UInt64(0x80c94414), UInt64(0x7820a2c1), UInt64(0xda4f1d2a), UInt64(0x37e8223f), UInt64(0x59038b34))
        case .crc_32_mpeg_2:
            return SIMD[DType.uint64, 8](UInt64(0xe8a45605), UInt64(0xc5b9cd4c), UInt64(0x75be46b7), UInt64(0x569700e5), UInt64(0x8c3828a8), UInt64(0x64bf7a9b), UInt64(0xe6228b11), UInt64(0x8833794c))
        case .crc_32_xfer:
            return SIMD[DType.uint64, 8](UInt64(0x10101111), UInt64(0x1157936a), UInt64(0xae01ae01), UInt64(0x1b5e0b2c), UInt64(0xeea043a7), UInt64(0x87c8bdd7), UInt64(0x1bd81099), UInt64(0x5b5ae0c7))
        case .crc_40_gsm:
            return SIMD[DType.uint64, 8](UInt64(0x5c4a809895), UInt64(0xb7b9016e72), UInt64(0xd9b081b369), UInt64(0xac59a158b3), UInt64(0x4191818323), UInt64(0x69bf80db7f), UInt64(0x82e3810587), UInt64(0xbb780176d))
        case .crc_64_ecma_182:
            return SIMD[DType.uint64, 8](UInt64(0x5f5c3c7eb52fab6), UInt64(0x4eb938a7d257740e), UInt64(0x571bee0a227ef92b), UInt64(0x44bef2a201b5200c), UInt64(0x54819d8713758b2c), UInt64(0x4a6b90073eb0af5a), UInt64(0x5f6843ca540df020), UInt64(0xddf4b6981205b83f))
        case .crc_64_go_iso:
            return SIMD[DType.uint64, 8](UInt64(0x145), UInt64(0x1db7), UInt64(0x11011), UInt64(0x1ab1ab), UInt64(0x1514515), UInt64(0x1c6db6c7), UInt64(0x101000101), UInt64(0x1b1b001b1b))
        case .crc_64_ms:
            return SIMD[DType.uint64, 8](UInt64(0xd3c33e9b00367daf), UInt64(0x38bb5a01c0bd757e), UInt64(0x3ae6be5108957a1c), UInt64(0x785bc2d5fd202308), UInt64(0x8cbc00ce029629ed), UInt64(0xd158e752c8015e55), UInt64(0xa5e49b6af0c5cb83), UInt64(0x2b7a33df1e34ecdf))
        case .crc_64_nvme:
            return SIMD[DType.uint64, 8](UInt64(0x6b08c948f0dd2f08), UInt64(0x8578ba97f0476ae), UInt64(0x644bd74573ba0f0e), UInt64(0x15e409234e87a1a), UInt64(0xf3bfc1a64bec9d3), UInt64(0x1e0a4b0ee06bd77a), UInt64(0xb4414e6a0488488c), UInt64(0xa42a30f19b669860))
        case .crc_64_redis:
            return SIMD[DType.uint64, 8](UInt64(0x4445ed2750017038), UInt64(0x698b74157cfbd736), UInt64(0x96f2236e317179ee), UInt64(0xf00839aa0dd64bac), UInt64(0x3b60d00dcb1099bc), UInt64(0x44bf1f468c53b9a3), UInt64(0x4e501e58ca43d25e), UInt64(0x13c961588f27f643))
        case .crc_64_we:
            return SIMD[DType.uint64, 8](UInt64(0x5f5c3c7eb52fab6), UInt64(0x4eb938a7d257740e), UInt64(0x571bee0a227ef92b), UInt64(0x44bef2a201b5200c), UInt64(0x54819d8713758b2c), UInt64(0x4a6b90073eb0af5a), UInt64(0x5f6843ca540df020), UInt64(0xddf4b6981205b83f))
        case .crc_64_xz:
            return SIMD[DType.uint64, 8](UInt64(0x5f5c3c7eb52fab6), UInt64(0x4eb938a7d257740e), UInt64(0x571bee0a227ef92b), UInt64(0x44bef2a201b5200c), UInt64(0x54819d8713758b2c), UInt64(0x4a6b90073eb0af5a), UInt64(0x5f6843ca540df020), UInt64(0xddf4b6981205b83f))


def crc_fold_constants(alg: CrcAlgorithm) -> SIMD[DType.uint64, 2]:
    """Constantes precomputadas de folding CLMUL: [x^128 mod P, x^192 mod P]."""
    var c = crc_clmul_constants(alg)
    return SIMD[DType.uint64, 2](c[0], c[1])


def crc_k64(alg: CrcAlgorithm) -> UInt64:
    """Constante de reducción K64 = x^64 mod P para folding CLMUL."""
    match alg:
        case .crc_3_gsm:
            return UInt64(0x2)
        case .crc_3_rohc:
            return UInt64(0x2)
        case .crc_4_g_704:
            return UInt64(0x3)
        case .crc_4_interlaken:
            return UInt64(0x3)
        case .crc_5_epc_c1g2:
            return UInt64(0x4)
        case .crc_5_g_704:
            return UInt64(0x10)
        case .crc_5_usb:
            return UInt64(0x4)
        case .crc_6_cdma2000_a:
            return UInt64(0x2)
        case .crc_6_cdma2000_b:
            return UInt64(0x4)
        case .crc_6_darc:
            return UInt64(0x4)
        case .crc_6_g_704:
            return UInt64(0x2)
        case .crc_6_gsm:
            return UInt64(0x4)
        case .crc_7_mmc:
            return UInt64(0x14)
        case .crc_7_rohc:
            return UInt64(0x51)
        case .crc_7_umts:
            return UInt64(0x2)
        case .crc_8_autosar:
            return UInt64(0x64)
        case .crc_8_bluetooth:
            return UInt64(0x62)
        case .crc_8_cdma2000:
            return UInt64(0x9d)
        case .crc_8_darc:
            return UInt64(0x8f)
        case .crc_8_dvb_s2:
            return UInt64(0x43)
        case .crc_8_gsm_a:
            return UInt64(0x5f)
        case .crc_8_gsm_b:
            return UInt64(0xf1)
        case .crc_8_hitag:
            return UInt64(0x5f)
        case .crc_8_i_432_1:
            return UInt64(0x13)
        case .crc_8_i_code:
            return UInt64(0x5f)
        case .crc_8_lte:
            return UInt64(0x9d)
        case .crc_8_maxim_dow:
            return UInt64(0x49)
        case .crc_8_mifare_mad:
            return UInt64(0x5f)
        case .crc_8_nrsc_5:
            return UInt64(0x49)
        case .crc_8_opensafety:
            return UInt64(0x64)
        case .crc_8_rohc:
            return UInt64(0x13)
        case .crc_8_sae_j1850:
            return UInt64(0x5f)
        case .crc_8_smbus:
            return UInt64(0x13)
        case .crc_8_tech_3250:
            return UInt64(0x5f)
        case .crc_8_wcdma:
            return UInt64(0x9d)
        case .crc_10_atm:
            return UInt64(0x52)
        case .crc_10_cdma2000:
            return UInt64(0x212)
        case .crc_10_gsm:
            return UInt64(0x2f8)
        case .crc_11_flexray:
            return UInt64(0x4)
        case .crc_11_umts:
            return UInt64(0x5fb)
        case .crc_12_cdma2000:
            return UInt64(0x1b7)
        case .crc_12_dect:
            return UInt64(0x645)
        case .crc_12_gsm:
            return UInt64(0xeda)
        case .crc_12_umts:
            return UInt64(0x645)
        case .crc_13_bbc:
            return UInt64(0x7b2)
        case .crc_14_darc:
            return UInt64(0x2674)
        case .crc_14_gsm:
            return UInt64(0xd96)
        case .crc_15_can:
            return UInt64(0x297b)
        case .crc_15_mpt1327:
            return UInt64(0x2)
        case .crc_16_arc:
            return UInt64(0x8113)
        case .crc_16_cdma2000:
            return UInt64(0x62e2)
        case .crc_16_cms:
            return UInt64(0x8113)
        case .crc_16_dds_110:
            return UInt64(0x8113)
        case .crc_16_dect_r:
            return UInt64(0xb13d)
        case .crc_16_dect_x:
            return UInt64(0xb13d)
        case .crc_16_dnp:
            return UInt64(0xf23f)
        case .crc_16_en_13757:
            return UInt64(0xf23f)
        case .crc_16_genibus:
            return UInt64(0xb861)
        case .crc_16_gsm:
            return UInt64(0xb861)
        case .crc_16_ibm_3740:
            return UInt64(0xb861)
        case .crc_16_ibm_sdlc:
            return UInt64(0xb861)
        case .crc_16_iso_iec_14443_3_a:
            return UInt64(0xb861)
        case .crc_16_kermit:
            return UInt64(0xb861)
        case .crc_16_lj1200:
            return UInt64(0x6f70)
        case .crc_16_m17:
            return UInt64(0xc29)
        case .crc_16_maxim_dow:
            return UInt64(0x8113)
        case .crc_16_mcrf4xx:
            return UInt64(0xb861)
        case .crc_16_modbus:
            return UInt64(0x8113)
        case .crc_16_nrsc_5:
            return UInt64(0x2a71)
        case .crc_16_opensafety_a:
            return UInt64(0xc29)
        case .crc_16_opensafety_b:
            return UInt64(0x3fac)
        case .crc_16_profibus:
            return UInt64(0x9521)
        case .crc_16_riello:
            return UInt64(0xb861)
        case .crc_16_spi_fujitsu:
            return UInt64(0xb861)
        case .crc_16_t10_dif:
            return UInt64(0xf249)
        case .crc_16_teledisk:
            return UInt64(0xdf6)
        case .crc_16_tms37157:
            return UInt64(0xb861)
        case .crc_16_umts:
            return UInt64(0x8113)
        case .crc_16_usb:
            return UInt64(0x8113)
        case .crc_16_xmodem:
            return UInt64(0xb861)
        case .crc_17_can_fd:
            return UInt64(0x11a40)
        case .crc_21_can_fd:
            return UInt64(0x1c1c15)
        case .crc_24_ble:
            return UInt64(0x39bfeb)
        case .crc_24_flexray_a:
            return UInt64(0x84515c)
        case .crc_24_flexray_b:
            return UInt64(0x84515c)
        case .crc_24_interlaken:
            return UInt64(0x9c3fa2)
        case .crc_24_lte_a:
            return UInt64(0x36eb3d)
        case .crc_24_lte_b:
            return UInt64(0x40420)
        case .crc_24_openpgp:
            return UInt64(0x36eb3d)
        case .crc_24_os_9:
            return UInt64(0x40420)
        case .crc_30_cdma:
            return UInt64(0x33fca03b)
        case .crc_31_philips:
            return UInt64(0x46479722)
        case .crc_32_aixm:
            return UInt64(0xb1efc5f6)
        case .crc_32_autosar:
            return UInt64(0x6cd561b)
        case .crc_32_base91_d:
            return UInt64(0x9fe12de6)
        case .crc_32_bzip2:
            return UInt64(0x490d678d)
        case .crc_32_cd_rom_edc:
            return UInt64(0x8001811f)
        case .crc_32_cksum:
            return UInt64(0x490d678d)
        case .crc_32_iscsi:
            return UInt64(0x3aab4576)
        case .crc_32_iso_hdlc:
            return UInt64(0x490d678d)
        case .crc_32_jamcrc:
            return UInt64(0x490d678d)
        case .crc_32_mef:
            return UInt64(0x64d54630)
        case .crc_32_mpeg_2:
            return UInt64(0x490d678d)
        case .crc_32_xfer:
            return UInt64(0x4455)
        case .crc_40_gsm:
            return UInt64(0x1049042092)
        case .crc_64_ecma_182:
            return UInt64(0x42f0e1eba9ea3693)
        case .crc_64_go_iso:
            return UInt64(0x1b)
        case .crc_64_ms:
            return UInt64(0x259c84cba6426349)
        case .crc_64_nvme:
            return UInt64(0xad93d23594c93659)
        case .crc_64_redis:
            return UInt64(0xad93d23594c935a9)
        case .crc_64_we:
            return UInt64(0x42f0e1eba9ea3693)
        case .crc_64_xz:
            return UInt64(0x42f0e1eba9ea3693)


def crc_winit(alg: CrcAlgorithm) -> UInt64:
    """Estado inicial en dominio desplazado W0 = init * x^-w mod P (CLMUL)."""
    match alg:
        case .crc_3_gsm:
            return UInt64(0x0)
        case .crc_3_rohc:
            return UInt64(0x4)
        case .crc_4_g_704:
            return UInt64(0x0)
        case .crc_4_interlaken:
            return UInt64(0x5)
        case .crc_5_epc_c1g2:
            return UInt64(0x1)
        case .crc_5_g_704:
            return UInt64(0x0)
        case .crc_5_usb:
            return UInt64(0x11)
        case .crc_6_cdma2000_a:
            return UInt64(0x3e)
        case .crc_6_cdma2000_b:
            return UInt64(0x9)
        case .crc_6_darc:
            return UInt64(0x0)
        case .crc_6_g_704:
            return UInt64(0x0)
        case .crc_6_gsm:
            return UInt64(0x0)
        case .crc_7_mmc:
            return UInt64(0x0)
        case .crc_7_rohc:
            return UInt64(0x7f)
        case .crc_7_umts:
            return UInt64(0x0)
        case .crc_8_autosar:
            return UInt64(0x7d)
        case .crc_8_bluetooth:
            return UInt64(0x0)
        case .crc_8_cdma2000:
            return UInt64(0x21)
        case .crc_8_darc:
            return UInt64(0x0)
        case .crc_8_dvb_s2:
            return UInt64(0x0)
        case .crc_8_gsm_a:
            return UInt64(0x0)
        case .crc_8_gsm_b:
            return UInt64(0x0)
        case .crc_8_hitag:
            return UInt64(0x7e)
        case .crc_8_i_432_1:
            return UInt64(0x0)
        case .crc_8_i_code:
            return UInt64(0x65)
        case .crc_8_lte:
            return UInt64(0x0)
        case .crc_8_maxim_dow:
            return UInt64(0x0)
        case .crc_8_mifare_mad:
            return UInt64(0x67)
        case .crc_8_nrsc_5:
            return UInt64(0xfc)
        case .crc_8_opensafety:
            return UInt64(0x0)
        case .crc_8_rohc:
            return UInt64(0x48)
        case .crc_8_sae_j1850:
            return UInt64(0x7e)
        case .crc_8_smbus:
            return UInt64(0x0)
        case .crc_8_tech_3250:
            return UInt64(0x7e)
        case .crc_8_wcdma:
            return UInt64(0x0)
        case .crc_10_atm:
            return UInt64(0x0)
        case .crc_10_cdma2000:
            return UInt64(0x59)
        case .crc_10_gsm:
            return UInt64(0x0)
        case .crc_11_flexray:
            return UInt64(0x76a)
        case .crc_11_umts:
            return UInt64(0x0)
        case .crc_12_cdma2000:
            return UInt64(0x462)
        case .crc_12_dect:
            return UInt64(0x0)
        case .crc_12_gsm:
            return UInt64(0x0)
        case .crc_12_umts:
            return UInt64(0x0)
        case .crc_13_bbc:
            return UInt64(0x0)
        case .crc_14_darc:
            return UInt64(0x0)
        case .crc_14_gsm:
            return UInt64(0x0)
        case .crc_15_can:
            return UInt64(0x0)
        case .crc_15_mpt1327:
            return UInt64(0x0)
        case .crc_16_arc:
            return UInt64(0x0)
        case .crc_16_cdma2000:
            return UInt64(0x411)
        case .crc_16_cms:
            return UInt64(0xeaa8)
        case .crc_16_dds_110:
            return UInt64(0xffff)
        case .crc_16_dect_r:
            return UInt64(0x0)
        case .crc_16_dect_x:
            return UInt64(0x0)
        case .crc_16_dnp:
            return UInt64(0x0)
        case .crc_16_en_13757:
            return UInt64(0x0)
        case .crc_16_genibus:
            return UInt64(0x84cf)
        case .crc_16_gsm:
            return UInt64(0x0)
        case .crc_16_ibm_3740:
            return UInt64(0x84cf)
        case .crc_16_ibm_sdlc:
            return UInt64(0x84cf)
        case .crc_16_iso_iec_14443_3_a:
            return UInt64(0x606a)
        case .crc_16_kermit:
            return UInt64(0x0)
        case .crc_16_lj1200:
            return UInt64(0x0)
        case .crc_16_m17:
            return UInt64(0x36e6)
        case .crc_16_maxim_dow:
            return UInt64(0x0)
        case .crc_16_mcrf4xx:
            return UInt64(0x84cf)
        case .crc_16_modbus:
            return UInt64(0xeaa8)
        case .crc_16_nrsc_5:
            return UInt64(0xd87e)
        case .crc_16_opensafety_a:
            return UInt64(0x0)
        case .crc_16_opensafety_b:
            return UInt64(0x0)
        case .crc_16_profibus:
            return UInt64(0x63cc)
        case .crc_16_riello:
            return UInt64(0xe109)
        case .crc_16_spi_fujitsu:
            return UInt64(0xffff)
        case .crc_16_t10_dif:
            return UInt64(0x0)
        case .crc_16_teledisk:
            return UInt64(0x0)
        case .crc_16_tms37157:
            return UInt64(0xc832)
        case .crc_16_umts:
            return UInt64(0x0)
        case .crc_16_usb:
            return UInt64(0xeaa8)
        case .crc_16_xmodem:
            return UInt64(0x0)
        case .crc_17_can_fd:
            return UInt64(0x0)
        case .crc_21_can_fd:
            return UInt64(0x0)
        case .crc_24_ble:
            return UInt64(0xa771df)
        case .crc_24_flexray_a:
            return UInt64(0x1624bb)
        case .crc_24_flexray_b:
            return UInt64(0x67d13f)
        case .crc_24_interlaken:
            return UInt64(0xae35c4)
        case .crc_24_lte_a:
            return UInt64(0x0)
        case .crc_24_lte_b:
            return UInt64(0x0)
        case .crc_24_openpgp:
            return UInt64(0xb111c9)
        case .crc_24_os_9:
            return UInt64(0xb83e20)
        case .crc_30_cdma:
            return UInt64(0x20c2f48a)
        case .crc_31_philips:
            return UInt64(0x45dbd238)
        case .crc_32_aixm:
            return UInt64(0x0)
        case .crc_32_autosar:
            return UInt64(0x6eb1ad55)
        case .crc_32_base91_d:
            return UInt64(0x45270551)
        case .crc_32_bzip2:
            return UInt64(0x46af6449)
        case .crc_32_cd_rom_edc:
            return UInt64(0x0)
        case .crc_32_cksum:
            return UInt64(0x0)
        case .crc_32_iscsi:
            return UInt64(0x2a26f826)
        case .crc_32_iso_hdlc:
            return UInt64(0x46af6449)
        case .crc_32_jamcrc:
            return UInt64(0x46af6449)
        case .crc_32_mef:
            return UInt64(0xcbece537)
        case .crc_32_mpeg_2:
            return UInt64(0x46af6449)
        case .crc_32_xfer:
            return UInt64(0x0)
        case .crc_40_gsm:
            return UInt64(0x0)
        case .crc_64_ecma_182:
            return UInt64(0x0)
        case .crc_64_go_iso:
            return UInt64(0xd0bd0bd0bd0bd0b7)
        case .crc_64_ms:
            return UInt64(0xe351f5bb495af6a7)
        case .crc_64_nvme:
            return UInt64(0x74aa9c499f51e04a)
        case .crc_64_redis:
            return UInt64(0x0)
        case .crc_64_we:
            return UInt64(0x5facf9ae1837a90f)
        case .crc_64_xz:
            return UInt64(0x5facf9ae1837a90f)


def crc_compute_alg(alg: CrcAlgorithm, src: ImmPointer[UInt8, _], n: Int) -> UInt64:
    """Calcula el CRC con la ruta software optimizada de la variante."""
    return crc_compute_auto(crc_params(alg), src, n)


def crc_compute_alg_table(alg: CrcAlgorithm, src: ImmPointer[UInt8, _], n: Int) -> UInt64:
    """Calcula el CRC con la ruta de tabla de 256 entradas."""
    return crc_compute_table(crc_params(alg), src, n)


def crc_find(name: String) raises HalError -> CrcAlgorithm:
    """Busca una variante por nombre canónico o alias estándar."""
    if name == "CRC-32":
        return CrcAlgorithm.crc_32_iso_hdlc
    if name == "CRC-32C":
        return CrcAlgorithm.crc_32_iscsi
    if name == "CRC-32C/iSCSI":
        return CrcAlgorithm.crc_32_iscsi
    if name == "CRC-16/CCITT-FALSE":
        return CrcAlgorithm.crc_16_ibm_3740
    if name == "CRC-16/Modbus":
        return CrcAlgorithm.crc_16_modbus
    var algorithms = all_crc_algorithms()
    for i in range(len(algorithms)):
        var alg = algorithms[i]
        if String(crc_name(alg)) == name:
            return alg
    raise HalError(
        kind=HalErrorKind.not_found,
        detail="variante CRC no encontrada: " + name,
        device=-1,
    )


def crc_compute_named(name: String, src: ImmPointer[UInt8, _], n: Int) raises HalError -> UInt64:
    """Resuelve la variante por nombre y calcula el CRC."""
    return crc_compute_alg(crc_find(name), src, n)
