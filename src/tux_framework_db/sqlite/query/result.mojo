"""Resultado de consulta SQLite, filas y metadatos de columnas.

``Result`` y ``Row`` comparten una tabla inmutable mediante ``ArcPointer``:
copiar una ``Row`` solo incrementa un contador de referencias y la fila
sobrevive al ``Result`` y a la ``Connection`` que la produjeron.
"""

from std.memory import ArcPointer

from ..types.codes import ResultCode
from ..core.bytes import copy_span_to_list
from ..types.value import Value
from ..types.errors import SqliteError


@fieldwise_init
struct _Header:
    """Nombres de columna compartidos entre ``Statement`` y ``Result``.

    Attributes:
        names: Nombres de columna en orden de proyección.
    """

    var names: List[String]


@fieldwise_init
struct _Table:
    """Tabla inmutable compartida entre ``Result`` y sus ``Row``.

    Attributes:
        columns: Cabecera compartida con los nombres de columna.
        ncols: Número de columnas (evita recorrer la cabecera en caliente).
        cells: Celdas en orden fila-mayor (``row_count * ncols``).
        row_count: Número de filas.
        rows_affected: Filas modificadas por la sentencia (delta de
            ``sqlite3_total_changes64``).
        last_insert_rowid: Último ``rowid`` insertado en la conexión.
    """

    var columns: ArcPointer[_Header]
    var ncols: Int
    var cells: List[Value]
    var row_count: Int
    var rows_affected: Int64
    var last_insert_rowid: Int64


