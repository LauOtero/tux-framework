"""Sentencias preparadas de SQLite: vinculacion, ejecucion y resultados."""

from std.ffi import c_int
from std.memory import ArcPointer

from ..core.ffi import (
    StmtHandle,
    _prepare as _ffi_prepare,
    _bind_parameter_count,
    _bind_int64,
    _bind_double,
    _bind_null,
    _bind_text,
    _bind_blob,
    _clear_bindings,
    _column_count,
    _column_name,
    _column_type,
    _column_int64,
    _column_double,
    _column_text,
    _column_blob,
    _finalize,
    _last_insert_rowid,
    _reset,
    _step,
    _total_changes,
)
from ..core.database import _Database
from ..types.codes import ResultCode, StorageClass
from ..types.value import Value
from ..types.errors import SqliteError
from .params import Params
from .result import Result, _Header, _Table


@inline(.always)
def _bind_value(stmt: StmtHandle, index: c_int, value: Value) -> c_int:
    """Enlaza un ``Value`` en un parametro posicional de la sentencia.

    Args:
        stmt: Handle de la sentencia preparada.
        index: Indice 1-based del parametro.
        value: Valor a enlazar.

    Returns:
        Codigo de resultado de SQLite.
    """
    match value:
        case .null():
            return _bind_null(stmt, index)
        case .integer(v):
            return _bind_int64(stmt, index, v)
        case .real(v):
            return _bind_double(stmt, index, v)
        case .text(v):
            return _bind_text(stmt, index, StringSpan(v))
        case .blob(v):
            var span = Span(unsafe_ptr=v.unsafe_ptr(), length=len(v))
            return _bind_blob(stmt, index, span)


@inline(.always)
def _read_column(stmt: StmtHandle, index: c_int) -> Value:
    """Lee la columna actual como ``Value`` segun su clase de almacenamiento.

    Args:
        stmt: Handle de la sentencia preparada.
        index: Indice 0-based de la columna.

    Returns:
        Valor tipado de la celda (``null`` si es NULL).
    """
    var kind = _column_type(stmt, index)
    if StorageClass.is_integer(kind):
        return Value.integer(_column_int64(stmt, index))
    if StorageClass.is_float(kind):
        return Value.real(_column_double(stmt, index))
    if StorageClass.is_text(kind):
        return Value.text(_column_text(stmt, index))
    if StorageClass.is_blob(kind):
        return Value.blob(_column_blob(stmt, index))
    return Value.null()


