"""Resultados, filas y valores del cliente MariaDB/MySQL.

``Row`` es una instantánea inmutable que sobrevive al ``Result`` y a la
conexión. ``Value`` es la unión tipada de celdas (nula, entera, real, texto o
blob) usada por el driver y por el adaptador de DBBridge.
"""

from std.algorithm.functional import vectorize
from std.memory import ArcPointer
from std.sys.info import simd_width_of

from ..types.errors import MysqlError


union Value(Copyable, Movable, Writable):
    """Valor tipado de una celda MariaDB/MySQL.

    Cases:
        null: SQL NULL.
        integer: Entero de 64 bits.
        real: Real de 64 bits.
        text: Texto UTF-8 (incluye DECIMAL y fechas en su forma textual).
        blob: Bytes binarios.
    """

    case null()
    case integer(Int64)
    case real(Float64)
    case text(String)
    case blob(List[UInt8])

    def is_null(self) -> Bool:
        """Indica si el caso activo es SQL NULL."""
        match self:
            case .null():
                return True
            case _:
                return False

    def write_to(self, mut writer: Some[Writer]):
        """Escribe el valor en forma legible."""
        match self:
            case .null():
                writer.write("NULL")
            case .integer(v):
                writer.write(v)
            case .real(v):
                writer.write(v)
            case .text(v):
                writer.write(v)
            case .blob(v):
                writer.write("<blob ", len(v), " bytes>")


def _bytes_to_string(data: List[UInt8], length: Int) -> String:
    """Convierte los primeros ``length`` bytes UTF-8 a ``String``."""
    var n = length
    if n > len(data):
        n = len(data)
    if n <= 0:
        return String("")
    return String(StringSpan(unsafe_from_utf8=Span(data)[0:n]))


comptime _INT64_MAX_DIV10: UInt64 = 922337203685477580
comptime _INT64_MAX_MOD10: UInt64 = 7
comptime _INT64_MIN_MOD10: UInt64 = 8


def _parse_int64_opt(text: String) -> Optional[Int64]:
    """Parsea un entero decimal ASCII con comprobación de rango.

    Args:
        text: Texto decimal opcionalmente con signo.

    Returns:
        El entero o ``None`` si el texto es inválido o desborda ``Int64``.
    """
    var b = text.as_bytes()
    var n = len(b)
    if n == 0:
        return None
    var i = 0
    var negative = False
    if b[0] == UInt8(45):
        negative = True
        i = 1
    elif b[0] == UInt8(43):
        i = 1
    if i >= n:
        return None
    var last_limit = _INT64_MIN_MOD10 if negative else _INT64_MAX_MOD10
    var acc: UInt64 = 0
    while i < n:
        var c = b[i]
        if c < UInt8(48) or c > UInt8(57):
            return None
        var d = UInt64(c - UInt8(48))
        if acc > _INT64_MAX_DIV10 or (
            acc == _INT64_MAX_DIV10 and d > last_limit
        ):
            return None
        acc = acc * UInt64(10) + d
        i += 1
    if negative:
        if acc == 0:
            return Int64(0)
        return -(Int64(acc - 1)) - 1
    return Int64(acc)


def _parse_float64(text: String) raises MysqlError -> Float64:
    """Parsea un real ASCII; lanza ``MysqlError`` si el texto no es válido."""
    try:
        return Float64(text)
    except:
        raise MysqlError(
            errno=UInt32(1366),
            sqlstate=String("22018"),
            message="mariadb: no se puede convertir a Float64: '" + text + "'",
        )


def _copy_bytes_from(src: Pointer[UInt8, _], n: Int) -> List[UInt8]:
    """Copia ``n`` bytes desde ``src`` a una lista nueva con SIMD.

    Args:
        src: Origen con al menos ``n`` bytes legibles.
        n: Número de bytes a copiar.

    Returns:
        Lista propia con los bytes copiados.
    """
    var out = List[UInt8](unsafe_uninit_length=n)
    if n == 0:
        return out^
    var dst = out.unsafe_ptr()

    @inline(.always)
    def body[width: Int](i: Int) {src, dst}:
        # SAFETY: vectorize limita los bloques vectoriales a i + width <= n.
        var chunk = src.unsafe_load[width=width](i)
        dst.unsafe_store(i, chunk)

    vectorize[simd_width_of[DType.uint8]()](n, body)
    return out^