@fieldwise_init
struct Row(Copyable, Movable, Writable):
    """Vista inmutable de una fila de ``Result``.

    Copiar una ``Row`` es barato: comparte la tabla subyacente mediante
    ``ArcPointer``. Los accesores indexados aceptan un índice 0-based o el
    nombre de columna como ``StringSpan``.
    """

    var _table: ArcPointer[_Table]
    var _index: Int

    def _resolve(self, name: StringSpan) raises SqliteError -> Int:
        """Busca el indice de una columna por nombre.

        Args:
            name: Nombre de columna.

        Returns:
            Indice 0-based de la columna.

        Raises:
            SqliteError: Si la columna no existe.
        """
        for i in range(self._table[].ncols):
            if self._table[].columns[].names[i] == name:
                return i
        raise SqliteError(
            ResultCode.error,
            "sqlite: no such column: " + String(name),
        )

    def _check_column(self, column: Int) raises SqliteError -> Int:
        """Valida un indice de columna 0-based.

        Args:
            column: Indice solicitado.

        Returns:
            El mismo indice si es valido.

        Raises:
            SqliteError: Si el indice esta fuera de rango.
        """
        if column < 0 or column >= self._table[].ncols:
            raise SqliteError(
                ResultCode.misuse,
                "sqlite: column index "
                + String(column)
                + " out of range (0.."
                + String(self._table[].ncols - 1)
                + ")",
            )
        return column

    def column_count(self) -> Int:
        """Devuelve el numero de columnas de la fila.

        Returns:
            Numero de columnas.
        """
        return self._table[].ncols

    def column_name(self, column: Int) -> String:
        """Devuelve el nombre de una columna.

        Args:
            column: Indice 0-based de la columna.

        Returns:
            Nombre de la columna.
        """
        return self._table[].columns[].names[column]

    def column_index(self, name: StringSpan) -> Optional[Int]:
        """Busca una columna por nombre sin lanzar error.

        Args:
            name: Nombre de columna.

        Returns:
            Indice 0-based si existe, o ``None``.
        """
        for i in range(self._table[].ncols):
            if self._table[].columns[].names[i] == name:
                return i
        return None

    def is_null(self, column: Int) raises SqliteError -> Bool:
        """Indica si una celda es NULL.

        Args:
            column: Indice 0-based de la columna.

        Returns:
            ``True`` si la celda contiene NULL.

        Raises:
            SqliteError: Si el indice esta fuera de rango.
        """
        var idx = self._check_column(column)
        match self._table[].cells[self._index * self._table[].ncols + idx]:
            case .null():
                return True
            case _:
                return False

    def is_null(self, column: StringSpan) raises SqliteError -> Bool:
        """Indica si una celda es NULL, buscando la columna por nombre.

        Args:
            column: Nombre de la columna.

        Returns:
            ``True`` si la celda contiene NULL.

        Raises:
            SqliteError: Si la columna no existe.
        """
        return self.is_null(self._resolve(column))

    def int64(self, column: Int) raises SqliteError -> Int64:
        """Lee una celda como entero de 64 bits.

        Args:
            column: Indice 0-based de la columna.

        Returns:
            Valor entero (los reales se truncan hacia cero).

        Raises:
            SqliteError: Si la celda es NULL o de tipo incompatible.
        """
        var idx = self._check_column(column)
        match self._table[].cells[self._index * self._table[].ncols + idx]:
            case .integer(v):
                return v
            case .real(v):
                return Int64(v)
            case .null():
                raise SqliteError(
                    ResultCode.mismatch,
                    "sqlite: column "
                    + String(idx)
                    + " is NULL (use opt_int64 or is_null)",
                )
            case .text(_):
                raise SqliteError(
                    ResultCode.mismatch,
                    "sqlite: column " + String(idx) + " is TEXT, not INTEGER",
                )
            case .blob(_):
                raise SqliteError(
                    ResultCode.mismatch,
                    "sqlite: column " + String(idx) + " is BLOB, not INTEGER",
                )

    def int64(self, column: StringSpan) raises SqliteError -> Int64:
        """Lee una celda como entero de 64 bits por nombre de columna.

        Args:
            column: Nombre de la columna.

        Returns:
            Valor entero.

        Raises:
            SqliteError: Si la columna no existe o la celda es incompatible.
        """
        return self.int64(self._resolve(column))

    def int32(self, column: Int) raises SqliteError -> Int32:
        """Lee una celda como entero de 32 bits.

        Args:
            column: Indice 0-based de la columna.

        Returns:
            Valor convertido a ``Int32``.

        Raises:
            SqliteError: Si la celda es NULL o de tipo incompatible.
        """
        return Int32(self.int64(column))

    def int32(self, column: StringSpan) raises SqliteError -> Int32:
        """Lee una celda como entero de 32 bits por nombre.

        Args:
            column: Nombre de la columna.

        Returns:
            Valor convertido a ``Int32``.

        Raises:
            SqliteError: Si la columna no existe o la celda es incompatible.
        """
        return Int32(self.int64(column))

    def float64(self, column: Int) raises SqliteError -> Float64:
        """Lee una celda como real de 64 bits.

        Args:
            column: Indice 0-based de la columna.

        Returns:
            Valor real (los enteros se convierten exactamente).

        Raises:
            SqliteError: Si la celda es NULL o de tipo incompatible.
        """
        var idx = self._check_column(column)
        match self._table[].cells[self._index * self._table[].ncols + idx]:
            case .real(v):
                return v
            case .integer(v):
                return Float64(v)
            case .null():
                raise SqliteError(
                    ResultCode.mismatch,
                    "sqlite: column "
                    + String(idx)
                    + " is NULL (use opt_float64 or is_null)",
                )
            case .text(_):
                raise SqliteError(
                    ResultCode.mismatch,
                    "sqlite: column " + String(idx) + " is TEXT, not REAL",
                )
            case .blob(_):
                raise SqliteError(
                    ResultCode.mismatch,
                    "sqlite: column " + String(idx) + " is BLOB, not REAL",
                )

    def float64(self, column: StringSpan) raises SqliteError -> Float64:
        """Lee una celda como real de 64 bits por nombre de columna.

        Args:
            column: Nombre de la columna.

        Returns:
            Valor real.

        Raises:
            SqliteError: Si la columna no existe o la celda es incompatible.
        """
        return self.float64(self._resolve(column))

    def float32(self, column: Int) raises SqliteError -> Float32:
        """Lee una celda como real de 32 bits.

        Args:
            column: Indice 0-based de la columna.

        Returns:
            Valor convertido a ``Float32``.

        Raises:
            SqliteError: Si la celda es NULL o de tipo incompatible.
        """
        return Float32(self.float64(column))

    def float32(self, column: StringSpan) raises SqliteError -> Float32:
        """Lee una celda como real de 32 bits por nombre.

        Args:
            column: Nombre de la columna.

        Returns:
            Valor convertido a ``Float32``.

        Raises:
            SqliteError: Si la columna no existe o la celda es incompatible.
        """
        return Float32(self.float64(column))

    def text(self, column: Int) raises SqliteError -> String:
        """Lee una celda como texto.

        Args:
            column: Indice 0-based de la columna.

        Returns:
            Copia del texto; enteros y reales se formatean en decimal.

        Raises:
            SqliteError: Si la celda es NULL o BLOB.
        """
        var idx = self._check_column(column)
        match self._table[].cells[self._index * self._table[].ncols + idx]:
            case .text(v):
                return String(v)
            case .integer(v):
                return String(v)
            case .real(v):
                return String(v)
            case .null():
                raise SqliteError(
                    ResultCode.mismatch,
                    "sqlite: column "
                    + String(idx)
                    + " is NULL (use opt_text or is_null)",
                )
            case .blob(_):
                raise SqliteError(
                    ResultCode.mismatch,
                    "sqlite: column " + String(idx) + " is BLOB, use blob()",
                )

    def text(self, column: StringSpan) raises SqliteError -> String:
        """Lee una celda como texto por nombre de columna.

        Args:
            column: Nombre de la columna.

        Returns:
            Copia del texto.

        Raises:
            SqliteError: Si la columna no existe o la celda es incompatible.
        """
        return self.text(self._resolve(column))

    def blob(self, column: Int) raises SqliteError -> List[UInt8]:
        """Lee una celda como bytes.

        Args:
            column: Indice 0-based de la columna.

        Returns:
            Copia de los bytes (un TEXT devuelve sus bytes UTF-8).

        Raises:
            SqliteError: Si la celda es NULL o numerica.
        """
        var idx = self._check_column(column)
        match self._table[].cells[self._index * self._table[].ncols + idx]:
            case .blob(v):
                return v.copy()
            case .text(v):
                return copy_span_to_list(v.as_bytes())
            case .null():
                raise SqliteError(
                    ResultCode.mismatch,
                    "sqlite: column " + String(idx) + " is NULL (use is_null)",
                )
            case .integer(_):
                raise SqliteError(
                    ResultCode.mismatch,
                    "sqlite: column " + String(idx) + " is INTEGER, not BLOB",
                )
            case .real(_):
                raise SqliteError(
                    ResultCode.mismatch,
                    "sqlite: column " + String(idx) + " is REAL, not BLOB",
                )

    def blob(self, column: StringSpan) raises SqliteError -> List[UInt8]:
        """Lee una celda como bytes por nombre de columna.

        Args:
            column: Nombre de la columna.

        Returns:
            Copia de los bytes.

        Raises:
            SqliteError: Si la columna no existe o la celda es incompatible.
        """
        return self.blob(self._resolve(column))

    def bool(self, column: Int) raises SqliteError -> Bool:
        """Lee una celda como booleano.

        Args:
            column: Indice 0-based de la columna.

        Returns:
            ``True`` si el entero no es cero o el real es distinto de 0.0.

        Raises:
            SqliteError: Si la celda es NULL, TEXT o BLOB.
        """
        var idx = self._check_column(column)
        match self._table[].cells[self._index * self._table[].ncols + idx]:
            case .integer(v):
                return v != 0
            case .real(v):
                return v != 0.0
            case .null():
                raise SqliteError(
                    ResultCode.mismatch,
                    "sqlite: column " + String(idx) + " is NULL",
                )
            case .text(_):
                raise SqliteError(
                    ResultCode.mismatch,
                    "sqlite: column " + String(idx) + " is TEXT, not BOOLEAN",
                )
            case .blob(_):
                raise SqliteError(
                    ResultCode.mismatch,
                    "sqlite: column " + String(idx) + " is BLOB, not BOOLEAN",
                )

    def bool(self, column: StringSpan) raises SqliteError -> Bool:
        """Lee una celda como booleano por nombre de columna.

        Args:
            column: Nombre de la columna.

        Returns:
            Valor booleano.

        Raises:
            SqliteError: Si la columna no existe o la celda es incompatible.
        """
        return self.bool(self._resolve(column))

    def opt_int64(self, column: Int) raises SqliteError -> Optional[Int64]:
        """Lee un entero de 64 bits, devolviendo ``None`` si la celda es NULL.

        Args:
            column: Indice 0-based de la columna.

        Returns:
            El entero o ``None``.

        Raises:
            SqliteError: Si la columna no existe o el tipo es incompatible.
        """
        if self.is_null(column):
            return None
        return self.int64(column)

    def opt_int64(
        self, column: StringSpan
    ) raises SqliteError -> Optional[Int64]:
        """Lee un entero de 64 bits por nombre, o ``None`` si es NULL.

        Args:
            column: Nombre de la columna.

        Returns:
            El entero o ``None``.

        Raises:
            SqliteError: Si la columna no existe o el tipo es incompatible.
        """
        return self.opt_int64(self._resolve(column))

    def opt_float64(self, column: Int) raises SqliteError -> Optional[Float64]:
        """Lee un real de 64 bits, devolviendo ``None`` si la celda es NULL.

        Args:
            column: Indice 0-based de la columna.

        Returns:
            El real o ``None``.

        Raises:
            SqliteError: Si la columna no existe o el tipo es incompatible.
        """
        if self.is_null(column):
            return None
        return self.float64(column)

    def opt_float64(
        self, column: StringSpan
    ) raises SqliteError -> Optional[Float64]:
        """Lee un real de 64 bits por nombre, o ``None`` si es NULL.

        Args:
            column: Nombre de la columna.

        Returns:
            El real o ``None``.

        Raises:
            SqliteError: Si la columna no existe o el tipo es incompatible.
        """
        return self.opt_float64(self._resolve(column))

    def opt_text(self, column: Int) raises SqliteError -> Optional[String]:
        """Lee texto, devolviendo ``None`` si la celda es NULL.

        Args:
            column: Indice 0-based de la columna.

        Returns:
            El texto o ``None``.

        Raises:
            SqliteError: Si la columna no existe o el tipo es incompatible.
        """
        if self.is_null(column):
            return None
        return self.text(column)

    def opt_text(
        self, column: StringSpan
    ) raises SqliteError -> Optional[String]:
        """Lee texto por nombre, devolviendo ``None`` si la celda es NULL.

        Args:
            column: Nombre de la columna.

        Returns:
            El texto o ``None``.

        Raises:
            SqliteError: Si la columna no existe o el tipo es incompatible.
        """
        return self.opt_text(self._resolve(column))

    def opt_blob(self, column: Int) raises SqliteError -> Optional[List[UInt8]]:
        """Lee bytes, devolviendo ``None`` si la celda es NULL.

        Args:
            column: Indice 0-based de la columna.

        Returns:
            Los bytes o ``None``.

        Raises:
            SqliteError: Si la columna no existe o el tipo es incompatible.
        """
        if self.is_null(column):
            return None
        return self.blob(column)

    def opt_blob(
        self, column: StringSpan
    ) raises SqliteError -> Optional[List[UInt8]]:
        """Lee bytes por nombre, devolviendo ``None`` si la celda es NULL.

        Args:
            column: Nombre de la columna.

        Returns:
            Los bytes o ``None``.

        Raises:
            SqliteError: Si la columna no existe o el tipo es incompatible.
        """
        return self.opt_blob(self._resolve(column))

    def __getitem__(self, column: Int) raises SqliteError -> Value:
        """Accede al ``Value`` crudo de una columna.

        Args:
            column: Indice 0-based de la columna.

        Returns:
            Copia del valor almacenado.

        Raises:
            SqliteError: Si el indice esta fuera de rango.
        """
        var idx = self._check_column(column)
        return (
            self._table[].cells[self._index * self._table[].ncols + idx].copy()
        )

    def __getitem__(self, column: StringSpan) raises SqliteError -> Value:
        """Accede al ``Value`` crudo de una columna por nombre.

        Args:
            column: Nombre de la columna.

        Returns:
            Copia del valor almacenado.

        Raises:
            SqliteError: Si la columna no existe.
        """
        return self[self._resolve(column)]

    def write_to(self, mut writer: Some[Writer]) -> None:
        """Escribe la fila como ``Row(col=valor, ...)``.

        Args:
            writer: Gestor de salida de texto destino.
        """
        writer.write("Row(")
        for i in range(self._table[].ncols):
            if i > 0:
                writer.write(", ")
            writer.write(self._table[].columns[].names[i], "=")
            match self._table[].cells[self._index * self._table[].ncols + i]:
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
        writer.write(")")


