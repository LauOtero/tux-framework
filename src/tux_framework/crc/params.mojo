"""Parámetros normalizados de una variante CRC según el catálogo CRC RevEng."""


@fieldwise_init
struct CrcParams(Copyable, Movable, ImplicitlyCopyable):
    """Definición completa de un algoritmo CRC parametrizado.

    `poly` se expresa en representación normal (sin el bit implícito de grado
    `width`). `init` y `xorout` se almacenan en la orientación de la imagen
    real del registro. `refin` y `refout` controlan la reflexión de los bits de
    entrada y del registro de salida respectivamente. `check` es el valor
    esperado para la entrada estándar "123456789".
    """

    var width: Int
    var poly: UInt64
    var init: UInt64
    var refin: Bool
    var refout: Bool
    var xorout: UInt64
    var check: UInt64

    @inline(.always)
    def mask(self) -> UInt64:
        return width_mask(self.width)


@inline(.always)
def width_mask(width: Int) -> UInt64:
    """Devuelve la máscara de `width` bits (0 -> 0, 64 o más -> todos unos)."""
    guard width > 0 else:
        return UInt64(0)
    guard width < 64 else:
        return UInt64(0xFFFFFFFFFFFFFFFF)
    return (UInt64(1) << UInt64(width)) - UInt64(1)