struct Statement(Movable):
    """Sentencia preparada sobre una conexion SQLite.

    Comparte la propiedad de la base con ``Connection`` mediante
    ``ArcPointer[_Database]``: la sentencia puede sobrevivir al valor
    ``Connection`` del que salio. Al destruirse se finaliza con
    ``sqlite3_finalize``.
    """

    var _db: ArcPointer[_Database]
    var _stmt: StmtHandle
    var _sql: String
    var _finalized: Bool
    var _ncols: Int
    var _param_count: Int
    var _header: Optional[ArcPointer[_Header]]

    def __init__(
        out self, db: ArcPointer[_Database], stmt: StmtHandle, var sql: String
    ):
        """Envuelve una sentencia ya preparada.

        Args:
            db: Estado compartido de la base.
            stmt: Handle de ``sqlite3_stmt``.
            sql: Texto SQL original, para mensajes de error.
        """
        self._db = db.copy()
        self._stmt = stmt
        self._sql = sql^
        self._finalized = False
        self._ncols = Int(_column_count(stmt))
        self._param_count = Int(_bind_parameter_count(stmt))
        self._header = None

    def __deinit__(deinit self) -> None:
        """Finaliza la sentencia si no se hizo antes."""
        if not self._finalized:
            _ = _finalize(self._stmt)

    def _ensure(self) raises SqliteError:
        """Comprueba que la conexion y la sentencia sigan utilizables.

        Raises:
            SqliteError: Con ``SQLITE_MISUSE`` si la base o la sentencia se
                cerraron.
        """
        self._db[].ensure_open()
        if self._finalized:
            raise SqliteError(
                ResultCode.misuse, "sqlite: statement is finalized"
            )

    def _fail(self, rc: c_int) -> SqliteError:
        """Construye y registra un error a partir del codigo ``rc``.

        Args:
            rc: Codigo devuelto por la ultima llamada a libsqlite3.

        Returns:
            Error listo para lanzar.
        """
        var err = self._db[].error(self._sql, rc)
        self._db[].record(err.copy())
        return err^

    def param_count(self) raises SqliteError -> Int:
        """Devuelve el numero de parametros posicionales de la sentencia.

        Returns:
            Numero de parametros esperados.

        Raises:
            SqliteError: Si la conexion o la sentencia se cerraron.
        """
        self._ensure()
        return self._param_count

    def column_count(self) raises SqliteError -> Int:
        """Devuelve el numero de columnas del resultado.

        Returns:
            Numero de columnas que devolvera la sentencia.

        Raises:
            SqliteError: Si la conexion o la sentencia se cerraron.
        """
        self._ensure()
        return self._ncols

    def column_name(self, index: Int) raises SqliteError -> String:
        """Devuelve el nombre de una columna del resultado.

        Args:
            index: Indice 0-based de la columna.

        Returns:
            Nombre de la columna.

        Raises:
            SqliteError: Si la sentencia se cerro o el indice esta fuera de
                rango.
        """
        self._ensure()
        var count = self._ncols
        if index < 0 or index >= count:
            raise SqliteError(
                ResultCode.misuse,
                "sqlite: column index "
                + String(index)
                + " out of range (0.."
                + String(count - 1)
                + ")",
            )
        return _column_name(self._stmt, c_int(index))

    def finalize(mut self) -> None:
        """Finaliza la sentencia de forma explicita e idempotente."""
        if not self._finalized:
            _ = _finalize(self._stmt)
            self._finalized = True

    def reset(mut self) raises SqliteError:
        """Reinicia la sentencia conservando los parametros enlazados.

        Raises:
            SqliteError: Si la conexion o la sentencia se cerraron.
        """
        self._ensure()
        var rc = _reset(self._stmt)
        if rc != ResultCode.ok.to_int():
            raise self._fail(rc)

    def clear_bindings(mut self) raises SqliteError:
        """Desenlaza todos los parametros de la sentencia.

        Raises:
            SqliteError: Si la conexion o la sentencia se cerraron.
        """
        self._ensure()
        var rc = _clear_bindings(self._stmt)
        if rc != ResultCode.ok.to_int():
            raise self._fail(rc)

    def _bind(mut self, params: Params) raises SqliteError:
        """Valida y enlaza los parametros de una ejecucion.

        Args:
            params: Valores posicionales a enlazar.

        Raises:
            SqliteError: Si el numero de parametros no coincide o SQLite
                rechaza algun valor.
        """
        var expected = self._param_count
        var got = len(params)
        if got != expected:
            var err = SqliteError(
                ResultCode.range,
                "sqlite: statement expects "
                + String(expected)
                + " parameter(s), got "
                + String(got),
                sql=self._sql.copy(),
            )
            self._db[].record(err.copy())
            raise err^
        for i in range(expected):
            var rc = _bind_value(self._stmt, c_int(i + 1), params._values[i])
            if rc != ResultCode.ok.to_int():
                raise self._fail(rc)

    def execute(mut self) raises SqliteError -> Result:
        """Ejecuta la sentencia sin parametros.

        Returns:
            Resultado con las filas (si es SELECT) o el conteo de cambios.

        Raises:
            SqliteError: Si la sentencia espera parametros o falla en SQLite.
        """
        return self._run(Params())

    def execute(mut self, params: Params) raises SqliteError -> Result:
        """Ejecuta la sentencia con parametros posicionales.

        Args:
            params: Valores a enlazar en orden.

        Returns:
            Resultado con las filas (si es SELECT) o el conteo de cambios.

        Raises:
            SqliteError: Si los parametros no coinciden o falla en SQLite.
        """
        return self._run(params)

    def query(mut self) raises SqliteError -> Result:
        """Alias de ``execute()`` sin parametros.

        Returns:
            Resultado de la consulta.

        Raises:
            SqliteError: Si la sentencia espera parametros o falla en SQLite.
        """
        return self._run(Params())

    def query(mut self, params: Params) raises SqliteError -> Result:
        """Alias de ``execute(params)`` para consultas.

        Args:
            params: Valores a enlazar en orden.

        Returns:
            Resultado de la consulta.

        Raises:
            SqliteError: Si los parametros no coinciden o falla en SQLite.
        """
        return self._run(params)

    def _header_or_load(mut self) -> ArcPointer[_Header]:
        """Devuelve la cabecera de columnas, cargandola una sola vez.

        Returns:
            ``ArcPointer`` compartido con los nombres de columna.
        """
        if case .some(header) = self._header:
            return header
        var names = List[String]()
        names.reserve(self._ncols)
        for i in range(self._ncols):
            names.append(_column_name(self._stmt, c_int(i)))
        var header = ArcPointer(_Header(names^))
        self._header = Optional(header)
        return header

    def _run(mut self, params: Params) raises SqliteError -> Result:
        """Ejecuta la sentencia y materializa su resultado en ``_Table``.

        Args:
            params: Valores posicionales a enlazar.

        Returns:
            Resultado materializado.

        Raises:
            SqliteError: Si la vinculacion o el avance fallan.
        """
        self._ensure()
        # La sentencia queda reiniciada al terminar cada ``_run`` (tanto en
        # éxito como en error), por lo que no hace falta un reset previo.
        self._bind(params)

        var header = self._header_or_load()
        var cells = List[Value]()
        var row_count = 0
        var before = _total_changes(self._db[].handle)
        var rc = _step(self._stmt)
        while ResultCode.is_row_value(rc):
            for i in range(self._ncols):
                cells.append(_read_column(self._stmt, c_int(i)))
            row_count += 1
            rc = _step(self._stmt)

        if not ResultCode.is_done_value(rc):
            var err = self._fail(rc)
            _ = _reset(self._stmt)
            raise err^

        var after = _total_changes(self._db[].handle)
        var table = _Table(
            header,
            self._ncols,
            cells^,
            row_count,
            after - before,
            _last_insert_rowid(self._db[].handle),
        )
        _ = _reset(self._stmt)
        return Result(table^)


