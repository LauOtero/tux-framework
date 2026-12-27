"""Constructor de parámetros posicionales (``?``) para MariaDB/MySQL.

Los valores se almacenan en un ``union`` tipado y se enlazan en el servidor
mediante ``mysql_stmt_bind_param`` (protocolo binario de sentencias
preparadas). Los métodos devuelven el propio constructor para encadenar:
``Params().int64(1).text("ada").null()``.
"""


union Param(Copyable, Movable, Writable):
    """Valor de un parámetro preparado.

    Cases:
        null: SQL NULL.
        int_value: Entero de 64 bits.
        float_value: Real de 64 bits.
        text_value: Texto UTF-8.
        blob_value: Bytes binarios.
        bool_value: Booleano (se envía como ``"1"``/``"0"``).
    """

    case null()
    case int_value(Int64)
    case float_value(Float64)
    case text_value(String)
    case blob_value(List[UInt8])
    case bool_value(Bool)

    def write_to(self, mut writer: Some[Writer]):
        """Escribe el valor en forma legible."""
        match self:
            case .null():
                writer.write("NULL")
            case .int_value(v):
                writer.write(v)
            case .float_value(v):
                writer.write(v)
            case .text_value(v):
                writer.write(v)
            case .blob_value(v):
                writer.write("<blob ", len(v), " bytes>")
            case .bool_value(v):
                writer.write("true" if v else "false")


struct Params(Copyable, Movable, Sized):
    """Lista ordenada de parámetros a enlazar en una sentencia."""

    var _values: List[Param]

    def __init__(out self):
        """Crea una lista vacía de parámetros."""
        self._values = List[Param]()

    def int64(var self, value: Int64) -> Self:
        """Añade un entero de 64 bits."""
        self._values.append(Param.int_value(value))
        return self^

    def int32(var self, value: Int32) -> Self:
        """Añade un entero de 32 bits."""
        self._values.append(Param.int_value(Int64(value)))
        return self^

    def int(var self, value: Int) -> Self:
        """Añade un entero de la plataforma."""
        self._values.append(Param.int_value(Int64(value)))
        return self^

    def uint64(var self, value: UInt64) -> Self:
        """Añade un entero sin signo de 64 bits (convertido a ``Int64``)."""
        self._values.append(Param.int_value(Int64(value)))
        return self^

    def float64(var self, value: Float64) -> Self:
        """Añade un real de 64 bits."""
        self._values.append(Param.float_value(value))
        return self^

    def float32(var self, value: Float32) -> Self:
        """Añade un real de 32 bits."""
        self._values.append(Param.float_value(Float64(value)))
        return self^

    def text(var self, value: StringSpan) -> Self:
        """Añade un texto UTF-8."""
        self._values.append(Param.text_value(String(value)))
        return self^

    def blob(var self, value: Span[UInt8, _]) -> Self:
        """Añade un blob (copia los bytes)."""
        var buf = List[UInt8]()
        buf.reserve(len(value))
        for b in value:
            buf.append(b)
        self._values.append(Param.blob_value(buf^))
        return self^

    def bool(var self, value: Bool) -> Self:
        """Añade un booleano."""
        self._values.append(Param.bool_value(value))
        return self^

    def null(var self) -> Self:
        """Añade un SQL NULL."""
        self._values.append(Param.null())
        return self^

    def __len__(self) -> Int:
        """Devuelve el número de parámetros acumulados."""
        return len(self._values)

    def is_empty(self) -> Bool:
        """Indica si no hay parámetros."""
        return len(self._values) == 0

    def value(self, index: Int) -> Param:
        """Devuelve una copia del parámetro ``index`` (0-based)."""
        return self._values[index].copy()
