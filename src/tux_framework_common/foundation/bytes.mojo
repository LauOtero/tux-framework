"""Bytes — buffer de bytes de capacidad fija con operaciones SIMD.

Proporciona un contenedor de bytes sin asignación dinámica en el camino caliente,
apoyado en `Array[Byte, N]` y operaciones vectorizadas para llenado, copia y
comparación. Todas las operaciones son deterministas y aptas para Hard Real-Time.

Capa: `tux_framework_common` (común, sin runtime).
Dependencias: `tux_framework_common/contracts/errors.mojo`.
"""

from std.sys.info import simd_width_of
from std.algorithm.functional import vectorize
from std.origin import MutUntrackedOrigin
from std.memory import ImmPointer, MutPointer

from contracts.errors import HalError, HalErrorKind


# ── Constantes ────────────────────────────────────────────────────────────────

comptime DEFAULT_CAPACITY: Int = 256
# Capacidad por defecto del buffer Bytes cuando no se especifica.

# ── Bytes ─────────────────────────────────────────────────────────────────────


struct Bytes[N: Int](Movable):
    """Buffer de bytes de capacidad fija `N`.

    No realiza asignación dinámica; el almacenamiento es un `Array[Byte, N]`
    embebido en el struct. Todas las operaciones son O(N) con vectorización SIMD
    cuando la anchura del registro lo permite.

    ```mojo
    var b = Bytes[64]()
    b.fill(0xAA)
    b.copy_from(src_ptr, 32)
    var ok = b.equals(other_bytes)
    var h = hash_bytes(b.data(), b.len())
    ```

    Attributes:
        data: Almacenamiento embebido de `N` bytes.
        len: Número de bytes válidos actualmente en uso.
    """

    var data: Array[Byte, N]
    var len: Int

    def __init__(out self):
        """Crear un Bytes vacío con longitud 0."""
        self.data = Array[Byte, N]()
        self.len = 0

    @inline(.always)
    def size(self) -> Int:
        """Devolver la capacidad total del buffer en bytes."""
        return N

    @inline(.always)
    def length(self) -> Int:
        """Devolver el número de bytes válidos actualmente en uso."""
        return self.len

    @inline(.always)
    def is_empty(self) -> Bool:
        """True si no hay bytes válidos en el buffer."""
        return self.len == 0

    @inline(.always)
    def is_full(self) -> Bool:
        """True si el buffer está completamente lleno."""
        return self.len == N

    @inline(.always)
    def ptr(self) -> Pointer[Byte, MutUntrackedOrigin]:
        """Devolver un puntero mutable al inicio del almacenamiento."""
        return self.data.ptr()

    @inline(.always)
    def imm_ptr(self) -> Pointer[Byte, MutUntrackedOrigin]:
        """Devolver un puntero inmutable al inicio del almacenamiento."""
        return self.data.ptr()

    def fill(self, value: Byte):
        """Rellenar todos los bytes válidos con `value` usando SIMD.

        Args:
            value: Byte con el que rellenar el buffer válido.
        """
        guard self.len > 0 else:
            return
        var dst = self.ptr()
        comptime w = simd_width_of[Byte]()
        comptime if w > 1:
            def _body[width: Int](i: Int) {imm dst, imm value}:
                dst.unsafe_store[width=width](
                    i, SIMD[Byte, width](value)
                )
            vectorize[w, unroll_factor=4](self.len, _body)
        else:
            for i in range(self.len):
                dst.unsafe_store(i, value)

    def copy_from(
        self,
        src: Pointer[Byte, MutUntrackedOrigin],
        count: Int,
    ):
        """Copiar `count` bytes desde `src` al buffer, sobrescribiendo desde el inicio.

        Args:
            src: Puntero a los bytes de origen.
            count: Número de bytes a copiar.

        Raises:
            HalError: Si `count` excede la capacidad `N`.
        """
        if count > N:
            raise HalError(
                HalErrorKind.invalid_argument,
                "Bytes.copy_from: count ",
                count,
                " excede capacidad N=",
                N,
                0,
            )
        guard count > 0 else:
            self.len = 0
            return
        var dst = self.ptr()
        comptime w = simd_width_of[Byte]()
        comptime if w > 1:
            def _body[width: Int](i: Int) {imm dst, imm src}:
                dst.unsafe_store[width=width](
                    i, src.unsafe_load[width=width](i)
                )
            vectorize[w, unroll_factor=4](count, _body)
        else:
            for i in range(count):
                dst.unsafe_store(i, src.unsafe_load(i))
        self.len = count

    def append(self, value: Byte):
        """Añadir un byte al final del buffer.

        Args:
            value: Byte a añadir.

        Raises:
            HalError: Si el buffer está lleno.
        """
        if self.len >= N:
            raise HalError(
                HalErrorKind.out_of_memory,
                "Bytes.append: buffer lleno (N=",
                N,
                ")",
                0,
            )
        self.data.unsafe_store[self.len] = value
        self.len += 1

    def append_bytes(
        self,
        src: Pointer[Byte, MutUntrackedOrigin],
        count: Int,
    ):
        """Añadir `count` bytes desde `src` al final del buffer.

        Args:
            src: Puntero a los bytes de origen.
            count: Número de bytes a añadir.

        Raises:
            HalError: Si no hay suficiente espacio restante.
        """
        if self.len + count > N:
            raise HalError(
                HalErrorKind.out_of_memory,
                "Bytes.append_bytes: espacio insuficiente (need=",
                self.len + count,
                ", N=",
                N,
                ")",
                0,
            )
        guard count > 0 else:
            return
        var dst = self.ptr() + self.len
        comptime w = simd_width_of[Byte]()
        comptime if w > 1:
            def _body[width: Int](i: Int) {imm dst, imm src}:
                dst.unsafe_store[width=width](
                    i, src.unsafe_load[width=width](i)
                )
            vectorize[w, unroll_factor=4](count, _body)
        else:
            for i in range(count):
                dst.unsafe_store(i, src.unsafe_load(i))
        self.len += count

    def get(self, index: Int) -> Byte:
        """Devolver el byte en la posición `index`.

        Args:
            index: Índice del byte.

        Raises:
            HalError: Si `index` está fuera de rango [0, len).
        """
        if index < 0 or index >= self.len:
            raise HalError(
                HalErrorKind.invalid_argument,
                "Bytes.get: índice ",
                index,
                " fuera de rango [0, ",
                self.len,
                ")",
                0,
            )
        return self.data.unsafe_load[index]

    def set(self, index: Int, value: Byte):
        """Establecer el byte en la posición `index`.

        Args:
            index: Índice del byte.
            value: Valor a establecer.

        Raises:
            HalError: Si `index` está fuera de rango [0, len).
        """
        if index < 0 or index >= self.len:
            raise HalError(
                HalErrorKind.invalid_argument,
                "Bytes.set: índice ",
                index,
                " fuera de rango [0, ",
                self.len,
                ")",
                0,
            )
        self.data.unsafe_store[index] = value

    def equals(self, other: Self) -> Bool:
        """Comparar este buffer con otro por contenido de bytes válidos.

        Args:
            other: Otro Bytes para comparar.

        Returns:
            True si ambos tienen la misma longitud y los mismos bytes.
        """
        if self.len != other.len:
            return False
        guard self.len > 0 else:
            return True
        var a = self.ptr()
        var b = other.ptr()
        comptime w = simd_width_of[Byte]()
        comptime if w > 1:
            var i: Int = 0
            while i + w <= self.len:
                if a.unsafe_load[width=w](i) != b.unsafe_load[width=w](i):
                    return False
                i += w
            while i < self.len:
                if a.unsafe_load(i) != b.unsafe_load(i):
                    return False
                i += 1
        else:
            for i in range(self.len):
                if a.unsafe_load(i) != b.unsafe_load(i):
                    return False
        return True

    def clear(self):
        """Restablecer la longitud a 0 sin borrar los datos subyacentes."""
        self.len = 0

    def slice(self, start: Int, count: Int) -> Self:
        """Devolver una copia de `count` bytes comenzando en `start`.

        Args:
            start: Índice de inicio.
            count: Número de bytes a copiar.

        Raises:
            HalError: Si el rango está fuera de límites.
        """
        if start < 0 or count < 0 or start + count > self.len:
            raise HalError(
                HalErrorKind.invalid_argument,
                "Bytes.slice: rango inválido [",
                start,
                ", ",
                start + count,
                ") de len=",
                self.len,
                0,
            )
        var result = Self()
        result.copy_from(self.ptr() + start, count)
        return result

    def find_byte(self, value: Byte, start: Int = 0) -> Int:
        """Buscar la primera ocurrencia de `value` a partir de `start`.

        Args:
            value: Byte a buscar.
            start: Índice de inicio de la búsqueda.

        Returns:
            Índice de la primera ocurrencia, o -1 si no se encuentra.
        """
        if start < 0:
            start = 0
        for i in range(start, self.len):
            if self.data.unsafe_load[i] == value:
                return i
        return -1

    def find_byte_or(self, value: Byte, default: Int, start: Int = 0) -> Int:
        """Buscar la primera ocurrencia de `value` o devolver `default`.

        Args:
            value: Byte a buscar.
            default: Valor a devolver si no se encuentra.
            start: Índice de inicio de la búsqueda.

        Returns:
            Índice de la primera ocurrencia, o `default` si no se encuentra.
        """
        var idx = self.find_byte(value, start)
        if idx < 0:
            return default
        return idx

    def find_subspan(self, sub: Pointer[Byte, MutUntrackedOrigin], sub_len: Int, start: Int = 0) -> Int:
        """Buscar la primera ocurrencia de una subsecuencia de bytes.

        Args:
            sub: Puntero a la subsecuencia de bytes a buscar.
            sub_len: Longitud de la subsecuencia.
            start: Índice de inicio de la búsqueda.

        Returns:
            Índice de inicio de la primera ocurrencia, o -1 si no se encuentra.
        """
        if start < 0:
            start = 0
        if sub_len <= 0 or sub_len > self.len - start:
            return -1
        var i: Int = start
        while i <= self.len - sub_len:
            var match: Bool = True
            var j: Int = 0
            while j < sub_len:
                if self.data.unsafe_load[i + j] != sub.unsafe_load(j):
                    match = False
                    break
                j += 1
            if match:
                return i
            i += 1
        return -1