struct Result(Copyable, Movable, Sized, Writable):
    """Conjunto de filas producido por una sentencia SQLite.

    Materializa el resultado al ejecutar: ``Row`` y ``Result`` comparten una
    tabla inmutable, por lo que cualquiera de ellos puede sobrevivir a la
    conexion.
    """

    var _table: ArcPointer[_Table]

    def __init__(out self, var table: _Table):
        """Envuelve una tabla ya materializada.

        Args:
            table: Tabla inmutable con columnas y filas.
        """
        self._table = ArcPointer(table^)

    def row_count(self) -> Int:
        """Devuelve el numero de filas del resultado.

        Returns:
            Numero de filas.
        """
        return self._table[].row_count

    def column_count(self) -> Int:
        """Devuelve el numero de columnas del resultado.

        Returns:
            Numero de columnas.
        """
        return self._table[].ncols

    def column_name(self, index: Int) -> String:
        """Devuelve el nombre de una columna.

        Args:
            index: Indice 0-based de la columna.

        Returns:
            Nombre de la columna.
        """
        return self._table[].columns[].names[index]

    def column_index(self, name: StringSpan) -> Optional[Int]:
        """Busca una columna por nombre.

        Args:
            name: Nombre de la columna.

        Returns:
            Indice 0-based si existe, o ``None``.
        """
        for i in range(self._table[].ncols):
            if self._table[].columns[].names[i] == name:
                return i
        return None

    def rows_affected(self) -> Int64:
        """Devuelve las filas modificadas por la sentencia.

        Returns:
            Delta de ``sqlite3_total_changes64`` durante la ejecucion.
        """
        return self._table[].rows_affected

    def last_insert_rowid(self) -> Int64:
        """Devuelve el ultimo ``rowid`` insertado durante la ejecucion.

        Returns:
            Valor de ``sqlite3_last_insert_rowid``.
        """
        return self._table[].last_insert_rowid

    def is_empty(self) -> Bool:
        """Indica si el resultado no tiene filas.

        Returns:
            ``True`` si ``row_count() == 0``.
        """
        return self._table[].row_count == 0

    def row(self, index: Int) raises SqliteError -> Row:
        """Devuelve una fila por indice.

        Args:
            index: Indice 0-based de la fila.

        Returns:
            Vista inmutable de la fila.

        Raises:
            SqliteError: Si el indice esta fuera de rango.
        """
        if index < 0 or index >= self._table[].row_count:
            raise SqliteError(
                ResultCode.misuse,
                "sqlite: row index "
                + String(index)
                + " out of range (0.."
                + String(self._table[].row_count - 1)
                + ")",
            )
        return Row(self._table, index)

    def __getitem__(self, index: Int) raises SqliteError -> Row:
        """Accede a una fila por indice.

        Args:
            index: Indice 0-based de la fila.

        Returns:
            Vista inmutable de la fila.

        Raises:
            SqliteError: Si el indice esta fuera de rango.
        """
        return self.row(index)

    def __len__(self) -> Int:
        """Devuelve el numero de filas.

        Returns:
            Numero de filas del resultado.
        """
        return self._table[].row_count

    def __iter__(self) -> ResultIterator:
        """Devuelve un iterador sobre las filas del resultado.

        Returns:
            Iterador de ``Row``.
        """
        return ResultIterator(self)

    def write_to(self, mut writer: Some[Writer]) -> None:
        """Escribe un resumen del resultado.

        Args:
            writer: Gestor de salida de texto destino.
        """
        writer.write(
            "Result(rows=",
            self._table[].row_count,
            ", columns=",
            self._table[].ncols,
            ")",
        )


struct ResultIterator(Iterator):
    """Iterador de ``Result`` para bucles ``for``."""

    comptime Element = Row

    var _result: Result
    var _index: Int

    def __init__(out self, result: Result):
        """Crea un iterador sobre un resultado.

        Args:
            result: Resultado a recorrer.
        """
        self._result = result.copy()
        self._index = 0

    def __next__(mut self) raises StopIteration -> Row:
        """Devuelve la siguiente fila o lanza ``StopIteration``.

        Returns:
            La siguiente ``Row``.

        Raises:
            StopIteration: Al agotar las filas.
        """
        if self._index >= self._result.row_count():
            raise StopIteration()
        var row = Row(self._result._table, self._index)
        self._index += 1
        return row^
