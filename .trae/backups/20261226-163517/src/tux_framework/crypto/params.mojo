"""Tipos y parámetros del subsistema criptográfico de tux_framework.

Define el conjunto cerrado de algoritmos y modos soportados (AES-128/192/256
en ECB, CTR, CBC y GCM) y la estructura `AesKey` con las claves de ronda
expandidas en formato canónico de palabras de FIPS-197 §5.2.

Convención de bytes: una palabra `w` empaqueta cuatro bytes de clave
`[b0, b1, b2, b3]` en little-endian (`b0 = w & 0xFF`), de modo que las 16
bytes de una clave de ronda `r` (palabras `4r..4r+3`) coinciden exactamente con
el orden de columnas del estado AES (columna `c`, fila `q` = byte `4c+q`).
Esta disposición permite reutilizar las mismas claves expandidas en las rutas
hardware (AES-NI/VAES, ARM Crypto, RISC-V Zkne/Zknd) y software.
"""

from std.memory import MutPointer

comptime AES_BLOCK_BYTES: Int = 16
comptime AES_MAX_ROUNDS: Int = 14
comptime AES_MAX_WORDS: Int = 60
comptime GCM_TAG_BYTES: Int = 16


enum CipherAlg(Equatable, ImplicitlyCopyable, Writable):
    """Algoritmo AES según la longitud de clave de FIPS-197."""

    case aes_128
    case aes_192
    case aes_256


enum CipherMode(Equatable, ImplicitlyCopyable, Writable):
    """Modo de operación (NIST SP 800-38A para ECB/CTR/CBC, 38D para GCM)."""

    case ecb
    case ctr
    case cbc
    case gcm


@inline(.always)
def alg_key_bytes(alg: CipherAlg) -> Int:
    """Longitud de clave en bytes (16, 24 o 32)."""
    match alg:
        case .aes_128:
            return 16
        case .aes_192:
            return 24
        case .aes_256:
            return 32


@inline(.always)
def alg_rounds(alg: CipherAlg) -> Int:
    """Número de rondas AES (10, 12 o 14)."""
    match alg:
        case .aes_128:
            return 10
        case .aes_192:
            return 12
        case .aes_256:
            return 14


@inline(.always)
def alg_words(alg: CipherAlg) -> Int:
    """Número de palabras del horario de claves (4*(Nr+1))."""
    return 4 * (alg_rounds(alg) + 1)


@fieldwise_init
struct AesKey(Copyable, Movable):
    """Clave AES expandida (horario de claves) reutilizable entre bloques.

    `words` contiene las `4*(rounds+1)` palabras de ronda; las palabras
    `4r..4r+3` forman la clave de ronda `r`. No es `ImplicitlyCopyable` porque
    contiene un `Array` fijo; se transfiere con `^` o se copia con `.copy()`.
    """

    var words: Array[UInt32, AES_MAX_WORDS]
    var rounds: Int
    var alg: CipherAlg


def aes_zeroize(mut key: AesKey):
    """Sobrescribe con ceros el horario de claves (higiene de secretos).

    Debe llamarse cuando la clave deja de usarse. El bucle tiene longitud fija
    y no depende de los datos; las escrituras a memoria no se eliminan porque
    el destino es un puntero mut.
    """
    for i in range(AES_MAX_WORDS):
        key.words[i] = UInt32(0)


def secure_zero(buf: MutPointer[UInt8, _], n: Int):
    """Pone a cero `n` bytes de un búfer sensible (claves, nonces, tags)."""
    for i in range(n):
        buf.unsafe_store(i, UInt8(0))
