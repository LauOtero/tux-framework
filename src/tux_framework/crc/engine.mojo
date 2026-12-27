"""Motor genérico de cálculo CRC para anchos de 1 a 64 bits.

Modelo canónico del catálogo CRC RevEng:
  1. Registro de `width` bits inicializado con `init`.
  2. Cada byte de entrada se refleja si `refin` es verdadero.
  3. Se procesan 8 bits por byte, MSB primero, con el polinomio `poly`.
  4. El registro final se refleja si `refout` es verdadero.
  5. Se aplica `xorout` y se enmascara al ancho.

Rutas disponibles:
  - `crc_compute`: bitwise sin ramas dependientes del contenido (tiempo
    constante), válida para cualquier ancho 1..64.
  - `crc_compute_table`: tabla de 256 entradas construida en pila para anchos
    múltiplos de 8.
  - `crc_compute_auto`: selector optimizado; usa slicing-by-8 precomputado para
    CRC-32C y CRC-32/ISO-HDLC reflejados, tabla para otros anchos byte-alineados
    grandes y bitwise para el resto.
"""

from std.collections import Array
from std.memory import ImmPointer

from contracts.errors import HalError, HalErrorKind
from tux_framework.crc.params import CrcParams, width_mask
from tux_framework.crc.software import crc32c_slicing8, crc32_ieee_slicing8


@inline(.always)
def reflect_byte(value: UInt8) -> UInt8:
    """Invierte el orden de los 8 bits de un byte."""
    var x = UInt64(value)
    x = ((x & UInt64(0xF0)) >> UInt64(4)) | ((x & UInt64(0x0F)) << UInt64(4))
    x = ((x & UInt64(0xCC)) >> UInt64(2)) | ((x & UInt64(0x33)) << UInt64(2))
    x = ((x & UInt64(0xAA)) >> UInt64(1)) | ((x & UInt64(0x55)) << UInt64(1))
    return UInt8(x)


@inline(.always)
def reflect_bits(value: UInt64, width: Int) -> UInt64:
    """Invierte el orden de los `width` bits menos significativos sin ramas.

    Usa inversión SWAR de 64 bits (máscaras y desplazamientos constantes) y un
    ajuste final; coste fijo independiente del contenido y del ancho.
    """
    guard width > 0 else:
        return UInt64(0)
    var x = value
    x = (
        ((x & UInt64(0x5555555555555555)) << UInt64(1))
        | ((x >> UInt64(1)) & UInt64(0x5555555555555555))
    )
    x = (
        ((x & UInt64(0x3333333333333333)) << UInt64(2))
        | ((x >> UInt64(2)) & UInt64(0x3333333333333333))
    )
    x = (
        ((x & UInt64(0x0F0F0F0F0F0F0F0F)) << UInt64(4))
        | ((x >> UInt64(4)) & UInt64(0x0F0F0F0F0F0F0F0F))
    )
    x = (
        ((x & UInt64(0x00FF00FF00FF00FF)) << UInt64(8))
        | ((x >> UInt64(8)) & UInt64(0x00FF00FF00FF00FF))
    )
    x = (
        ((x & UInt64(0x0000FFFF0000FFFF)) << UInt64(16))
        | ((x >> UInt64(16)) & UInt64(0x0000FFFF0000FFFF))
    )
    x = (x << UInt64(32)) | (x >> UInt64(32))
    if width >= 64:
        return x
    return x >> UInt64(64 - width)


def crc_validate_params(params: CrcParams) raises HalError:
    """Valida los parámetros de una variante CRC antes de ejecutar el motor.

    Se lanza `HalErrorKind.invalid_argument` si el ancho no está en 1..64 o si
    `poly`, `init` o `xorout` tienen bits fuera del registro.
    """
    if params.width < 1 or params.width > 64:
        raise HalError(
            kind=HalErrorKind.invalid_argument,
            detail="ancho CRC fuera de 1..64",
            device=-1,
        )
    var mask = width_mask(params.width)
    if (
        (params.poly & ~mask) != UInt64(0)
        or (params.init & ~mask) != UInt64(0)
        or (params.xorout & ~mask) != UInt64(0)
    ):
        raise HalError(
            kind=HalErrorKind.invalid_argument,
            detail="parámetros CRC con bits fuera del ancho",
            device=-1,
        )


