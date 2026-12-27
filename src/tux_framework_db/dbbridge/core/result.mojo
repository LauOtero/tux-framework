"""Resultados, filas y acceso tipado portables de DBBridge.

``Row`` es una instantánea inmutable que sobrevive al ``Result`` y a la
conexión. Los accesores tipados (``int64``, ``float64``, ``text``, ``bool``,
``blob``) lanzan ``DbError`` con ``DbErrorKind.type_mismatch`` si el tipo no
es convertible, y ``DbErrorKind.not_found`` si la columna no existe.
"""

from std.memory import ArcPointer

from .bytes import copy_bytes_to_list
from .types import DbError, DbErrorKind, Value


@fieldwise_init
struct _Schema(Copyable, Movable):
    """Nombres de columna compartidos entre ``Result`` y sus ``Row``."""

    var names: List[String]


@fieldwise_init
struct _RowData(Copyable, Movable):
    """Celdas de una fila compartidas por ``ArcPointer``."""

    var values: List[Value]


@fieldwise_init
struct _ResultData(Copyable, Movable):
    """Esquema y filas compartidos por copias de ``Result``."""

    var schema: ArcPointer[_Schema]
    var rows: List[Row]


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


@inline(.always)
def _ascii_ieq(value: StringSpan, lower: StringSpan) -> Bool:
    """Compara ``value`` con ``lower`` sin distinguir mayúsculas ASCII.

    Args:
        value: Texto de entrada.
        lower: Referencia esperada en minúsculas ASCII.

    Returns:
        ``True`` si coinciden ignorando mayúsculas ASCII.
    """
    if value.byte_length() != lower.byte_length():
        return False
    var a = value.as_bytes()
    var b = lower.as_bytes()
    for i in range(len(a)):
        var c = a[i]
        if c >= UInt8(65) and c <= UInt8(90):
            c += UInt8(32)
        if c != b[i]:
            return False
    return True


def _parse_float64(text: String) raises DbError -> Float64:
    """Parsea un real ASCII; lanza ``DbError`` si no es válido."""
    try:
        return Float64(text)
    except:
        raise DbError(
            DbErrorKind.type_mismatch,
            "dbbridge: no se puede convertir a Float64: '" + text + "'",
        )


def _string_to_bytes(text: String) -> List[UInt8]:
    """Copia el contenido de ``text`` a una lista de bytes.

    Args:
        text: Texto UTF-8.

    Returns:
        Lista propia con los bytes UTF-8.
    """
    return copy_bytes_to_list(text.unsafe_ptr(), text.byte_length())


def _column_not_found(name: String) -> DbError:
    """Construye un ``DbError`` de columna inexistente."""
    return DbError(
        DbErrorKind.not_found,
        "dbbridge: no existe la columna '" + name + "'",
    )


def _out_of_range(what: String, index: Int) -> DbError:
    """Construye un ``DbError`` de índice fuera de rango."""
    return DbError(
        DbErrorKind.invalid_parameter,
        "dbbridge: índice de " + what + " fuera de rango: " + String(index),
    )


def _null_error(what: String) -> DbError:
    """Construye un ``DbError`` por lectura tipada de un NULL."""
    return DbError(
        DbErrorKind.type_mismatch,
        "dbbridge: valor NULL al leer como " + what + " (use is_null/opt_*)",
    )


def _type_error(what: String) -> DbError:
    """Construye un ``DbError`` por conversión incompatible."""
    return DbError(
        DbErrorKind.type_mismatch,
        "dbbridge: conversión incompatible a " + what,
    )