def _string_to_bytes(text: String) -> List[UInt8]:
    """Copia el contenido de ``text`` a una lista de bytes."""
    return _copy_bytes_from(text.unsafe_ptr(), text.byte_length())


@fieldwise_init
struct _Names(Copyable, Movable):
    """Nombres de columna compartidos entre las filas de un resultado."""

    var names: List[String]


@fieldwise_init
struct _Values(Copyable, Movable):
    """Celdas de una fila compartidas por ``ArcPointer``."""

    var values: List[Value]


struct Row(Copyable, Movable, Sized, Writable):
    """Instantánea inmutable de una fila de resultado."""

    var _values: ArcPointer[_Values]
    var _names: ArcPointer[_Names]

    def __init__(out self, var values: List[Value], var names: List[String]):
        """Construye una fila owned a partir de sus celdas y nombres.

        Args:
            values: Celdas de la fila.
            names: Nombres de columna en orden de proyección.
        """
        self._values = ArcPointer(_Values(values^))
        self._names = ArcPointer(_Names(names^))

    def __init__(out self, var values: List[Value], shared: ArcPointer[_Names]):
        """Construye una fila compartiendo nombres ya empaquetados.

        Args:
            values: Celdas de la fila.
            shared: Nombres compartidos por todas las filas del resultado.
        """
        self._values = ArcPointer(_Values(values^))
        self._names = shared

    def __len__(self) -> Int:
        """Número de columnas."""
        return len(self._values[].values)

    def column_count(self) -> Int:
        """Número de columnas de la fila."""
        return len(self._values[].values)

    def column_name(self, index: Int) raises MysqlError -> String:
        """Devuelve el nombre de la columna ``index``."""
        if index < 0 or index >= len(self._names[].names):
            raise MysqlError(
                sqlstate=String("HY000"),
                message="mariadb: índice de columna fuera de rango",
            )
        return self._names[].names[index]

    def column_index(self, name: StringSpan) -> Int:
        """Devuelve el índice 0-based de ``name`` o ``-1`` si no existe."""
        for i in range(len(self._names[].names)):
            if self._names[].names[i] == name:
                return i
        return -1

    def _resolve(self, name: StringSpan) raises MysqlError -> Int:
        var i = self.column_index(name)
        if i < 0:
            raise MysqlError(
                sqlstate=String("HY000"),
                message="mariadb: no existe la columna: " + String(name),
            )
        return i

    def _check(self, index: Int) raises MysqlError -> Int:
        if index < 0 or index >= len(self._values[].values):
            raise MysqlError(
                sqlstate=String("HY000"),
                message="mariadb: índice de columna fuera de rango",
            )
        return index

    def get(self, index: Int) raises MysqlError -> Value:
        """Devuelve una copia del ``Value`` de la columna ``index``."""
        return self._values[].values[self._check(index)].copy()

    def get(self, name: StringSpan) raises MysqlError -> Value:
        """Devuelve una copia del ``Value`` de la columna ``name``."""
        return self.get(self._resolve(name))

    def is_null(self, index: Int) raises MysqlError -> Bool:
        """Indica si la columna ``index`` contiene SQL NULL."""
        match self._values[].values[self._check(index)]:
            case .null():
                return True
            case _:
                return False

    def is_null(self, name: StringSpan) raises MysqlError -> Bool:
        """Indica si la columna ``name`` contiene SQL NULL."""
        return self.is_null(self._resolve(name))

    def int64(self, index: Int) raises MysqlError -> Int64:
        """Lee una celda como entero de 64 bits."""
        match self._values[].values[self._check(index)]:
            case .integer(v):
                return v
            case .real(v):
                return Int64(v)
            case .text(v):
                if case .some(parsed) = _parse_int64_opt(v):
                    return parsed
                raise MysqlError(
                    errno=UInt32(1366),
                    sqlstate=String("22018"),
                    message="mariadb: entero inválido: '" + v + "'",
                )
            case .null():
                raise MysqlError(
                    sqlstate=String("22004"),
                    message="mariadb: valor NULL en columna " + String(index),
                )
            case .blob(_):
                raise MysqlError(
                    sqlstate=String("22018"),
                    message="mariadb: blob no convertible a entero",
                )

    def int64(self, name: StringSpan) raises MysqlError -> Int64:
        """Lee una celda por nombre como entero de 64 bits."""
        return self.int64(self._resolve(name))

    def int32(self, index: Int) raises MysqlError -> Int32:
        """Lee una celda como entero de 32 bits."""
        return Int32(self.int64(index))

    def int32(self, name: StringSpan) raises MysqlError -> Int32:
        """Lee una celda por nombre como entero de 32 bits."""
        return Int32(self.int64(name))

    def float64(self, index: Int) raises MysqlError -> Float64:
        """Lee una celda como real de 64 bits."""
        match self._values[].values[self._check(index)]:
            case .real(v):
                return v
            case .integer(v):
                return Float64(v)
            case .text(v):
                return _parse_float64(v)
            case .null():
                raise MysqlError(
                    sqlstate=String("22004"),
                    message="mariadb: valor NULL en columna " + String(index),
                )
            case .blob(_):
                raise MysqlError(
                    sqlstate=String("22018"),
                    message="mariadb: blob no convertible a Float64",
                )

    def float64(self, name: StringSpan) raises MysqlError -> Float64:
        """Lee una celda por nombre como real de 64 bits."""
        return self.float64(self._resolve(name))

    def text(self, index: Int) raises MysqlError -> String:
        """Lee una celda como texto."""
        match self._values[].values[self._check(index)]:
            case .text(v):
                return v
            case .integer(v):
                return String(v)
            case .real(v):
                return String(v)
            case .null():
                raise MysqlError(
                    sqlstate=String("22004"),
                    message="mariadb: valor NULL en columna " + String(index),
                )
            case .blob(_):
                raise MysqlError(
                    sqlstate=String("22018"),
                    message="mariadb: blob no convertible a texto",
                )

    def text(self, name: StringSpan) raises MysqlError -> String:
        """Lee una celda por nombre como texto."""
        return self.text(self._resolve(name))

    def bool(self, index: Int) raises MysqlError -> Bool:
        """Lee una celda como booleano."""
        match self._values[].values[self._check(index)]:
            case .integer(v):
                return v != 0
            case .real(v):
                return v != 0.0
            case .text(v):
                var lowered = v.lower()
                if (
                    lowered == "1"
                    or lowered == "true"
                    or lowered == "t"
                    or lowered == "yes"
                ):
                    return True
                if (
                    lowered == "0"
                    or lowered == "false"
                    or lowered == "f"
                    or lowered == "no"
                    or lowered == ""
                ):
                    return False
                raise MysqlError(
                    sqlstate=String("22018"),
                    message="mariadb: booleano inválido: '" + v + "'",
                )
            case .null():
                raise MysqlError(
                    sqlstate=String("22004"),
                    message="mariadb: valor NULL en columna " + String(index),
                )
            case .blob(_):
                raise MysqlError(
                    sqlstate=String("22018"),
                    message="mariadb: blob no convertible a booleano",
                )

    def bool(self, name: StringSpan) raises MysqlError -> Bool:
        """Lee una celda por nombre como booleano."""
        return self.bool(self._resolve(name))

    def blob(self, index: Int) raises MysqlError -> List[UInt8]:
        """Lee una celda como bytes."""
        match self._values[].values[self._check(index)]:
            case .blob(v):
                return v.copy()
            case .text(v):
                return _string_to_bytes(v)
            case .null():
                raise MysqlError(
                    sqlstate=String("22004"),
                    message="mariadb: valor NULL en columna " + String(index),
                )
            case _:
                raise MysqlError(
                    sqlstate=String("22018"),
                    message="mariadb: la celda no es binaria",
                )

    def blob(self, name: StringSpan) raises MysqlError -> List[UInt8]:
        """Lee una celda por nombre como bytes."""
        return self.blob(self._resolve(name))

    def opt_text(self, index: Int) raises MysqlError -> Optional[String]:
        """Lee texto, devolviendo ``None`` si la celda es NULL."""
        if self.is_null(index):
            return None
        return self.text(index)

    def opt_text(self, name: StringSpan) raises MysqlError -> Optional[String]:
        """Lee texto por nombre, devolviendo ``None`` si es NULL."""
        return self.opt_text(self._resolve(name))

    def opt_int64(self, index: Int) raises MysqlError -> Optional[Int64]:
        """Lee un entero, devolviendo ``None`` si la celda es NULL."""
        if self.is_null(index):
            return None
        return self.int64(index)

    def opt_float64(self, index: Int) raises MysqlError -> Optional[Float64]:
        """Lee un real, devolviendo ``None`` si la celda es NULL."""
        if self.is_null(index):
            return None
        return self.float64(index)

    def opt_blob(self, index: Int) raises MysqlError -> Optional[List[UInt8]]:
        """Lee bytes, devolviendo ``None`` si la celda es NULL."""
        if self.is_null(index):
            return None
        return self.blob(index)

    def write_to(self, mut writer: Some[Writer]):
        """Escribe la fila como ``Row(col=valor, ...)``."""
        writer.write("Row(")
        for i in range(len(self._values[].values)):
            if i > 0:
                writer.write(", ")
            writer.write(self._names[].names[i], "=")
            self._values[].values[i].write_to(writer)
        writer.write(")")


