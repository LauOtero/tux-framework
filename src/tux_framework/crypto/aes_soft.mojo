"""Implementación AES software de tiempo constante (FIPS-197).

Diseño orientado a resistencia frente a ataques de canal lateral y análisis de
potencia:

- La sustitución (SubBytes) se calcula **sin tablas indexadas por secretos**:
  se bitslica el estado de 16 bytes en 8 planos de bits y se evalúa el inverso
  multiplicativo en GF(2^8) por una cadena de exponenciación fija
  (`x^254 = x^2 * x^4 * ... * x^128`) seguido de la transformación afín de
  AES. Las operaciones son AND/XOR sobre máscaras de bits, sin ramas ni
  accesos a memoria dependientes del dato.
- El horario de claves reutiliza la misma S-box constante-tiempo.
- MixColumns/InvMixColumns usan `xtime` con máscaras aritméticas, sin ramas.

No hay asignación dinámica: todo reside en `Array[T, N]` fijos. El rendimiento
es secundario frente a un backend hardware (AES-NI/ARM/RISC-V), pero la ruta
software mantiene el máximo endurecimiento constitutivo.

Referencias: FIPS-197 (AES); AES bitsliced con inverso en GF(2^8); la
linealidad de `xtime` permite implementar `InvMixColumns` como `MixColumns`
de una versión pre-transformada del estado.
"""

from std.collections import Array
from std.memory import ImmPointer, MutPointer

from contracts.errors import HalError, HalErrorKind
from tux_framework.crypto.params import AES_BLOCK_BYTES, AES_MAX_WORDS, AesKey
from tux_framework.crypto.params import CipherAlg, alg_key_bytes, alg_rounds


# ---------------------------------------------------------------------------
# S-box bitsliced de tiempo constante (inverso en GF(2^8) + afin)
# ---------------------------------------------------------------------------
@inline(.always)
def _gf_mul_planes(
    a: Array[UInt16, 8], b: Array[UInt16, 8]
) -> Array[UInt16, 8]:
    """Multiplicación GF(2^8) módulo x^8+x^4+x^3+x+1 sobre 8 planos de bits.

    Cada plano es una máscara de 16 bits (una línea por byte del estado);
    la multiplicación se hace por schoolbook sin acarreo y reducción fija.
    """
    var c = Array[UInt16, 15](fill=UInt16(0))
    comptime for i in range(8):
        comptime for j in range(8):
            c[i + j] = c[i + j] ^ (a[i] & b[j])
    # Reducción: x^k == x^(k-4) + x^(k-5) + x^(k-7) + x^(k-8) para k >= 8.
    for m in range(7):
        var k = 14 - m
        var t = c[k]
        c[k] = UInt16(0)
        c[k - 8] = c[k - 8] ^ t
        c[k - 4] = c[k - 4] ^ t
        c[k - 5] = c[k - 5] ^ t
        c[k - 7] = c[k - 7] ^ t
    var out = Array[UInt16, 8](fill=UInt16(0))
    comptime for i in range(8):
        out[i] = c[i]
    return out^


@inline(.always)
def _square_planes(a: Array[UInt16, 8]) -> Array[UInt16, 8]:
    """Elevación al cuadrado en GF(2^8): mapa lineal sobre los planos.

    Los coeficientes de `x^(2i) mod P` para i=0..7 son
    `[0x01,0x04,0x10,0x40,0x1b,0x6c,0xab,0x9a]`; cada plano de salida es la
    XOR de los planos de entrada indicados por los bits de esos coeficientes.
    """
    var out = Array[UInt16, 8](fill=UInt16(0))
    out[0] = a[0] ^ a[4] ^ a[6]
    out[1] = a[4] ^ a[6] ^ a[7]
    out[2] = a[1] ^ a[5]
    out[3] = a[4] ^ a[5] ^ a[6] ^ a[7]
    out[4] = a[2] ^ a[4] ^ a[7]
    out[5] = a[5] ^ a[6]
    out[6] = a[3] ^ a[5]
    out[7] = a[6] ^ a[7]
    return out^


@inline(.always)
def _pow254_planes(a: Array[UInt16, 8]) -> Array[UInt16, 8]:
    """Inverso multiplicativo GF(2^8) como a^254 (a=0 -> 0), sin ramas."""
    var x2 = _square_planes(a)
    var x4 = _square_planes(x2)
    var x8 = _square_planes(x4)
    var x16 = _square_planes(x8)
    var x32 = _square_planes(x16)
    var x64 = _square_planes(x32)
    var x128 = _square_planes(x64)
    var inv = _gf_mul_planes(x2, x4)
    inv = _gf_mul_planes(inv, x8)
    inv = _gf_mul_planes(inv, x16)
    inv = _gf_mul_planes(inv, x32)
    inv = _gf_mul_planes(inv, x64)
    inv = _gf_mul_planes(inv, x128)
    return inv^