struct Row(Copyable, Movable, Sized, Writable):
    """Vista inmutable de una fila de resultado."""

    var _schema: ArcPointer[_Schema]
    var _data: ArcPointer[_RowData]

    def __init__(
        out self, schema: ArcPointer[_Schema], var values: List[Value]
    ):
        """Construye una fila owned.

        Args:
            schema: Nombres de columna compartidos.
            values: Celdas de la fila.
        """
        self._schema = schema
        self._data = ArcPointer(_RowData(values^))

    def __len__(self) -> Int:
        """Número de columnas.

        Returns:
            Cantidad de celdas de la fila.
        """
        return len(self._data[].values)

    def column_count(self) -> Int:
        """Número de columnas de la fila.

        Returns:
            Cantidad de columnas.
        """
        return len(self._data[].values)

    def column_name(self, index: Int) raises DbError -> String:
        """Devuelve el nombre de la columna ``index``.

        Args:
            index: Índice 0-based de la columna.

        Returns:
            Nombre de la columna.

        Raises:
            DbError: Si ``index`` está fuera de rango.
        """
        if index < 0 or index >= len(self._data[].values):
            raise _out_of_range("columna", index)
        return self._schema[].names[index]

    def column_index(self, name: StringSpan) -> Optional[Int]:
        """Busca una columna por nombre.

        Args:
            name: Nombre de columna.

        Returns:
            Índice 0-based o ``None`` si no existe.
        """
        for i in range(len(self._schema[].names)):
            if self._schema[].names[i] == name:
                return i
        return None

    def _resolve(self, name: StringSpan) raises DbError -> Int:
        if case .some(i) = self.column_index(name):
            return i
        raise _column_not_found(String(name))

    def _check(self, index: Int) raises DbError -> Int:
        if index < 0 or index >= len(self._data[].values):
            raise _out_of_range("columna", index)
        return index

    def get(self, index: Int) raises DbError -> Value:
        """Devuelve una copia del ``Value`` de la columna ``index``.

        Args:
            index: Índice 0-based de la columna.

        Returns:
            Copia del valor almacenado.

        Raises:
            DbError: Si ``index`` está fuera de rango.
        """
        return self._data[].values[self._check(index)].copy()

    def get(self, name: StringSpan) raises DbError -> Value:
        """Devuelve una copia del ``Value`` de la columna ``name``.

        Args:
            name: Nombre de columna.

        Returns:
            Copia del valor almacenado.

        Raises:
            DbError: Si la columna no existe.
        """
        return self.get(self._resolve(name))

    def is_null(self, index: Int) raises DbError -> Bool:
        """Indica si la columna ``index`` contiene SQL NULL.

        Args:
            index: Índice 0-based de la columna.

        Returns:
            ``True`` si la celda es NULL.

        Raises:
            DbError: Si ``index`` está fuera de rango.
        """
        match self._data[].values[self._check(index)]:
            case .null():
                return True
            case _:
                return False

    def is_null(self, name: StringSpan) raises DbError -> Bool:
        """Indica si la columna ``name`` contiene SQL NULL.

        Args:
            name: Nombre de columna.

        Returns:
            ``True`` si la celda es NULL.

        Raises:
            DbError: Si la columna no existe.
        """
        return self.is_null(self._resolve(name))

    def int64(self, index: Int) raises DbError -> Int64:
        """Lee una celda como entero de 64 bits.

        Args:
            index: Índice 0-based de la columna.

        Returns:
            Valor entero.

        Raises:
            DbError: Si el índice es inválido, la celda es NULL o no convertible.
        """
        match self._data[].values[self._check(index)]:
            case .integer(v):
                return v
            case .real(v):
                return Int64(v)
            case .text(v):
                if case .some(parsed) = _parse_int64_opt(v):
                    return parsed
                raise DbError(
                    DbErrorKind.type_mismatch,
                    "dbbridge: entero inválido: '" + v + "'",
                )
            case .null():
                raise _null_error("Int64")
            case .blob(_):
                raise _type_error("Int64")

    def int64(self, name: StringSpan) raises DbError -> Int64:
        """Lee una celda por nombre como entero de 64 bits.

        Args:
            name: Nombre de columna.

        Returns:
            Valor entero.

        Raises:
            DbError: Si la columna no existe o la celda no es convertible.
        """
        return self.int64(self._resolve(name))

    def int32(self, index: Int) raises DbError -> Int32:
        """Lee una celda como entero de 32 bits.

        Args:
            index: Índice 0-based de la columna.

        Returns:
            Valor entero de 32 bits.

        Raises:
            DbError: Si la celda no es convertible a entero.
        """
        return Int32(self.int64(index))

    def int32(self, name: StringSpan) raises DbError -> Int32:
        """Lee una celda por nombre como entero de 32 bits.

        Args:
            name: Nombre de columna.

        Returns:
            Valor entero de 32 bits.

        Raises:
            DbError: Si la columna no existe o la celda no es convertible.
        """
        return Int32(self.int64(name))

    def float64(self, index: Int) raises DbError -> Float64:
        """Lee una celda como real de 64 bits.

        Args:
            index: Índice 0-based de la columna.

        Returns:
            Valor real.

        Raises:
            DbError: Si el índice es inválido, la celda es NULL o no convertible.
        """
        match self._data[].values[self._check(index)]:
            case .real(v):
                return v
            case .integer(v):
                return Float64(v)
            case .text(v):
                return _parse_float64(v)
            case .null():
                raise _null_error("Float64")
            case .blob(_):
                raise _type_error("Float64")

    def float64(self, name: StringSpan) raises DbError -> Float64:
        """Lee una celda por nombre como real de 64 bits.

        Args:
            name: Nombre de columna.

        Returns:
            Valor real.

        Raises:
            DbError: Si la columna no existe o la celda no es convertible.
        """
        return self.float64(self._resolve(name))

    def text(self, index: Int) raises DbError -> String:
        """Lee una celda como texto.

        Args:
            index: Índice 0-based de la columna.

        Returns:
            Texto de la celda.

        Raises:
            DbError: Si el índice es inválido, la celda es NULL o es un blob.
        """
        match self._data[].values[self._check(index)]:
            case .text(v):
                return v
            case .integer(v):
                return String(v)
            case .real(v):
                return String(v)
            case .null():
                raise _null_error("String")
            case .blob(_):
                raise _type_error("String")

    def text(self, name: StringSpan) raises DbError -> String:
        """Lee una celda por nombre como texto.

        Args:
            name: Nombre de columna.

        Returns:
            Texto de la celda.

        Raises:
            DbError: Si la columna no existe o la celda no es convertible.
        """
        return self.text(self._resolve(name))

    def bool(self, index: Int) raises DbError -> Bool:
        """Lee una celda como booleano.

        Args:
            index: Índice 0-based de la columna.

        Returns:
            Valor booleano.

        Raises:
            DbError: Si la celda es NULL o no convertible a booleano.
        """
        match self._data[].values[self._check(index)]:
            case .integer(v):
                return v != 0
            case .real(v):
                return v != 0.0
            case .text(v):
                if (
                    _ascii_ieq(v, "1")
                    or _ascii_ieq(v, "true")
                    or _ascii_ieq(v, "t")
                    or _ascii_ieq(v, "yes")
                    or _ascii_ieq(v, "on")
                ):
                    return True
                if (
                    _ascii_ieq(v, "0")
                    or _ascii_ieq(v, "false")
                    or _ascii_ieq(v, "f")
                    or _ascii_ieq(v, "no")
                    or _ascii_ieq(v, "off")
                    or _ascii_ieq(v, "")
                ):
                    return False
                raise DbError(
                    DbErrorKind.type_mismatch,
                    "dbbridge: booleano inválido: '" + v + "'",
                )
            case .null():
                raise _null_error("Bool")
            case .blob(_):
                raise _type_error("Bool")

    def bool(self, name: StringSpan) raises DbError -> Bool:
        """Lee una celda por nombre como booleano.

        Args:
            name: Nombre de columna.

        Returns:
            Valor booleano.

        Raises:
            DbError: Si la columna no existe o la celda no es convertible.
        """
        return self.bool(self._resolve(name))

    def blob(self, index: Int) raises DbError -> List[UInt8]:
        """Lee una celda como bytes.

        Args:
            index: Índice 0-based de la columna.

        Returns:
            Copia de los bytes.

        Raises:
            DbError: Si la celda es NULL o no binaria.
        """
        match self._data[].values[self._check(index)]:
            case .blob(v):
                return v.copy()
            case .text(v):
                return _string_to_bytes(v)
            case .null():
                raise _null_error("blob")
            case _:
                raise _type_error("blob")

    def blob(self, name: StringSpan) raises DbError -> List[UInt8]:
        """Lee una celda por nombre como bytes.

        Args:
            name: Nombre de columna.

        Returns:
            Copia de los bytes.

        Raises:
            DbError: Si la columna no existe o la celda no es binaria.
        """
        return self.blob(self._resolve(name))

    def opt_text(self, index: Int) raises DbError -> Optional[String]:
        """Lee texto, devolviendo ``None`` si la celda es NULL.

        Args:
            index: Índice 0-based de la columna.

        Returns:
            Texto o ``None``.

        Raises:
            DbError: Si el índice es inválido o la celda no es textual.
        """
        if self.is_null(index):
            return None
        return self.text(index)

    def opt_text(self, name: StringSpan) raises DbError -> Optional[String]:
        """Lee texto por nombre, devolviendo ``None`` si es NULL.

        Args:
            name: Nombre de columna.

        Returns:
            Texto o ``None``.

        Raises:
            DbError: Si la columna no existe o la celda no es textual.
        """
        return self.opt_text(self._resolve(name))

    def opt_int64(self, index: Int) raises DbError -> Optional[Int64]:
        """Lee un entero, devolviendo ``None`` si la celda es NULL.

        Args:
            index: Índice 0-based de la columna.

        Returns:
            Entero o ``None``.

        Raises:
            DbError: Si el índice es inválido o la celda no es convertible.
        """
        if self.is_null(index):
            return None
        return self.int64(index)

    def opt_int64(self, name: StringSpan) raises DbError -> Optional[Int64]:
        """Lee un entero por nombre, devolviendo ``None`` si es NULL.

        Args:
            name: Nombre de columna.

        Returns:
            Entero o ``None``.

        Raises:
            DbError: Si la columna no existe o la celda no es convertible.
        """
        return self.opt_int64(self._resolve(name))

    def opt_float64(self, index: Int) raises DbError -> Optional[Float64]:
        """Lee un real, devolviendo ``None`` si la celda es NULL.

        Args:
            index: Índice 0-based de la columna.

        Returns:
            Real o ``None``.

        Raises:
            DbError: Si el índice es inválido o la celda no es convertible.
        """
        if self.is_null(index):
            return None
        return self.float64(index)

    def opt_float64(self, name: StringSpan) raises DbError -> Optional[Float64]:
        """Lee un real por nombre, devolviendo ``None`` si es NULL.

        Args:
            name: Nombre de columna.

        Returns:
            Real o ``None``.

        Raises:
            DbError: Si la columna no existe o la celda no es convertible.
        """
        return self.opt_float64(self._resolve(name))

    def opt_blob(self, index: Int) raises DbError -> Optional[List[UInt8]]:
        """Lee bytes, devolviendo ``None`` si la celda es NULL.

        Args:
            index: Índice 0-based de la columna.

        Returns:
            Bytes o ``None``.

        Raises:
            DbError: Si el índice es inválido o la celda no es binaria.
        """
        if self.is_null(index):
            return None
        return self.blob(index)

    def opt_blob(
        self, name: StringSpan
    ) raises DbError -> Optional[List[UInt8]]:
        """Lee bytes por nombre, devolviendo ``None`` si es NULL.

        Args:
            name: Nombre de columna.

        Returns:
            Bytes o ``None``.

        Raises:
            DbError: Si la columna no existe o la celda no es binaria.
        """
        return self.opt_blob(self._resolve(name))

    def write_to(self, mut writer: Some[Writer]):
        """Escribe la fila como ``Row(col=valor, ...)``.

        Args:
            writer: Destino de texto.
        """
        writer.write("Row(")
        for i in range(len(self._data[].values)):
            if i > 0:
                writer.write(", ")
            writer.write(self._schema[].names[i], "=")
            self._data[].values[i].write_to(writer)
        writer.write(")")


