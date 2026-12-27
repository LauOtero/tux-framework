"""Constructor encadenable de parametros posicionales (``?``) para SQLite.

Cada metodo anade un valor tipado y devuelve el propio constructor, de modo
que una sentencia se enlaza con:

    Params().int64(1).text("Ada").float64(1.5).null()
"""

from ..core.bytes import copy_span_to_list
from ..types.value import Value


struct Params(Copyable, Movable, Sized):
    """Lista ordenada de valores a enlazar en una sentencia preparada.

    Los metodos modificadores consumen el valor actual y devuelven el mismo
    constructor para permitir encadenamiento.
    """

    var _values: List[Value]

    def __init__(out self):
        """Crea una lista de parametros vacia."""
        self._values = List[Value]()

    def int64(var self, value: Int64) -> Self:
        """Anade un entero de 64 bits.

        Args:
            value: Valor a enlazar con ``SQLITE_INTEGER``.

        Returns:
            El constructor para encadenar.
        """
        self._values.append(Value.integer(value))
        return self^

    def int32(var self, value: Int32) -> Self:
        """Anade un entero de 32 bits.

        Args:
            value: Valor a enlazar como entero de 64 bits.

        Returns:
            El constructor para encadenar.
        """
        self._values.append(Value.integer(Int64(value)))
        return self^

    def int(var self, value: Int) -> Self:
        """Anade un entero de la plataforma como ``Int64``.

        Args:
            value: Valor a enlazar.

        Returns:
            El constructor para encadenar.
        """
        self._values.append(Value.integer(Int64(value)))
        return self^

    def float64(var self, value: Float64) -> Self:
        """Anade un real de 64 bits.

        Args:
            value: Valor a enlazar con ``SQLITE_FLOAT``.

        Returns:
            El constructor para encadenar.
        """
        self._values.append(Value.real(value))
        return self^

    def float32(var self, value: Float32) -> Self:
        """Anade un real de 32 bits convertido a ``Float64``.

        Args:
            value: Valor a enlazar.

        Returns:
            El constructor para encadenar.
        """
        self._values.append(Value.real(Float64(value)))
        return self^

    def text(var self, value: StringSpan) -> Self:
        """Anade un texto (se copia a un ``String`` propio).

        Args:
            value: Texto UTF-8 a enlazar con ``SQLITE_TEXT``.

        Returns:
            El constructor para encadenar.
        """
        self._values.append(Value.text(String(value)))
        return self^

    def blob(var self, value: Span[UInt8, _]) -> Self:
        """Anade un blob (se copia a un ``List[UInt8]`` propio).

        Args:
            value: Bytes a enlazar con ``SQLITE_BLOB``.

        Returns:
            El constructor para encadenar.
        """
        self._values.append(Value.blob(copy_span_to_list(value)))
        return self^

    def bool(var self, value: Bool) -> Self:
        """Anade un booleano como entero 1/0.

        Args:
            value: Valor booleano.

        Returns:
            El constructor para encadenar.
        """
        self._values.append(Value.integer(Int64(1) if value else Int64(0)))
        return self^

    def null(var self) -> Self:
        """Anade un NULL.

        Returns:
            El constructor para encadenar.
        """
        self._values.append(Value.null())
        return self^

    def __len__(self) -> Int:
        """Devuelve el numero de parametros acumulados.

        Returns:
            Cantidad de valores anadidos.
        """
        return len(self._values)

    def is_empty(self) -> Bool:
        """Indica si no hay parametros.

        Returns:
            ``True`` si la lista esta vacia.
        """
        return len(self._values) == 0
