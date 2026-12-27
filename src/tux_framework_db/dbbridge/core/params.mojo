"""Constructor portable de parámetros posicionales para DBBridge.

El orden de los valores coincide con el orden de los marcadores ``?`` de la
sentencia (la capa de dialecto traduce ``?`` a ``$1..$n`` en PostgreSQL). Los
métodos devuelven ``Self`` para encadenar:

    Params().int64(1).text("ada").float64(1.5).null()
"""

from .bytes import copy_span_to_list
from .types import Value


struct Params(Copyable, Movable, Sized):
    """Lista ordenada de valores tipados a enlazar en una sentencia."""

    var _values: List[Value]

    def __init__(out self):
        """Crea una lista vacía de parámetros."""
        self._values = List[Value]()

    def int64(var self, value: Int64) -> Self:
        """Añade un entero de 64 bits.

        Args:
            value: Valor entero.

        Returns:
            El constructor para encadenar.
        """
        self._values.append(Value.integer(value))
        return self^

    def int32(var self, value: Int32) -> Self:
        """Añade un entero de 32 bits.

        Args:
            value: Valor entero de 32 bits.

        Returns:
            El constructor para encadenar.
        """
        self._values.append(Value.integer(Int64(value)))
        return self^

    def int(var self, value: Int) -> Self:
        """Añade un entero de la plataforma.

        Args:
            value: Valor entero.

        Returns:
            El constructor para encadenar.
        """
        self._values.append(Value.integer(Int64(value)))
        return self^

    def uint64(var self, value: UInt64) -> Self:
        """Añade un entero sin signo de 64 bits como ``Int64``.

        Args:
            value: Valor sin signo.

        Returns:
            El constructor para encadenar.
        """
        self._values.append(Value.integer(Int64(value)))
        return self^

    def float64(var self, value: Float64) -> Self:
        """Añade un real de 64 bits.

        Args:
            value: Valor real.

        Returns:
            El constructor para encadenar.
        """
        self._values.append(Value.real(value))
        return self^

    def float32(var self, value: Float32) -> Self:
        """Añade un real de 32 bits.

        Args:
            value: Valor real de 32 bits.

        Returns:
            El constructor para encadenar.
        """
        self._values.append(Value.real(Float64(value)))
        return self^

    def text(var self, value: StringSpan) -> Self:
        """Añade un texto UTF-8 (copia el contenido).

        Args:
            value: Texto a enlazar.

        Returns:
            El constructor para encadenar.
        """
        self._values.append(Value.text(String(value)))
        return self^

    def blob(var self, value: Span[UInt8, _]) -> Self:
        """Añade un blob binario (copia los bytes).

        Args:
            value: Bytes binarios.

        Returns:
            El constructor para encadenar.
        """
        self._values.append(Value.blob(copy_span_to_list(value)))
        return self^

    def bool(var self, value: Bool) -> Self:
        """Añade un booleano como entero 1/0 (portable entre motores).

        Args:
            value: Valor booleano.

        Returns:
            El constructor para encadenar.
        """
        self._values.append(Value.integer(Int64(1) if value else Int64(0)))
        return self^

    def null(var self) -> Self:
        """Añade un SQL NULL.

        Returns:
            El constructor para encadenar.
        """
        self._values.append(Value.null())
        return self^

    def __len__(self) -> Int:
        """Número de parámetros acumulados.

        Returns:
            Cantidad de valores añadidos.
        """
        return len(self._values)

    def is_empty(self) -> Bool:
        """Indica si no hay parámetros.

        Returns:
            ``True`` si la lista está vacía.
        """
        return len(self._values) == 0

    def value(self, index: Int) -> Value:
        """Devuelve una copia del valor en ``index`` (0-based).

        Args:
            index: Posición del parámetro.

        Returns:
            Copia del valor almacenado.
        """
        return self._values[index].copy()

    def values(self) -> List[Value]:
        """Devuelve una copia de la lista de valores.

        Returns:
            Lista con todos los valores en orden.
        """
        return self._values.copy()