@inline(.always)
def reflected_init32(init: UInt64) -> UInt32:
    """Convierte el `init` canónico de 32 bits a estado reflejado.

    Los valores 0 y 0xFFFFFFFF son invariantes bajo reflexión de 32 bits
    (caso habitual de los catálogos estándar) y evitan el SWAR completo.
    """
    if init == UInt64(0) or init == UInt64(0xFFFFFFFF):
        return UInt32(init)
    return UInt32(reflect_bits(init & UInt64(0xFFFFFFFF), 32))


@inline(.always)
def is_crc32c_reflected(params: CrcParams) -> Bool:
    """Indica si la variante admite los núcleos CRC-32C reflejados y hardware."""
    return (
        params.width == 32
        and params.poly == UInt64(0x1EDC6F41)
        and params.refin
        and params.refout
    )


@inline(.always)
def is_crc32_ieee_reflected(params: CrcParams) -> Bool:
    """Indica si la variante admite el núcleo slicing-by-8 de CRC-32 IEEE."""
    return (
        params.width == 32
        and params.poly == UInt64(0x04C11DB7)
        and params.refin
        and params.refout
    )


@inline(.always)
def _crc_update_byte(
    reg: UInt64,
    poly: UInt64,
    mask: UInt64,
    width: Int,
    byte_in: UInt8,
) -> UInt64:
    """Procesa un byte en la ruta bitwise sin ramas dependientes de datos."""
    var val = UInt64(byte_in)
    var r = reg
    for k in range(8):
        var ibit = (val >> UInt64(7 - k)) & UInt64(1)
        var top_bit = (r >> UInt64(width - 1)) & UInt64(1)
        r = (r << UInt64(1)) & mask
        var apply = UInt64(0) - (top_bit ^ ibit)
        r = r ^ (poly & apply)
    return r


def crc_compute(params: CrcParams, src: ImmPointer[UInt8, _], n: Int) -> UInt64:
    """Calcula el CRC de `n` bytes con el modelo parametrizado canónico.

    Ruta bitwise: sin asignación dinámica y con coste independiente del
    contenido de los datos. Acepta cualquier `width` entre 1 y 64. Con
    parámetros fuera de rango devuelve 0 sin leer memoria.
    """
    var width = params.width
    guard width >= 1 and width <= 64 else:
        return UInt64(0)
    var mask = width_mask(width)
    var poly = params.poly & mask
    var reg = params.init & mask

    if n > 0:
        if params.refin:
            for i in range(n):
                reg = _crc_update_byte(
                    reg, poly, mask, width, reflect_byte(src.unsafe_load(i))
                )
        else:
            for i in range(n):
                reg = _crc_update_byte(
                    reg, poly, mask, width, src.unsafe_load(i)
                )

    if params.refout:
        reg = reflect_bits(reg, width)
    return (reg ^ (params.xorout & mask)) & mask


def crc_compute_checked(
    params: CrcParams, src: ImmPointer[UInt8, _], n: Int
) raises HalError -> UInt64:
    """Versión validada de `crc_compute` para fronteras de API."""
    crc_validate_params(params)
    if n < 0:
        raise HalError(
            kind=HalErrorKind.invalid_argument,
            detail="n negativo en crc_compute",
            device=-1,
        )
    return crc_compute(params, src, n)


def crc_compute_table(params: CrcParams, src: ImmPointer[UInt8, _], n: Int) -> UInt64:
    """Ruta con tabla de 256 entradas para anchos múltiplos de 8.

    Construye la tabla en una pila fija (`Array[UInt64, 256]`, 2 KiB), por lo
    que no hay asignación dinámica. Para anchos no alineados a byte delega en
    `crc_compute`.
    """
    var width = params.width
    guard width >= 1 and width <= 64 else:
        return UInt64(0)
    if width < 8 or (width % 8) != 0:
        return crc_compute(params, src, n)

    var mask = width_mask(width)
    var poly = params.poly & mask
    var table = Array[UInt64, 256](fill=UInt64(0))
    # table[1] = x^width mod P; el resto se obtiene por duplicación
    # (table[2j+b] = table[j]*x + b*table[1]), 8x menos operaciones.
    var k = UInt64(1) << UInt64(width - 8)
    for _ in range(8):
        var top_bit = (k >> UInt64(width - 1)) & UInt64(1)
        k = (k << UInt64(1)) & mask
        k = k ^ (poly & (UInt64(0) - top_bit))
    table[1] = k
    for idx in range(2, 256):
        var v = table[idx >> 1]
        var top_bit = (v >> UInt64(width - 1)) & UInt64(1)
        v = ((v << UInt64(1)) & mask) ^ (poly & (UInt64(0) - top_bit))
        table[idx] = v ^ (k & (UInt64(0) - UInt64(idx & 1)))

    var reg = params.init & mask
    if n > 0:
        if params.refin:
            for i in range(n):
                var byte_in = reflect_byte(src.unsafe_load(i))
                var idx = Int(
                    ((reg >> UInt64(width - 8)) ^ UInt64(byte_in))
                    & UInt64(0xFF)
                )
                reg = (((reg << UInt64(8)) & mask) ^ table[idx]) & mask
        else:
            for i in range(n):
                var byte_in = src.unsafe_load(i)
                var idx = Int(
                    ((reg >> UInt64(width - 8)) ^ UInt64(byte_in))
                    & UInt64(0xFF)
                )
                reg = (((reg << UInt64(8)) & mask) ^ table[idx]) & mask

    if params.refout:
        reg = reflect_bits(reg, width)
    return (reg ^ (params.xorout & mask)) & mask