@inline(.always)
def _affine_planes(b: Array[UInt16, 8]) -> Array[UInt16, 8]:
    """Transformación afín de AES: b'_i = b_i^b_{i+4}^b_{i+5}^b_{i+6}^b_{i+7}^c_i.
    """
    var out = Array[UInt16, 8](fill=UInt16(0))
    var mask = UInt16(0xFFFF)
    out[0] = b[0] ^ b[4] ^ b[5] ^ b[6] ^ b[7] ^ mask
    out[1] = b[1] ^ b[5] ^ b[6] ^ b[7] ^ b[0] ^ mask
    out[2] = b[2] ^ b[6] ^ b[7] ^ b[0] ^ b[1]
    out[3] = b[3] ^ b[7] ^ b[0] ^ b[1] ^ b[2]
    out[4] = b[4] ^ b[0] ^ b[1] ^ b[2] ^ b[3]
    out[5] = b[5] ^ b[1] ^ b[2] ^ b[3] ^ b[4] ^ mask
    out[6] = b[6] ^ b[2] ^ b[3] ^ b[4] ^ b[5] ^ mask
    out[7] = b[7] ^ b[3] ^ b[4] ^ b[5] ^ b[6]
    return out^


@inline(.always)
def _inv_affine_planes(b: Array[UInt16, 8]) -> Array[UInt16, 8]:
    """Transformación afín inversa (previa al inverso en GF(2^8))."""
    var out = Array[UInt16, 8](fill=UInt16(0))
    var mask = UInt16(0xFFFF)
    out[0] = b[2] ^ b[5] ^ b[7] ^ mask
    out[1] = b[3] ^ b[6] ^ b[0]
    out[2] = b[4] ^ b[7] ^ b[1] ^ mask
    out[3] = b[5] ^ b[0] ^ b[2]
    out[4] = b[6] ^ b[1] ^ b[3]
    out[5] = b[7] ^ b[2] ^ b[4]
    out[6] = b[0] ^ b[3] ^ b[5]
    out[7] = b[1] ^ b[4] ^ b[6]
    return out^


@inline(.always)
def _to_planes(state: Array[UInt8, 16]) -> Array[UInt16, 8]:
    """Transpone 16 bytes (16 carriles) a 8 planos de bits."""
    var p = Array[UInt16, 8](fill=UInt16(0))
    for i in range(16):
        var b = UInt16(state[i])
        comptime for j in range(8):
            p[j] = p[j] | (((b >> UInt16(j)) & UInt16(1)) << UInt16(i))
    return p^


@inline(.always)
def _from_planes(p: Array[UInt16, 8]) -> Array[UInt8, 16]:
    """Transpone 8 planos de bits de vuelta a 16 bytes."""
    var out = Array[UInt8, 16](fill=UInt8(0))
    for i in range(16):
        var v = UInt16(0)
        comptime for j in range(8):
            v = v | (((p[j] >> UInt16(i)) & UInt16(1)) << UInt16(j))
        out[i] = UInt8(v & UInt16(0xFF))
    return out^


def sub_bytes_16(state: Array[UInt8, 16]) -> Array[UInt8, 16]:
    """SubBytes constante-tiempo sobre los 16 bytes del estado."""
    var planes = _to_planes(state)
    var inv = _pow254_planes(planes)
    var aff = _affine_planes(inv)
    return _from_planes(aff)


def inv_sub_bytes_16(state: Array[UInt8, 16]) -> Array[UInt8, 16]:
    """InvSubBytes constante-tiempo sobre los 16 bytes del estado."""
    var planes = _to_planes(state)
    var y = _inv_affine_planes(planes)
    var inv = _pow254_planes(y)
    return _from_planes(inv)


def aes_sbox_byte(x: UInt8) -> UInt8:
    """S-box AES de un byte por la ruta constante-tiempo."""
    var buf = Array[UInt8, 16](fill=UInt8(0))
    buf[0] = x
    var out = sub_bytes_16(buf)
    return out[0]


