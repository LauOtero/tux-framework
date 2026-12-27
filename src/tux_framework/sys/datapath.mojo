"""Hash no criptográfico de datapath (`tux_framework.sys`).

Las operaciones de relleno y copia ya existen en tux-framework sobre `Buffer`
(`Buffer.fill` / `Buffer.copy_from` con `vectorize`), por lo que este módulo
solo incorpora la capacidad ausente en el framework: un hash rápido no
criptográfico determinista del datapath. Sin asignación dinámica ni ramas por
contenido.
"""

from std.memory import ImmPointer


def simd_hash(data: ImmPointer[UInt8, _], n: Int) -> UInt32:
    """Hash no criptográfico determinista (32 bits) de `n` bytes.

    Mezcla por palabras LE de 32 bits (constante `0x45d9f3b`, rotación 5) y
    incorpora la cola byte a byte, de modo que cualquier cambio en los datos
    (incluida la cola < 4 B) altera el resultado.
    """
    var hash = UInt32(0x45d9F3B)
    var i = 0
    while i + 4 <= n:
        var w = (
            UInt32(data.unsafe_load(i))
            | (UInt32(data.unsafe_load(i + 1)) << UInt32(8))
            | (UInt32(data.unsafe_load(i + 2)) << UInt32(16))
            | (UInt32(data.unsafe_load(i + 3)) << UInt32(24))
        )
        hash = hash ^ w
        hash = (hash << UInt32(5)) | (hash >> UInt32(27))
        hash = hash * UInt32(0x45D9F3B)
        i += 4
    while i < n:
        hash = hash ^ UInt32(data.unsafe_load(i))
        hash = (hash << UInt32(5)) | (hash >> UInt32(27))
        hash = hash * UInt32(0x45D9F3B)
        i += 1
    return hash
