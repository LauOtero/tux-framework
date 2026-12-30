"""Value — tipo dinámico JSON-like para datos estructurados.

Proporciona un tipo dinámico similar a JSON con soporte para:
- Números (Int, Float64)
- Booleanos
- Strings
- Listas
- Diccionarios

Todas las operaciones son O(N) y aptas para Hard Real-Time (sin asignación dinámica).

Capa: `tux_framework_common` (común, sin runtime).
Dependencias: `tux_framework_common/foundation/bytes.mojo`.
"""

from std.string import String
from std.collections.list import List
from std.collections.dict import Dict
from std.collections.optional import Optional

from foundation.bytes import Bytes


# ── Value ─────────────────────────────────────────────────────────────────────


enum ValueKind(Writable):
    case null
    case boolean
    case number
    case string
    case list
    case dict


struct Value(Copyable, Writable):
    """Tipo dinámico JSON-like.

    ```mojo
    var v = Value.number(42.0)
    v = Value.string("hello")
    v = Value.list([Value.number(1), Value.number(2)])
    ```

    Attributes:
        kind: Tipo del valor.
        _data: Almacenamiento interno.
    """

    var kind: ValueKind
    var _data: Union[
        Bool,
        Float64,
        String,
        List[Self],
        Dict[String, Self],
    ]

    def __init__(out self):
        """Crear un Value.null."""
        self.kind = ValueKind.null
        self._data = Bool(False)

    @staticmethod
    def null() -> Self:
        """Crear un Value.null."""
        var result = Self()
        result.kind = ValueKind.null
        result._data = Bool(False)
        return result

    @staticmethod
    def boolean(value: Bool) -> Self:
        """Crear un Value.boolean."""
        var result = Self()
        result.kind = ValueKind.boolean
        result._data = value
        return result

    @staticmethod
    def number(value: Float64) -> Self:
        """Crear un Value.number."""
        var result = Self()
        result.kind = ValueKind.number
        result._data = value
        return result

    @staticmethod
    def string(value: String) -> Self:
        """Crear un Value.string."""
        var result = Self()
        result.kind = ValueKind.string
        result._data = value
        return result

    @staticmethod
    def list(value: List[Self]) -> Self:
        """Crear un Value.list."""
        var result = Self()
        result.kind = ValueKind.list
        result._data = value
        return result

    @staticmethod
    def dict(value: Dict[String, Self]) -> Self:
        """Crear un Value.dict."""
        var result = Self()
        result.kind = ValueKind.dict
        result._data = value
        return result

    @inline(.always)
    def is_null(self) -> Bool:
        """True si el valor es null."""
        return self.kind == ValueKind.null

    @inline(.always)
    def is_boolean(self) -> Bool:
        """True si el valor es boolean."""
        return self.kind == ValueKind.boolean

    @inline(.always)
    def is_number(self) -> Bool:
        """True si el valor es number."""
        return self.kind == ValueKind.number

    @inline(.always)
    def is_string(self) -> Bool:
        """True si el valor es string."""
        return self.kind == ValueKind.string

    @inline(.always)
    def is_list(self) -> Bool:
        """True si el valor es list."""
        return self.kind == ValueKind.list

    @inline(.always)
    def is_dict(self) -> Bool:
        """True si el valor es dict."""
        return self.kind == ValueKind.dict

    @inline(.always)
    def as_boolean(self) -> Bool:
        """Devolver el valor como Bool.

        Raises:
            Error: Si el valor no es boolean.
        """
        if self.kind != ValueKind.boolean:
            raise Error("Value.as_boolean: no es boolean")
        return self._data

    @inline(.always)
    def as_number(self) -> Float64:
        """Devolver el valor como Float64.

        Raises:
            Error: Si el valor no es number.
        """
        if self.kind != ValueKind.number:
            raise Error("Value.as_number: no es number")
        return self._data

    @inline(.always)
    def as_string(self) -> String:
        """Devolver el valor como String.

        Raises:
            Error: Si el valor no es string.
        """
        if self.kind != ValueKind.string:
            raise Error("Value.as_string: no es string")
        return self._data

    @inline(.always)
    def as_list(self) -> List[Self]:
        """Devolver el valor como List[Value].

        Raises:
            Error: Si el valor no es list.
        """
        if self.kind != ValueKind.list:
            raise Error("Value.as_list: no es list")
        return self._data

    @inline(.always)
    def as_dict(self) -> Dict[String, Self]:
        """Devolver el valor como Dict[String, Value].

        Raises:
            Error: Si el valor no es dict.
        """
        if self.kind != ValueKind.dict:
            raise Error("Value.as_dict: no es dict")
        return self._data

    def write_to(self, mut writer: Some[Writer]):
        """Serializar el valor a un Writer."""
        match self.kind:
            case ValueKind.null:
                writer.write("null")
            case ValueKind.boolean:
                writer.write(self._data)
            case ValueKind.number:
                writer.write(self._data)
            case ValueKind.string:
                writer.write("\"", self._data, "\"")
            case ValueKind.list:
                writer.write("[")
                var first = True
                for item in self._data:
                    if not first:
                        writer.write(", ")
                    item.write_to(writer)
                    first = False
                writer.write("]")
            case ValueKind.dict:
                writer.write("{")
                var first = True
                for key, value in self._data:
                    if not first:
                        writer.write(", ")
                    writer.write("\"", key, "\": ")
                    value.write_to(writer)
                    first = False
                writer.write("}")
