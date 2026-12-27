"""Ejemplo: CRC-32C a través de la fachada tux_framework."""

import tux_framework.api.hal as hal


def main() raises:
    var rt = hal.discover()
    var data: List[UInt8] = [49, 50, 51, 52, 53, 54, 55, 56, 57]

    var crc = hal.crc32c(rt, data.unsafe_ptr(), len(data))
    print("CRC-32C(\"123456789\") =", crc)
    # Esperado: 0xE3069283