def _prepare_statement(
    db: ArcPointer[_Database], sql: StringSpan
) raises SqliteError -> Statement:
    """Prepara la primera sentencia de ``sql`` y devuelve un ``Statement``.

    Args:
        db: Estado compartido de la conexion.
        sql: Texto SQL a preparar.

    Returns:
        Sentencia preparada lista para ejecutarse.

    Raises:
        SqliteError: Si la conexion esta cerrada, ``sql`` esta vacia o
            ``sqlite3_prepare_v2`` falla.
    """
    db[].ensure_open()
    var (rc, maybe_stmt) = _ffi_prepare(db[].handle, sql)
    if rc != ResultCode.ok.to_int():
        if case .some(stmt) = maybe_stmt:
            _ = _finalize(stmt)
        var err = db[].error(sql, rc)
        db[].record(err.copy())
        raise err^
    guard case .some(stmt) = maybe_stmt else:
        var err = SqliteError(
            ResultCode.error, "sqlite: empty SQL statement", sql=String(sql)
        )
        db[].record(err.copy())
        raise err^
    return Statement(db, stmt, String(sql))


def _execute_sql(
    db: ArcPointer[_Database], sql: StringSpan, params: Params
) raises SqliteError -> Result:
    """Prepara y ejecuta una sentencia con parametros.

    Args:
        db: Estado compartido de la conexion.
        sql: Texto SQL a ejecutar.
        params: Valores posicionales a enlazar.

    Returns:
        Resultado materializado de la sentencia.

    Raises:
        SqliteError: Si la preparacion, vinculacion o ejecucion fallan.
    """
    var stmt = _prepare_statement(db, sql)
    return stmt.execute(params)


def _execute_sql_no_params(
    db: ArcPointer[_Database], sql: StringSpan
) raises SqliteError -> Result:
    """Prepara y ejecuta una sentencia sin parametros.

    Args:
        db: Estado compartido de la conexion.
        sql: Texto SQL a ejecutar.

    Returns:
        Resultado materializado de la sentencia.

    Raises:
        SqliteError: Si la preparacion o ejecucion fallan.
    """
    var stmt = _prepare_statement(db, sql)
    return stmt.execute()