@fieldwise_init
struct _Rows(Copyable, Movable):
    """Filas de un resultado compartidas por copias de ``Result``."""

    var rows: List[Row]


struct Result(Copyable, Movable, Sized):
    """Conjunto materializado de filas producido por una sentencia."""

    var _rows: ArcPointer[_Rows]
    var _names: List[String]
    var _affected: Int64
    var _insert_id: Int64

    def __init__(
        out self,
        var rows: List[Row],
        var names: List[String],
        affected: Int64 = 0,
        insert_id: Int64 = 0,
    ):
        """Construye un resultado materializado.

        Args:
            rows: Filas devueltas.
            names: Nombres de columna.
            affected: Filas afectadas por la sentencia.
            insert_id: Último id insertado en la conexión.
        """
        self._rows = ArcPointer(_Rows(rows^))
        self._names = names^
        self._affected = affected
        self._insert_id = insert_id

    def __len__(self) -> Int:
        """Número de filas."""
        return len(self._rows[].rows)

    def row_count(self) -> Int:
        """Número de filas del resultado."""
        return len(self._rows[].rows)

    def column_count(self) -> Int:
        """Número de columnas."""
        return len(self._names)

    def column_name(self, index: Int) raises MysqlError -> String:
        """Devuelve el nombre de la columna ``index``."""
        if index < 0 or index >= len(self._names):
            raise MysqlError(
                sqlstate=String("HY000"),
                message="mariadb: índice de columna fuera de rango",
            )
        return self._names[index]

    def rows_affected(self) -> Int64:
        """Filas modificadas por la sentencia."""
        return self._affected

    def last_insert_id(self) -> Int64:
        """Último identificador autoincremental insertado."""
        return self._insert_id

    def is_empty(self) -> Bool:
        """Indica si el resultado no tiene filas."""
        return len(self._rows[].rows) == 0

    def row(self, index: Int) raises MysqlError -> Row:
        """Devuelve la fila ``index`` (0-based)."""
        if index < 0 or index >= len(self._rows[].rows):
            raise MysqlError(
                sqlstate=String("HY000"),
                message="mariadb: índice de fila fuera de rango",
            )
        return self._rows[].rows[index].copy()

    def __getitem__(self, index: Int) raises MysqlError -> Row:
        """Alias de ``row(index)``."""
        return self.row(index)