struct Result(Copyable, Movable, Sized, Writable):
    """Conjunto materializado de filas devuelto por una consulta."""

    var _data: ArcPointer[_ResultData]
    var _affected: Int64
    var _insert_id: Int64

    def __init__(
        out self,
        schema: ArcPointer[_Schema],
        var rows: List[Row],
        affected: Int64 = 0,
        insert_id: Int64 = 0,
    ):
        """Construye un resultado materializado.

        Args:
            schema: Nombres de columna compartidos.
            rows: Filas devueltas.
            affected: Filas afectadas por la sentencia.
            insert_id: Último identificador insertado (-1 si no aplica).
        """
        self._data = ArcPointer(_ResultData(schema, rows^))
        self._affected = affected
        self._insert_id = insert_id

    def __len__(self) -> Int:
        """Número de filas.

        Returns:
            Cantidad de filas materializadas.
        """
        return len(self._data[].rows)

    def row_count(self) -> Int:
        """Número de filas del resultado.

        Returns:
            Cantidad de filas.
        """
        return len(self._data[].rows)

    def column_count(self) -> Int:
        """Número de columnas.

        Returns:
            Cantidad de columnas proyectadas.
        """
        return len(self._data[].schema[].names)

    def column_names(self) -> List[String]:
        """Lista con los nombres de columna.

        Returns:
            Copia de los nombres en orden de proyección.
        """
        return self._data[].schema[].names.copy()

    def column_name(self, index: Int) raises DbError -> String:
        """Devuelve el nombre de la columna ``index``.

        Args:
            index: Índice 0-based de la columna.

        Returns:
            Nombre de la columna.

        Raises:
            DbError: Si ``index`` está fuera de rango.
        """
        if index < 0 or index >= len(self._data[].schema[].names):
            raise _out_of_range("columna", index)
        return self._data[].schema[].names[index]

    def column_index(self, name: StringSpan) -> Optional[Int]:
        """Busca una columna por nombre.

        Args:
            name: Nombre de columna.

        Returns:
            Índice 0-based o ``None`` si no existe.
        """
        for i in range(len(self._data[].schema[].names)):
            if self._data[].schema[].names[i] == name:
                return i
        return None

    def rows_affected(self) -> Int64:
        """Filas modificadas por la sentencia.

        Returns:
            Conteo reportado por el motor.
        """
        return self._affected

    def last_insert_id(self) -> Int64:
        """Último identificador insertado.

        Returns:
            Identificador o ``-1`` si el motor no lo expone.
        """
        return self._insert_id

    def is_empty(self) -> Bool:
        """Indica si el resultado no tiene filas.

        Returns:
            ``True`` si ``row_count() == 0``.
        """
        return len(self._data[].rows) == 0

    def row(self, index: Int) raises DbError -> Row:
        """Devuelve la fila ``index`` (0-based).

        Args:
            index: Índice 0-based de la fila.

        Returns:
            Copia de la fila.

        Raises:
            DbError: Si ``index`` está fuera de rango.
        """
        if index < 0 or index >= len(self._data[].rows):
            raise _out_of_range("fila", index)
        return self._data[].rows[index].copy()

    def __getitem__(self, index: Int) raises DbError -> Row:
        """Alias de ``row(index)``.

        Args:
            index: Índice 0-based de la fila.

        Returns:
            Copia de la fila.

        Raises:
            DbError: Si ``index`` está fuera de rango.
        """
        return self.row(index)

    def rows(self) -> List[Row]:
        """Devuelve una lista con las filas materializadas.

        Returns:
            Copia de todas las filas.
        """
        return self._data[].rows.copy()

    def limit_rows(self, max_rows: Int) -> Result:
        """Devuelve un resultado con a lo sumo ``max_rows`` filas.

        Args:
            max_rows: Límite de filas; ``<= 0`` no aplica límite.

        Returns:
            Resultado compartiendo esquema y contadores con el original.
        """
        var total = len(self._data[].rows)
        if max_rows <= 0 or max_rows >= total:
            return self.copy()
        var kept = List[Row]()
        kept.reserve(max_rows)
        for i in range(max_rows):
            kept.append(self._data[].rows[i].copy())
        return Result(
            self._data[].schema, kept^, self._affected, self._insert_id
        )

    def __iter__(self) -> ResultIterator:
        """Iterador sobre las filas del resultado.

        Returns:
            Iterador que produce ``Row``.
        """
        return ResultIterator(self)

    def write_to(self, mut writer: Some[Writer]):
        """Escribe un resumen del resultado.

        Args:
            writer: Destino de texto.
        """
        writer.write(
            "Result(rows=",
            len(self._data[].rows),
            ", columns=",
            len(self._data[].schema[].names),
            ", affected=",
            self._affected,
            ")",
        )


