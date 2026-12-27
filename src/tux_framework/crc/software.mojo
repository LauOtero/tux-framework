"""Kernels CRC-32 reflejados optimizados por software (slicing-by-8).

Las tablas se materializan en tiempo de compilación y residen en `.rodata`
(`global_constant`), por lo que no hay asignación ni inicialización en runtime.
Cada iteración procesa 8 bytes con 8 accesos a tabla (1 acceso/byte) y un
número fijo de operaciones, sin ramas dependientes del contenido.
"""

from std.builtin.globals import global_constant
from std.collections import Array
from std.memory import ImmPointer

comptime CRC32C_POLY_REFLECTED: UInt32 = 0x82F63B78
comptime CRC32_IEEE_POLY_REFLECTED: UInt32 = 0xEDB88320
comptime SLICING_TABLES: Int = 16
comptime SLICING_TABLE_ENTRIES: Int = SLICING_TABLES * 256


def _build_slicing_table(
    poly: UInt32,
) -> Array[UInt32, SLICING_TABLE_ENTRIES]:
    """Construye las 16 tablas de 256 entradas de slicing-by-16 (compilación)."""
    var tables = Array[UInt32, SLICING_TABLE_ENTRIES](fill=UInt32(0))
    for i in range(256):
        var c = UInt32(i)
        for _ in range(8):
            if (c & UInt32(1)) != 0:
                c = (c >> UInt32(1)) ^ poly
            else:
                c = c >> UInt32(1)
        tables[i] = c
    for k in range(1, SLICING_TABLES):
        var prev = (k - 1) * 256
        var cur = k * 256
        for i in range(256):
            var v = tables[prev + i]
            tables[cur + i] = (v >> UInt32(8)) ^ tables[
                Int(v & UInt32(0xFF))
            ]
    return tables^


comptime CRC32C_SLICING16: Array[UInt32, SLICING_TABLE_ENTRIES] = (
    _build_slicing_table(CRC32C_POLY_REFLECTED)
)
comptime CRC32_IEEE_SLICING16: Array[UInt32, SLICING_TABLE_ENTRIES] = (
    _build_slicing_table(CRC32_IEEE_POLY_REFLECTED)
)


@inline(.always)
def load64_le(src: ImmPointer[UInt8, _], i: Int) -> UInt64:
    """Carga 8 bytes en orden little-endian con alineación 1.

    La combinación de bytes se reconoce como un único `movq`/`ldr` en los
    compiladores optimizadores, manteniendo la seguridad para punteros
    desalineados y el orden de bytes definido.
    """
    # SAFETY: el llamador garantiza i + 8 <= n.
    var s = src.unsafe_load[width=8, alignment=1](i)
    return (
        UInt64(s[0])
        | (UInt64(s[1]) << UInt64(8))
        | (UInt64(s[2]) << UInt64(16))
        | (UInt64(s[3]) << UInt64(24))
        | (UInt64(s[4]) << UInt64(32))
        | (UInt64(s[5]) << UInt64(40))
        | (UInt64(s[6]) << UInt64(48))
        | (UInt64(s[7]) << UInt64(56))
    )


