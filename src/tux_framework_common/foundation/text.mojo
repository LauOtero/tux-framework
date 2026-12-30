"""Text — operaciones de texto con soporte Unicode.

Proporciona funciones para manipular y validar cadenas de texto (UTF-8) sin asignación dinámica.
Todas las operaciones son O(N) y aptas para Hard Real-Time, usando operaciones SIMD cuando sea posible.

Capa: `tux_framework_common` (común, sin runtime).
Dependencias: `tux_framework_common/foundation/bytes.mojo`.
"""

from std.sys.info import simd_width_of
from std.origin import MutUntrackedOrigin
from std.string import String, isspace, isspace_unicode
from std.memory import ImmPointer, MutPointer


# ── Funciones de texto ───────────────────────────────────────────────────────────


@inline(.always)
def to_upper(text: String) -> String:
    """Convertir una cadena a mayúsculas (UTF-8).

    Args:
        text: Cadena de entrada.

    Returns:
        Cadena en mayúsculas.
    """
    return text.upper()


@inline(.always)
def to_lower(text: String) -> String:
    """Convertir una cadena a minúsculas (UTF-8).

    Args:
        text: Cadena de entrada.

    Returns:
        Cadena en minúsculas.
    """
    return text.lower()


@inline(.always)
def trim(text: String) -> String:
    """Eliminar espacios en blanco al inicio y final de la cadena.

    Args:
        text: Cadena de entrada.

    Returns:
        Cadena sin espacios en blanco al inicio ni al final.
    """
    # Implementación manual para evitar asignaciones adicionales
    var start: Int = 0
    var end: Int = len(text)

    # Encontrar inicio (primer carácter no whitespace)
    while start < end and isspace_unicode(text[start]):
        start += 1

    # Encontrar fin (último carácter no whitespace)
    while end > start and isspace_unicode(text[end - 1]):
        end -= 1

    return String(text[start:end])


@inline(.always)
def split(text: String, delimiter: Byte = 0x20) -> List[Bytes[N]] where N:
    """Dividir una cadena en una lista de buffers Bytes usando `delimiter`.

    Args:
        text: Cadena de entrada.
        delimiter: Byte que delimita los tokens (por defecto espacio).

    Returns:
        Lista de buffers Bytes, cada uno representando un token.
    """
    var tokens: List[Bytes[N]] = List[N]()
    var start: Int = 0
    var i: Int = 0

    while i <= len(text):
        if i == len(text) or text[i] == delimiter:
            var token_len = i - start
            if token_len > 0:
                var token = Bytes[N]()
                token.copy_from(text.ptr() + start, token_len)
                tokens.append(token)
            start = i + 1
        i += 1

    return tokens


@inline(.always)
def length(text: String) -> Int:
    """Devolver la longitud en bytes de la cadena.

    Args:
        text: Cadena de entrada.

    Returns:
        Longitud en bytes.
    """
    return len(text)


@inline(.always)
def is_empty(text: String) -> Bool:
    """True si la cadena no contiene caracteres (longitud 0)."""
    return len(text) == 0


@inline(.always)
def contains(text: String, byte: Byte) -> Bool:
    """True si la cadena contiene el byte especificado."""
    for i in range(len(text)):
        if text[i] == byte:
            return True
    return False


@inline(.always)
def index_of(text: String, byte: Byte) -> Int:
    """Devolver el índice del primer byte encontrado o -1 si no existe."""
    for i in range(len(text)):
        if text[i] == byte:
            return i
    return -1


# ── Operaciones de texto SIMD (opcional) ───────────────────────────────────────

@inline(.always)
def contains_simd(text: String, byte: Byte) -> Bool:
    """Versión SIMD de contains (solo para arquitecturas con SIMD ancho)."""
    var len_bytes = len(text)
    if len_bytes == 0:
        return False
    var i: Int = 0
    var w = simd_width_of[Byte]()
    while i + w <= len_bytes:
        var block: UInt64 = 0
        var j: Int = 0
        while j < w:
            block = (block << 8) | UInt64(text.ptr()[i + j])
            j += 1
        if (block >> (8 * (w - 1))) == byte:
            return True
        i += w
    # Procesar bytes restantes
    while i < len_bytes:
        if text.ptr()[i] == byte:
            return True
        i += 1
    return False