def _sub_word(word: UInt32) -> UInt32:
    """SubWord: aplica la S-box a los 4 bytes de una palabra."""
    var buf = Array[UInt8, 16](fill=UInt8(0))
    buf[0] = UInt8(word & UInt32(0xFF))
    buf[1] = UInt8((word >> UInt32(8)) & UInt32(0xFF))
    buf[2] = UInt8((word >> UInt32(16)) & UInt32(0xFF))
    buf[3] = UInt8((word >> UInt32(24)) & UInt32(0xFF))
    var out = sub_bytes_16(buf)
    return (
        UInt32(out[0])
        | (UInt32(out[1]) << UInt32(8))
        | (UInt32(out[2]) << UInt32(16))
        | (UInt32(out[3]) << UInt32(24))
    )


@inline(.always)
def _xtime(x: UInt8) -> UInt8:
    """Multiplicación por x (0x02) en GF(2^8), sin ramas."""
    var hi = x >> UInt8(7)
    return (x << UInt8(1)) ^ (UInt8(0x1B) & (UInt8(0) - hi))


@inline(.always)
def _rot_word(w: UInt32) -> UInt32:
    """RotWord: rota los 4 bytes de una palabra a la izquierda."""
    return (w >> UInt32(8)) | (w << UInt32(24))


# ---------------------------------------------------------------------------
# Horario de claves (FIPS-197 §5.2)
# ---------------------------------------------------------------------------
def aes_expand_key(
    alg: CipherAlg, key: ImmPointer[UInt8, _], key_len: Int
) raises HalError -> AesKey:
    """Expande una clave AES de 16/24/32 bytes a claves de ronda.

    Lanza `HalError(invalid_argument)` si la longitud no coincide con `alg`.
    """
    var expected = alg_key_bytes(alg)
    guard key_len == expected else:
        raise HalError(
            kind=HalErrorKind.invalid_argument,
            detail="longitud de clave AES inválida para el algoritmo",
            device=-1,
        )
    var nk = expected // 4
    var nr = alg_rounds(alg)
    var total = 4 * (nr + 1)

    var words = Array[UInt32, AES_MAX_WORDS](fill=UInt32(0))
    for i in range(nk):
        words[i] = (
            UInt32(key.unsafe_load(4 * i))
            | (UInt32(key.unsafe_load(4 * i + 1)) << UInt32(8))
            | (UInt32(key.unsafe_load(4 * i + 2)) << UInt32(16))
            | (UInt32(key.unsafe_load(4 * i + 3)) << UInt32(24))
        )

    var rcon = UInt8(1)
    for i in range(nk, total):
        var temp = words[i - 1]
        if (i % nk) == 0:
            temp = _sub_word(_rot_word(temp)) ^ UInt32(rcon)
            rcon = _xtime(rcon)
        elif nk == 8 and (i % nk) == 4:
            temp = _sub_word(temp)
        words[i] = words[i - nk] ^ temp

    return AesKey(words=words^, rounds=nr, alg=alg)


def aes_expand_key_array(
    alg: CipherAlg, key: Array[UInt8, 32]
) raises HalError -> AesKey:
    """Variante que toma la clave de un búfer fijo (útil en pruebas/API)."""
    return aes_expand_key(alg, key.unsafe_ptr(), alg_key_bytes(alg))


# ---------------------------------------------------------------------------
# Transformaciones de ronda sobre el estado de 16 bytes
# ---------------------------------------------------------------------------
@inline(.always)
def _add_round_key(
    mut state: Array[UInt8, 16], words: Array[UInt32, AES_MAX_WORDS], r: Int
):
    """XOR del estado con la clave de ronda `r` (columnas = palabras)."""
    for c in range(4):
        var w = words[4 * r + c]
        state[4 * c] = state[4 * c] ^ UInt8(w & UInt32(0xFF))
        state[4 * c + 1] = state[4 * c + 1] ^ UInt8(
            (w >> UInt32(8)) & UInt32(0xFF)
        )
        state[4 * c + 2] = state[4 * c + 2] ^ UInt8(
            (w >> UInt32(16)) & UInt32(0xFF)
        )
        state[4 * c + 3] = state[4 * c + 3] ^ UInt8(
            (w >> UInt32(24)) & UInt32(0xFF)
        )


@inline(.always)
def _shift_rows(state: Array[UInt8, 16]) -> Array[UInt8, 16]:
    var out = Array[UInt8, 16](fill=UInt8(0))
    for c in range(4):
        for r in range(4):
            out[4 * c + r] = state[4 * ((c + r) % 4) + r]
    return out^