struct ResultIterator(Iterator):
    """Iterador de ``Result`` para bucles ``for``."""

    comptime Element = Row
    """Elemento producido por el iterador."""

    var _data: ArcPointer[_ResultData]
    var _index: Int

    def __init__(out self, result: Result):
        """Crea un iterador sobre ``result``.

        Args:
            result: Resultado a recorrer.
        """
        self._data = result._data
        self._index = 0

    def __next__(mut self) raises StopIteration -> Row:
        """Devuelve la siguiente fila o lanza ``StopIteration``.

        Returns:
            La siguiente ``Row``.

        Raises:
            StopIteration: Al agotar las filas.
        """
        if self._index >= len(self._data[].rows):
            raise StopIteration()
        var out = self._data[].rows[self._index].copy()
        self._index += 1
        return out^


def make_result(
    var column_names: List[String],
    var rows_values: List[List[Value]],
    affected: Int64 = 0,
    insert_id: Int64 = -1,
) -> Result:
    """Construye un ``Result`` a partir de nombres y filas de valores.

    Args:
        column_names: Nombres de columna en orden de proyección.
        rows_values: Una lista de valores por fila.
        affected: Filas afectadas.
        insert_id: Último identificador insertado (-1 si no aplica).

    Returns:
        Resultado listo para el consumidor de la API pública.
    """
    var schema = ArcPointer(_Schema(column_names^))
    # ``List.pop`` extrae valores owned desde el final; se invierte el orden
    # con una segunda pila para conservar el orden original sin copias.
    var reversed_rows = List[Row]()
    reversed_rows.reserve(len(rows_values))
    while len(rows_values) > 0:
        reversed_rows.append(Row(schema, rows_values.pop()))
    var rows = List[Row]()
    rows.reserve(len(reversed_rows))
    while len(reversed_rows) > 0:
        rows.append(reversed_rows.pop())
    return Result(schema, rows^, affected, insert_id)


def empty_result(affected: Int64 = 0, insert_id: Int64 = -1) -> Result:
    """Construye un resultado vacío (sin filas ni columnas).

    Args:
        affected: Filas afectadas.
        insert_id: Último identificador insertado (-1 si no aplica).

    Returns:
        Resultado sin filas ni columnas.
    """
    var schema = ArcPointer(_Schema(List[String]()))
    return Result(schema, List[Row](), affected, insert_id)