def crc_compute_auto(params: CrcParams, src: ImmPointer[UInt8, _], n: Int) -> UInt64:
    """Selector determinista de la ruta software más rápida para la variante.

    - CRC-32C y CRC-32/ISO-HDLC reflejados: slicing-by-8 con tablas en rodata.
    - Otros anchos byte-alineados con `n >= 512`: tabla de 256 entradas.
    - Resto: bitwise sin ramas.
    """
    var width = params.width
    guard width >= 1 and width <= 64 else:
        return UInt64(0)

    if is_crc32c_reflected(params):
        var mask = UInt64(0xFFFFFFFF)
        var init_refl = reflected_init32(params.init & mask)
        var xorout = UInt32(params.xorout & mask)
        return UInt64(crc32c_slicing8(src, n, init_refl, xorout))

    if is_crc32_ieee_reflected(params):
        var mask = UInt64(0xFFFFFFFF)
        var init_refl = reflected_init32(params.init & mask)
        var xorout = UInt32(params.xorout & mask)
        return UInt64(crc32_ieee_slicing8(src, n, init_refl, xorout))

    if n >= 512 and width >= 8 and (width % 8) == 0:
        return crc_compute_table(params, src, n)
    return crc_compute(params, src, n)


def _gf2_matrix_times(mat: Array[UInt32, 32], vec: UInt32) -> UInt32:
    """Multiplica una matriz 32×32 sobre GF(2) por un vector de 32 bits."""
    var sum = UInt32(0)
    var i = 0
    var v = vec
    while v != 0:
        if (v & UInt32(1)) != 0:
            sum ^= mat[i]
        v = v >> UInt32(1)
        i += 1
    return sum


def _gf2_matrix_square(mut square: Array[UInt32, 32], mat: Array[UInt32, 32]):
    """Eleva al cuadrado una matriz 32×32 sobre GF(2)."""
    for i in range(32):
        square[i] = _gf2_matrix_times(mat, mat[i])


def crc32_combine(
    params: CrcParams, crc1: UInt32, crc2: UInt32, len2: Int
) -> UInt32:
    """Combina dos CRC-32 reflejados en `crc(A || B)` sin reprocesar datos.

    Aplica a `crc1` el operador modular `x^(8·len2) mod P` sobre GF(2) y lo
    XOR con `crc2`; `P` es el polinomio reflejado derivado de `params.poly`
    (p. ej. CRC-32/ISO-HDLC o CRC-32/ISCSI = CRC-32C del catálogo). Solo
    aplica a variantes de 32 bits con `refin` y `refout`; en otro caso
    devuelve `crc1`.
    """
    if len2 <= 0:
        return crc1
    if params.width != 32 or not params.refin or not params.refout:
        return crc1
    var poly_ref = UInt32(reflect_bits(params.poly & UInt64(0xFFFFFFFF), 32))
    var odd = Array[UInt32, 32](fill=UInt32(0))
    var even = Array[UInt32, 32](fill=UInt32(0))
    odd[0] = poly_ref
    var row = UInt32(1)
    for n in range(1, 32):
        odd[n] = row
        row = row << UInt32(1)
    _gf2_matrix_square(even, odd)
    _gf2_matrix_square(odd, even)
    var c1 = crc1
    var l2 = len2
    while True:
        _gf2_matrix_square(even, odd)
        if (l2 & 1) != 0:
            c1 = _gf2_matrix_times(even, c1)
        l2 = l2 >> 1
        if l2 == 0:
            break
        _gf2_matrix_square(odd, even)
        if (l2 & 1) != 0:
            c1 = _gf2_matrix_times(odd, c1)
        l2 = l2 >> 1
        if l2 == 0:
            break
    return c1 ^ crc2