@inline(.always)
def _inv_shift_rows(state: Array[UInt8, 16]) -> Array[UInt8, 16]:
    var out = Array[UInt8, 16](fill=UInt8(0))
    for c in range(4):
        for r in range(4):
            out[4 * c + r] = state[4 * ((c - r + 4) % 4) + r]
    return out^


@inline(.always)
def _mix_column(a0: UInt8, a1: UInt8, a2: UInt8, a3: UInt8) -> Array[UInt8, 4]:
    """MixColumns de una columna mediante xtime y XOR (sin ramas)."""
    var t = a0 ^ a1 ^ a2 ^ a3
    var out = Array[UInt8, 4](fill=UInt8(0))
    out[0] = a0 ^ t ^ _xtime(a0 ^ a1)
    out[1] = a1 ^ t ^ _xtime(a1 ^ a2)
    out[2] = a2 ^ t ^ _xtime(a2 ^ a3)
    out[3] = a3 ^ t ^ _xtime(a3 ^ a0)
    return out^


@inline(.always)
def _mix_columns(state: Array[UInt8, 16]) -> Array[UInt8, 16]:
    var out = Array[UInt8, 16](fill=UInt8(0))
    for c in range(4):
        var col = _mix_column(
            state[4 * c], state[4 * c + 1], state[4 * c + 2], state[4 * c + 3]
        )
        out[4 * c] = col[0]
        out[4 * c + 1] = col[1]
        out[4 * c + 2] = col[2]
        out[4 * c + 3] = col[3]
    return out^


@inline(.always)
def _inv_mix_columns(state: Array[UInt8, 16]) -> Array[UInt8, 16]:
    """InvMixColumns como MixColumns de la columna pre-transformada.

    Identidad: para una columna `a`, `InvMixColumns(a) = MixColumns(a')` con
    `a' = a ^ 4*(a0^a2) ^ ...`; se aplica `xtime` dos veces (x4) y XOR.
    """
    var out = Array[UInt8, 16](fill=UInt8(0))
    for c in range(4):
        var a0 = state[4 * c]
        var a1 = state[4 * c + 1]
        var a2 = state[4 * c + 2]
        var a3 = state[4 * c + 3]
        var u = _xtime(_xtime(a0 ^ a2))
        var v = _xtime(_xtime(a1 ^ a3))
        a0 = a0 ^ u
        a1 = a1 ^ v
        a2 = a2 ^ u
        a3 = a3 ^ v
        var col = _mix_column(a0, a1, a2, a3)
        out[4 * c] = col[0]
        out[4 * c + 1] = col[1]
        out[4 * c + 2] = col[2]
        out[4 * c + 3] = col[3]
    return out^


@inline(.always)
def store_state(dst: MutPointer[UInt8, _], i: Int, state: Array[UInt8, 16]):
    for k in range(16):
        dst.unsafe_store(i + k, state[k])


@inline(.always)
def load_state(src: ImmPointer[UInt8, _], i: Int) -> Array[UInt8, 16]:
    var st = Array[UInt8, 16](fill=UInt8(0))
    for k in range(16):
        st[k] = src.unsafe_load(i + k)
    return st^


def aes_encrypt_block_soft(
    key: AesKey,
    src: ImmPointer[UInt8, _],
    dst: MutPointer[UInt8, _],
    block_index: Int = 0,
):
    """Cifra un bloque AES con la ruta software de tiempo constante."""
    var state = load_state(src, block_index)
    _add_round_key(state, key.words, 0)
    for r in range(1, key.rounds):
        state = sub_bytes_16(state)
        state = _shift_rows(state)
        state = _mix_columns(state)
        _add_round_key(state, key.words, r)
    state = sub_bytes_16(state)
    state = _shift_rows(state)
    _add_round_key(state, key.words, key.rounds)
    store_state(dst, block_index, state)


def aes_decrypt_block_soft(
    key: AesKey,
    src: ImmPointer[UInt8, _],
    dst: MutPointer[UInt8, _],
    block_index: Int = 0,
):
    """Descifra un bloque AES con la ruta software de tiempo constante."""
    var state = load_state(src, block_index)
    _add_round_key(state, key.words, key.rounds)
    for m in range(key.rounds - 1):
        var r = key.rounds - 1 - m
        state = _inv_shift_rows(state)
        state = inv_sub_bytes_16(state)
        _add_round_key(state, key.words, r)
        state = _inv_mix_columns(state)
    state = _inv_shift_rows(state)
    state = inv_sub_bytes_16(state)
    _add_round_key(state, key.words, 0)
    store_state(dst, block_index, state)
