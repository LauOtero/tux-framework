"""Utilidades genéricas de codec binario (`tux_framework.wire`).

- Lectura/escritura little-endian sin copias sobre punteros de bytes
  (independiente del orden de bytes del host, sin `byte_swap` en ruta).
- `crc32_ieee_two_segments`: CRC-32/ISO-HDLC de `cabecera || payload` sin
  copiar ni reprocesar la cabecera, usando `crc_compute_alg` (motor nativo)
  y `crc32_combine` (recombinación GF(2) en `tux_framework.crc.engine`).
"""

from std.memory import ImmPointer, MutPointer

from tux_framework.crc.catalog import CrcAlgorithm, crc_compute_alg, crc_params
from tux_framework.crc.engine import crc32_combine

comptime CRC32_ISO_HDLC: CrcAlgorithm = CrcAlgorithm.crc_32_iso_hdlc


# ---------------------------------------------------------------------------
# Serialización little-endian genérica (sin copias intermedias)
# ---------------------------------------------------------------------------
@inline(.always)
def write_u16_le(dst: MutPointer[UInt8, _], off: Int, v: UInt16):
    dst.unsafe_store(off, UInt8(v & UInt16(0xFF)))
    dst.unsafe_store(off + 1, UInt8((v >> UInt16(8)) & UInt16(0xFF)))


@inline(.always)
def write_u32_le(dst: MutPointer[UInt8, _], off: Int, v: UInt32):
    dst.unsafe_store(off, UInt8(v & UInt32(0xFF)))
    dst.unsafe_store(off + 1, UInt8((v >> UInt32(8)) & UInt32(0xFF)))
    dst.unsafe_store(off + 2, UInt8((v >> UInt32(16)) & UInt32(0xFF)))
    dst.unsafe_store(off + 3, UInt8((v >> UInt32(24)) & UInt32(0xFF)))


@inline(.always)
def write_u64_le(dst: MutPointer[UInt8, _], off: Int, v: UInt64):
    dst.unsafe_store(off, UInt8(v & UInt64(0xFF)))
    dst.unsafe_store(off + 1, UInt8((v >> UInt64(8)) & UInt64(0xFF)))
    dst.unsafe_store(off + 2, UInt8((v >> UInt64(16)) & UInt64(0xFF)))
    dst.unsafe_store(off + 3, UInt8((v >> UInt64(24)) & UInt64(0xFF)))
    dst.unsafe_store(off + 4, UInt8((v >> UInt64(32)) & UInt64(0xFF)))
    dst.unsafe_store(off + 5, UInt8((v >> UInt64(40)) & UInt64(0xFF)))
    dst.unsafe_store(off + 6, UInt8((v >> UInt64(48)) & UInt64(0xFF)))
    dst.unsafe_store(off + 7, UInt8((v >> UInt64(56)) & UInt64(0xFF)))


@inline(.always)
def read_u16_le(src: ImmPointer[UInt8, _], off: Int) -> UInt16:
    return UInt16(src.unsafe_load(off)) | (
        UInt16(src.unsafe_load(off + 1)) << UInt16(8)
    )


@inline(.always)
def read_u32_le(src: ImmPointer[UInt8, _], off: Int) -> UInt32:
    return (
        UInt32(src.unsafe_load(off))
        | (UInt32(src.unsafe_load(off + 1)) << UInt32(8))
        | (UInt32(src.unsafe_load(off + 2)) << UInt32(16))
        | (UInt32(src.unsafe_load(off + 3)) << UInt32(24))
    )


@inline(.always)
def read_u64_le(src: ImmPointer[UInt8, _], off: Int) -> UInt64:
    return (
        UInt64(src.unsafe_load(off))
        | (UInt64(src.unsafe_load(off + 1)) << UInt64(8))
        | (UInt64(src.unsafe_load(off + 2)) << UInt64(16))
        | (UInt64(src.unsafe_load(off + 3)) << UInt64(24))
        | (UInt64(src.unsafe_load(off + 4)) << UInt64(32))
        | (UInt64(src.unsafe_load(off + 5)) << UInt64(40))
        | (UInt64(src.unsafe_load(off + 6)) << UInt64(48))
        | (UInt64(src.unsafe_load(off + 7)) << UInt64(56))
    )


# ---------------------------------------------------------------------------
# CRC-32/ISO-HDLC de dos segmentos sobre el motor nativo de tux-framework
# ---------------------------------------------------------------------------
def crc32_ieee_two_segments(
    head: ImmPointer[UInt8, _],
    head_len: Int,
    payload: ImmPointer[UInt8, _],
    payload_len: Int,
) -> UInt32:
    """CRC-32/ISO-HDLC de dos segmentos contiguos lógicos sin copiarlos.

    Calcula el CRC de cada segmento con el motor nativo (`crc_compute_alg`
    sobre `CRC-32/ISO-HDLC`) y los combina en GF(2) sin reprocesar `head`.
    """
    var hc = UInt32(crc_compute_alg(CRC32_ISO_HDLC, head, head_len))
    if payload_len <= 0:
        return hc
    var pc = UInt32(crc_compute_alg(CRC32_ISO_HDLC, payload, payload_len))
    return crc32_combine(crc_params(CRC32_ISO_HDLC), hc, pc, payload_len)
