"""Hash — funciones de hash deterministas no criptográficas.

Proporciona `hash_bytes` para hashing de buffers de bytes con resultado
`UInt64`. El algoritmo es determinista (mismo input siempre produce mismo output)
y apto para Hard Real-Time (sin asignación dinámica, tiempo constante O(N)).

Capa: `tux_framework_common` (común, sin runtime).
Dependencias: `tux_framework_common/foundation/bytes.mojo`.
"""

from std.sys.info import simd_width_of
from std.algorithm.functional import vectorize
from std.origin import MutUntrackedOrigin

from foundation.bytes import Bytes


# ── Constantes FNV-1a ─────────────────────────────────────────────────────────

comptime FNV_OFFSET: UInt64 = 14695981039346656037
# Offset de base FNV-1a para 64 bits.

comptime FNV_PRIME: UInt64 = 1099511628211
# Primo FNV-1a para 64 bits.

# ── hash_bytes ────────────────────────────────────────────────────────────────

@inline(.always)
def hash_bytes(
    data: Pointer[UInt8, MutUntrackedOrigin],
    length: Int,
) -> UInt64:
    """Calcular hash FNV-1a de 64 bits sobre `length` bytes desde `data`.

    El hash es determinista: misma secuencia de bytes siempre produce el mismo
    resultado, independientemente de la plataforma o ejecución.

    Args:
        data: Puntero a los bytes de entrada.
        length: Número de bytes a hashear.

    Returns:
        Valor hash de 64 bits.
    """
    guard length > 0 else:
        return FNV_OFFSET

    var hash: UInt64 = FNV_OFFSET
    var i: Int = 0

    comptime w = simd_width_of[UInt8]()
    comptime if w > 1 and w <= 8:
        # Procesar bloques SIMD de hasta 8 bytes (ancho de UInt64)
        while i + w <= length:
            var block: UInt64 = 0
            var j: Int = 0
            while j < w:
                block = (block << 8) | UInt64(data.unsafe_load(i + j))
                j += 1
            hash = (hash ^ block) * FNV_PRIME
            i += w

    while i < length:
        hash = (hash ^ UInt64(data.unsafe_load(i))) * FNV_PRIME
        i += 1

    return hash


@inline(.always)
def hash_bytes_obj(data: Bytes[N]) -> UInt64 where N:
    """Calcular hash FNV-1a sobre un objeto `Bytes[N]`.

    Args:
        data: Objeto Bytes con los bytes válidos a hashear.

    Returns:
        Valor hash de 64 bits.
    """
    return hash_bytes(data.imm_ptr(), data.length())