@inline(.always)
def _crc32_slicing_run(
    src: ImmPointer[UInt8, _],
    n: Int,
    state: UInt32,
    xorout: UInt32,
    table: Array[UInt32, SLICING_TABLE_ENTRIES],
) -> UInt32:
    """Núcleo slicing-by-16 para polinomios CRC-32 reflejados."""
    var crc = state
    var i = 0
    # SAFETY: el bucle solo accede a [i, i+16) cuando i + 16 <= n.
    while i + 16 <= n:
        var w0 = load64_le(src, i)
        var w1 = load64_le(src, i + 8)
        var lo0 = UInt32(w0 & UInt64(0xFFFFFFFF))
        var hi0 = UInt32(w0 >> UInt64(32))
        var lo1 = UInt32(w1 & UInt64(0xFFFFFFFF))
        var hi1 = UInt32(w1 >> UInt64(32))
        crc = crc ^ lo0
        crc = (
            table.unsafe_get(15 * 256 + Int(crc & UInt32(0xFF)))
            ^ table.unsafe_get(
                14 * 256 + Int((crc >> UInt32(8)) & UInt32(0xFF))
            )
            ^ table.unsafe_get(
                13 * 256 + Int((crc >> UInt32(16)) & UInt32(0xFF))
            )
            ^ table.unsafe_get(
                12 * 256 + Int((crc >> UInt32(24)) & UInt32(0xFF))
            )
            ^ table.unsafe_get(11 * 256 + Int(hi0 & UInt32(0xFF)))
            ^ table.unsafe_get(
                10 * 256 + Int((hi0 >> UInt32(8)) & UInt32(0xFF))
            )
            ^ table.unsafe_get(
                9 * 256 + Int((hi0 >> UInt32(16)) & UInt32(0xFF))
            )
            ^ table.unsafe_get(
                8 * 256 + Int((hi0 >> UInt32(24)) & UInt32(0xFF))
            )
            ^ table.unsafe_get(7 * 256 + Int(lo1 & UInt32(0xFF)))
            ^ table.unsafe_get(
                6 * 256 + Int((lo1 >> UInt32(8)) & UInt32(0xFF))
            )
            ^ table.unsafe_get(
                5 * 256 + Int((lo1 >> UInt32(16)) & UInt32(0xFF))
            )
            ^ table.unsafe_get(
                4 * 256 + Int((lo1 >> UInt32(24)) & UInt32(0xFF))
            )
            ^ table.unsafe_get(3 * 256 + Int(hi1 & UInt32(0xFF)))
            ^ table.unsafe_get(
                2 * 256 + Int((hi1 >> UInt32(8)) & UInt32(0xFF))
            )
            ^ table.unsafe_get(
                1 * 256 + Int((hi1 >> UInt32(16)) & UInt32(0xFF))
            )
            ^ table.unsafe_get(
                Int((hi1 >> UInt32(24)) & UInt32(0xFF))
            )
        )
        i += 16
    # SAFETY: i <= n; solo se lee [i, i+8) con i + 8 <= n.
    while i + 8 <= n:
        var w = load64_le(src, i)
        var lo = UInt32(w & UInt64(0xFFFFFFFF))
        var hi = UInt32(w >> UInt64(32))
        crc = crc ^ lo
        crc = (
            table.unsafe_get(7 * 256 + Int(crc & UInt32(0xFF)))
            ^ table.unsafe_get(
                6 * 256 + Int((crc >> UInt32(8)) & UInt32(0xFF))
            )
            ^ table.unsafe_get(
                5 * 256 + Int((crc >> UInt32(16)) & UInt32(0xFF))
            )
            ^ table.unsafe_get(
                4 * 256 + Int((crc >> UInt32(24)) & UInt32(0xFF))
            )
            ^ table.unsafe_get(3 * 256 + Int(hi & UInt32(0xFF)))
            ^ table.unsafe_get(
                2 * 256 + Int((hi >> UInt32(8)) & UInt32(0xFF))
            )
            ^ table.unsafe_get(
                1 * 256 + Int((hi >> UInt32(16)) & UInt32(0xFF))
            )
            ^ table.unsafe_get(
                Int((hi >> UInt32(24)) & UInt32(0xFF))
            )
        )
        i += 8
    # SAFETY: i <= n; solo se lee src[i] con i < n.
    while i < n:
        var idx = Int((crc ^ UInt32(src.unsafe_load(i))) & UInt32(0xFF))
        crc = (crc >> UInt32(8)) ^ table.unsafe_get(idx)
        i += 1
    return crc ^ xorout


def crc32c_slicing8(
    src: ImmPointer[UInt8, _],
    n: Int,
    init: UInt32 = 0xFFFFFFFF,
    xorout: UInt32 = 0xFFFFFFFF,
) -> UInt32:
    """CRC-32C (Castagnoli) con slicing-by-16 sobre tablas precomputadas.

    `init` y `xorout` siguen la semántica reflejada habitual de la instrucción
    CRC32 (igual que `cpu_simd.crc32c`). Para el modelo canónico de `CrcParams`
    el llamador debe reflejar `init` antes de invocar a este núcleo.
    """
    if n <= 0:
        return init ^ xorout
    ref table = global_constant[CRC32C_SLICING16]()
    return _crc32_slicing_run(src, n, init, xorout, table)


def crc32_ieee_slicing8(
    src: ImmPointer[UInt8, _],
    n: Int,
    init: UInt32 = 0xFFFFFFFF,
    xorout: UInt32 = 0xFFFFFFFF,
) -> UInt32:
    """CRC-32/ISO-HDLC (IEEE 802.3) con slicing-by-16 precomputado."""
    if n <= 0:
        return init ^ xorout
    ref table = global_constant[CRC32_IEEE_SLICING16]()
    return _crc32_slicing_run(src, n, init, xorout, table)
