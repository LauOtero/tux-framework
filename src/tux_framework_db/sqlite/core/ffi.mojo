"""Capa FFI dinámica sobre ``libsqlite3`` (carga con ``dlopen``).

Unifica SQLite con PostgreSQL y MariaDB: la biblioteca se localiza y carga una
sola vez por proceso mediante ``tux_framework.sys.dynlib`` y los símbolos C se
resuelven por tabla de funciones (``SqliteFFI``). No requiere enlazado
adicional y permite ejecutar con ``mojo run`` y compilar como binario con las
mismas banderas.

Si la biblioteca no está disponible, las operaciones devuelven códigos de
error SQLite (``SQLITE_CANTOPEN``) y ``_errstr`` informa del fallo de carga;
nunca se aborta el proceso.
"""

from std.ffi import CStringSpan, RTLD, OwnedDLHandle, _Global, c_char, c_int
from std.memory import MutOpaquePointer, Pointer
from std.origin import (
    ImmUnsafeUntrackedOrigin,
    MutUnsafeUntrackedOrigin,
    MutUntrackedOrigin,
)
from std.sys import CompilationTarget

from contracts.errors import HalError, HalErrorKind
from tux_framework.sys.dynlib import open_library, resolve_symbol

from .bytes import copy_bytes_to_list

comptime DbHandle = MutOpaquePointer[MutUnsafeUntrackedOrigin]
"""Puntero opaco a una base de datos ``sqlite3``."""

comptime StmtHandle = MutOpaquePointer[MutUnsafeUntrackedOrigin]
"""Puntero opaco a una sentencia preparada ``sqlite3_stmt``."""

comptime NullableDb = Optional[DbHandle]
"""Puntero a base de datos que puede ser nulo (``sqlite3*`` NULL)."""

comptime NullableStmt = Optional[StmtHandle]
"""Puntero a sentencia que puede ser nulo (``sqlite3_stmt*`` NULL)."""

comptime CharPtr = Pointer[c_char, ImmUnsafeUntrackedOrigin]
"""Puntero a cadena C de solo lectura devuelto por libsqlite3."""

comptime BytePtr = Pointer[UInt8, ImmUnsafeUntrackedOrigin]
"""Puntero a bytes de solo lectura devuelto por libsqlite3."""

comptime _SQLITE_ERROR: Int32 = 1
"""Código genérico ``SQLITE_ERROR`` para fallos de capa FFI."""

comptime _SQLITE_CANTOPEN: Int32 = 14
"""Código ``SQLITE_CANTOPEN`` cuando no se puede cargar ``libsqlite3``."""


def _sqlite_library_file() -> String:
    """Soname de ``libsqlite3`` en la plataforma actual.

    Returns:
        ``libsqlite3.dylib`` en macOS, ``libsqlite3.so.0`` en Linux.
    """
    comptime if CompilationTarget.is_macos():
        return String("libsqlite3.dylib")
    else:
        return String("libsqlite3.so.0")


def _addr_to_cstr(addr: Int) -> String:
    """Copia una cadena C a partir de su dirección (0 -> vacío)."""
    if addr == 0:
        return String()
    var p = Pointer[c_char, ImmUnsafeUntrackedOrigin](
        unsafe_from_address=addr
    )
    return String(CStringSpan(unsafe_from_ptr=p))


struct SqliteFFI(Movable):
    """Tabla de funciones de ``libsqlite3`` cargada en tiempo de ejecución."""

    var _lib: OwnedDLHandle

    var _fn_open_v2: def(
        Int, Pointer[NullableDb, MutUntrackedOrigin], Int32, Int
    ) thin abi("C") -> Int32
    var _fn_close_v2: def(Int) thin abi("C") -> Int32
    var _fn_errmsg: def(Int) thin abi("C") -> Int
    var _fn_errstr: def(Int32) thin abi("C") -> Int
    var _fn_extended_errcode: def(Int) thin abi("C") -> Int32
    var _fn_libversion: def() thin abi("C") -> Int
    var _fn_libversion_number: def() thin abi("C") -> Int32
    var _fn_busy_timeout: def(Int, Int32) thin abi("C") -> Int32
    var _fn_extended_result_codes: def(Int, Int32) thin abi("C") -> Int32
    var _fn_get_autocommit: def(Int) thin abi("C") -> Int32
    var _fn_total_changes64: def(Int) thin abi("C") -> Int64
    var _fn_last_insert_rowid: def(Int) thin abi("C") -> Int64
    var _fn_interrupt: def(Int) thin abi("C") -> None
    var _fn_exec: def(Int, Int, Int, Int, Int) thin abi("C") -> Int32
    var _fn_prepare_v2: def(
        Int,
        Int,
        Int32,
        Pointer[NullableStmt, MutUntrackedOrigin],
        Int,
    ) thin abi("C") -> Int32
    var _fn_finalize: def(Int) thin abi("C") -> Int32
    var _fn_reset: def(Int) thin abi("C") -> Int32
    var _fn_clear_bindings: def(Int) thin abi("C") -> Int32
    var _fn_step: def(Int) thin abi("C") -> Int32
    var _fn_bind_parameter_count: def(Int) thin abi("C") -> Int32
    var _fn_bind_int64: def(Int, Int32, Int64) thin abi("C") -> Int32
    var _fn_bind_double: def(Int, Int32, Float64) thin abi("C") -> Int32
    var _fn_bind_null: def(Int, Int32) thin abi("C") -> Int32
    var _fn_bind_text: def(Int, Int32, Int, Int32, Int) thin abi("C") -> Int32
    var _fn_bind_blob: def(Int, Int32, Int, Int32, Int) thin abi("C") -> Int32
    var _fn_column_count: def(Int) thin abi("C") -> Int32
    var _fn_column_name: def(Int, Int32) thin abi("C") -> Int
    var _fn_column_type: def(Int, Int32) thin abi("C") -> Int32
    var _fn_column_int64: def(Int, Int32) thin abi("C") -> Int64
    var _fn_column_double: def(Int, Int32) thin abi("C") -> Float64
    var _fn_column_bytes: def(Int, Int32) thin abi("C") -> Int32
    var _fn_column_text: def(Int, Int32) thin abi("C") -> Int
    var _fn_column_blob: def(Int, Int32) thin abi("C") -> Int

    def __init__(out self, lib_path: String = "") raises HalError:
        """Carga ``libsqlite3`` y resuelve los 33 símbolos usados."""
        comptime FLAGS = RTLD.NOW | RTLD.GLOBAL | RTLD.NODELETE
        if lib_path.byte_length() > 0:
            try:
                self._lib = OwnedDLHandle(lib_path, FLAGS)
            except e:
                raise HalError(
                    kind=HalErrorKind.not_found,
                    detail="sqlite: no se pudo cargar '"
                    + lib_path
                    + "': "
                    + String(e),
                    device=-1,
                )
        else:
            self._lib = open_library("sqlite", _sqlite_library_file(), FLAGS)

        self._fn_open_v2 = resolve_symbol[
            def(
                Int, Pointer[NullableDb, MutUntrackedOrigin], Int32, Int
            ) thin abi("C") -> Int32
        ](self._lib, "sqlite3_open_v2", "sqlite")
        self._fn_close_v2 = resolve_symbol[
            def(Int) thin abi("C") -> Int32
        ](self._lib, "sqlite3_close_v2", "sqlite")
        self._fn_errmsg = resolve_symbol[
            def(Int) thin abi("C") -> Int
        ](self._lib, "sqlite3_errmsg", "sqlite")
        self._fn_errstr = resolve_symbol[
            def(Int32) thin abi("C") -> Int
        ](self._lib, "sqlite3_errstr", "sqlite")
        self._fn_extended_errcode = resolve_symbol[
            def(Int) thin abi("C") -> Int32
        ](self._lib, "sqlite3_extended_errcode", "sqlite")
        self._fn_libversion = resolve_symbol[
            def() thin abi("C") -> Int
        ](self._lib, "sqlite3_libversion", "sqlite")
        self._fn_libversion_number = resolve_symbol[
            def() thin abi("C") -> Int32
        ](self._lib, "sqlite3_libversion_number", "sqlite")
        self._fn_busy_timeout = resolve_symbol[
            def(Int, Int32) thin abi("C") -> Int32
        ](self._lib, "sqlite3_busy_timeout", "sqlite")
        self._fn_extended_result_codes = resolve_symbol[
            def(Int, Int32) thin abi("C") -> Int32
        ](self._lib, "sqlite3_extended_result_codes", "sqlite")
        self._fn_get_autocommit = resolve_symbol[
            def(Int) thin abi("C") -> Int32
        ](self._lib, "sqlite3_get_autocommit", "sqlite")
        self._fn_total_changes64 = resolve_symbol[
            def(Int) thin abi("C") -> Int64
        ](self._lib, "sqlite3_total_changes64", "sqlite")
        self._fn_last_insert_rowid = resolve_symbol[
            def(Int) thin abi("C") -> Int64
        ](self._lib, "sqlite3_last_insert_rowid", "sqlite")
        self._fn_interrupt = resolve_symbol[
            def(Int) thin abi("C") -> None
        ](self._lib, "sqlite3_interrupt", "sqlite")
        self._fn_exec = resolve_symbol[
            def(Int, Int, Int, Int, Int) thin abi("C") -> Int32
        ](self._lib, "sqlite3_exec", "sqlite")
        self._fn_prepare_v2 = resolve_symbol[
            def(
                Int,
                Int,
                Int32,
                Pointer[NullableStmt, MutUntrackedOrigin],
                Int,
            ) thin abi("C") -> Int32
        ](self._lib, "sqlite3_prepare_v2", "sqlite")
        self._fn_finalize = resolve_symbol[
            def(Int) thin abi("C") -> Int32
        ](self._lib, "sqlite3_finalize", "sqlite")
        self._fn_reset = resolve_symbol[
            def(Int) thin abi("C") -> Int32
        ](self._lib, "sqlite3_reset", "sqlite")
        self._fn_clear_bindings = resolve_symbol[
            def(Int) thin abi("C") -> Int32
        ](self._lib, "sqlite3_clear_bindings", "sqlite")
        self._fn_step = resolve_symbol[
            def(Int) thin abi("C") -> Int32
        ](self._lib, "sqlite3_step", "sqlite")
        self._fn_bind_parameter_count = resolve_symbol[
            def(Int) thin abi("C") -> Int32
        ](self._lib, "sqlite3_bind_parameter_count", "sqlite")
        self._fn_bind_int64 = resolve_symbol[
            def(Int, Int32, Int64) thin abi("C") -> Int32
        ](self._lib, "sqlite3_bind_int64", "sqlite")
        self._fn_bind_double = resolve_symbol[
            def(Int, Int32, Float64) thin abi("C") -> Int32
        ](self._lib, "sqlite3_bind_double", "sqlite")
        self._fn_bind_null = resolve_symbol[
            def(Int, Int32) thin abi("C") -> Int32
        ](self._lib, "sqlite3_bind_null", "sqlite")
        self._fn_bind_text = resolve_symbol[
            def(Int, Int32, Int, Int32, Int) thin abi("C") -> Int32
        ](self._lib, "sqlite3_bind_text", "sqlite")
        self._fn_bind_blob = resolve_symbol[
            def(Int, Int32, Int, Int32, Int) thin abi("C") -> Int32
        ](self._lib, "sqlite3_bind_blob", "sqlite")
        self._fn_column_count = resolve_symbol[
            def(Int) thin abi("C") -> Int32
        ](self._lib, "sqlite3_column_count", "sqlite")
        self._fn_column_name = resolve_symbol[
            def(Int, Int32) thin abi("C") -> Int
        ](self._lib, "sqlite3_column_name", "sqlite")
        self._fn_column_type = resolve_symbol[
            def(Int, Int32) thin abi("C") -> Int32
        ](self._lib, "sqlite3_column_type", "sqlite")
        self._fn_column_int64 = resolve_symbol[
            def(Int, Int32) thin abi("C") -> Int64
        ](self._lib, "sqlite3_column_int64", "sqlite")
        self._fn_column_double = resolve_symbol[
            def(Int, Int32) thin abi("C") -> Float64
        ](self._lib, "sqlite3_column_double", "sqlite")
        self._fn_column_bytes = resolve_symbol[
            def(Int, Int32) thin abi("C") -> Int32
        ](self._lib, "sqlite3_column_bytes", "sqlite")
        self._fn_column_text = resolve_symbol[
            def(Int, Int32) thin abi("C") -> Int
        ](self._lib, "sqlite3_column_text", "sqlite")
        self._fn_column_blob = resolve_symbol[
            def(Int, Int32) thin abi("C") -> Int
        ](self._lib, "sqlite3_column_blob", "sqlite")


struct _Loaded(Movable):
    """Resultado de la carga perezosa de la biblioteca."""

    var ffi: Optional[SqliteFFI]
    var error: String

    def __init__(out self):
        try:
            self.ffi = SqliteFFI()
            self.error = String("")
        except e:
            self.ffi = None
            self.error = String(e)


def _open_ffi() -> _Loaded:
    return _Loaded()


comptime _FFI = _Global["tux_framework_sqlite_libsqlite3", _open_ffi]


def _ffi_ptr() -> Optional[Pointer[SqliteFFI, ImmUnsafeUntrackedOrigin]]:
    """Puntero a la tabla FFI si la carga tuvo éxito; ``None`` si falló."""
    try:
        ref loaded = _FFI.get_or_create_ptr()[]
        if loaded.ffi:
            return Optional(Pointer(to=loaded.ffi.unsafe_value()))
    except:
        pass
    return None


def sqlite_available() -> Bool:
    """Indica si ``libsqlite3`` está cargada en este proceso."""
    try:
        ref loaded = _FFI.get_or_create_ptr()[]
        if loaded.ffi:
            return True
    except:
        pass
    return False


def sqlite_load_error() -> String:
    """Mensaje de error de carga de ``libsqlite3`` (vacío si cargó)."""
    try:
        ref loaded = _FFI.get_or_create_ptr()[]
        if not loaded.ffi:
            return loaded.error.copy()
    except e:
        return String(e)
    return String("")


@inline(.always)
def _transient() -> Int:
    """Devuelve ``SQLITE_TRANSIENT`` (-1) para que SQLite copie los bytes."""
    return Int(-1)


def _open_v2(path: CStringSpan, flags: c_int) -> Tuple[c_int, NullableDb]:
    """Abre una base mediante ``sqlite3_open_v2``.

    El parámetro de salida vive en memoria heap (``List`` de un elem) para que
    el optimizador de Mojo 1.3 no asuma que la llamada FFI indirecta no escribe
    en un alloca local; apertura es fría (una vez por conexión).
    """
    var slot = List[NullableDb](length=1, fill=None)
    var p = _ffi_ptr()
    if not p:
        return (c_int(_SQLITE_CANTOPEN), None)
    var rc = p.value()[]._fn_open_v2(
        Int(path.ptr()),
        slot.unsafe_ptr().unsafe_origin_cast[MutUntrackedOrigin](),
        Int32(flags),
        0,
    )
    return (c_int(rc), slot[0])


def _close_v2(db: DbHandle) -> c_int:
    """Cierra una base con ``sqlite3_close_v2``."""
    var p = _ffi_ptr()
    if not p:
        return c_int(_SQLITE_ERROR)
    return c_int(p.value()[]._fn_close_v2(Int(db)))


def _errmsg(db: DbHandle) -> String:
    """Lee ``sqlite3_errmsg`` como ``String``."""
    var p = _ffi_ptr()
    if not p:
        return sqlite_load_error()
    return _addr_to_cstr(p.value()[]._fn_errmsg(Int(db)))


def _errstr(rc: c_int) -> String:
    """Lee ``sqlite3_errstr`` para un código de resultado."""
    var p = _ffi_ptr()
    if not p:
        var msg = sqlite_load_error()
        return msg if msg.byte_length() > 0 else String("sqlite library unavailable")
    return _addr_to_cstr(p.value()[]._fn_errstr(Int32(rc)))


def _extended_errcode(db: DbHandle) -> c_int:
    """Devuelve el código de error extendido de la conexión."""
    var p = _ffi_ptr()
    if not p:
        return c_int(_SQLITE_ERROR)
    return c_int(p.value()[]._fn_extended_errcode(Int(db)))


def _libversion() -> String:
    """Devuelve la versión cargada de SQLite (p. ej. ``"3.55.0"``)."""
    var p = _ffi_ptr()
    if not p:
        return String()
    return _addr_to_cstr(p.value()[]._fn_libversion())


def _libversion_number() -> c_int:
    """Devuelve la versión cargada de SQLite como entero."""
    var p = _ffi_ptr()
    if not p:
        return c_int(0)
    return c_int(p.value()[]._fn_libversion_number())


def _busy_timeout(db: DbHandle, ms: c_int) -> c_int:
    """Configura ``sqlite3_busy_timeout``."""
    var p = _ffi_ptr()
    if not p:
        return c_int(_SQLITE_ERROR)
    return c_int(p.value()[]._fn_busy_timeout(Int(db), Int32(ms)))


def _extended_result_codes(db: DbHandle, enabled: c_int) -> c_int:
    """Habilita o deshabilita los códigos de resultado extendidos."""
    var p = _ffi_ptr()
    if not p:
        return c_int(_SQLITE_ERROR)
    return c_int(
        p.value()[]._fn_extended_result_codes(Int(db), Int32(enabled))
    )


@inline(.always)
def _is_autocommit(db: DbHandle) -> Bool:
    """Consulta ``sqlite3_get_autocommit`` como booleano."""
    var p = _ffi_ptr()
    if not p:
        return False
    return p.value()[]._fn_get_autocommit(Int(db)) != 0


@inline(.always)
def _total_changes(db: DbHandle) -> Int64:
    """Devuelve el contador acumulado de filas modificadas (64 bits)."""
    var p = _ffi_ptr()
    if not p:
        return 0
    return p.value()[]._fn_total_changes64(Int(db))


@inline(.always)
def _last_insert_rowid(db: DbHandle) -> Int64:
    """Devuelve el último ``rowid`` insertado."""
    var p = _ffi_ptr()
    if not p:
        return 0
    return p.value()[]._fn_last_insert_rowid(Int(db))


def _interrupt(db: DbHandle) -> None:
    """Interrumpe la operación en curso mediante ``sqlite3_interrupt``."""
    var p = _ffi_ptr()
    if p:
        p.value()[]._fn_interrupt(Int(db))


def _exec(db: DbHandle, sql: CStringSpan) -> c_int:
    """Ejecuta un script SQL con ``sqlite3_exec`` (sin callback)."""
    var p = _ffi_ptr()
    if not p:
        return c_int(_SQLITE_CANTOPEN)
    return c_int(p.value()[]._fn_exec(Int(db), Int(sql.ptr()), 0, 0, 0))


def _prepare(db: DbHandle, sql: StringSpan) -> Tuple[c_int, NullableStmt]:
    """Prepara la primera sentencia de ``sql`` con ``sqlite3_prepare_v2``.

    El parámetro de salida se guarda en heap por la misma razón que en
    ``_open_v2``; las sentencias se cachean por conexión.
    """
    var slot = List[NullableStmt](length=1, fill=None)
    var p = _ffi_ptr()
    if not p:
        return (c_int(_SQLITE_CANTOPEN), None)
    var rc = p.value()[]._fn_prepare_v2(
        Int(db),
        Int(sql.unsafe_ptr()),
        Int32(sql.byte_length()),
        slot.unsafe_ptr().unsafe_origin_cast[MutUntrackedOrigin](),
        0,
    )
    return (c_int(rc), slot[0])


def _finalize(stmt: StmtHandle) -> c_int:
    """Libera una sentencia con ``sqlite3_finalize``."""
    var p = _ffi_ptr()
    if not p:
        return c_int(_SQLITE_ERROR)
    return c_int(p.value()[]._fn_finalize(Int(stmt)))


@inline(.always)
def _reset(stmt: StmtHandle) -> c_int:
    """Reinicia una sentencia con ``sqlite3_reset``."""
    var p = _ffi_ptr()
    if not p:
        return c_int(_SQLITE_ERROR)
    return c_int(p.value()[]._fn_reset(Int(stmt)))


def _clear_bindings(stmt: StmtHandle) -> c_int:
    """Limpia los parámetros enlazados con ``sqlite3_clear_bindings``."""
    var p = _ffi_ptr()
    if not p:
        return c_int(_SQLITE_ERROR)
    return c_int(p.value()[]._fn_clear_bindings(Int(stmt)))


@inline(.always)
def _step(stmt: StmtHandle) -> c_int:
    """Avanza una sentencia con ``sqlite3_step``."""
    var p = _ffi_ptr()
    if not p:
        return c_int(_SQLITE_ERROR)
    return c_int(p.value()[]._fn_step(Int(stmt)))


@inline(.always)
def _bind_parameter_count(stmt: StmtHandle) -> c_int:
    """Devuelve el número de parámetros posicionales de la sentencia."""
    var p = _ffi_ptr()
    if not p:
        return c_int(0)
    return c_int(p.value()[]._fn_bind_parameter_count(Int(stmt)))


@inline(.always)
def _bind_int64(stmt: StmtHandle, index: c_int, value: Int64) -> c_int:
    """Enlaza un entero de 64 bits con ``sqlite3_bind_int64``."""
    var p = _ffi_ptr()
    if not p:
        return c_int(_SQLITE_ERROR)
    return c_int(
        p.value()[]._fn_bind_int64(Int(stmt), Int32(index), value)
    )


@inline(.always)
def _bind_double(stmt: StmtHandle, index: c_int, value: Float64) -> c_int:
    """Enlaza un real de 64 bits con ``sqlite3_bind_double``."""
    var p = _ffi_ptr()
    if not p:
        return c_int(_SQLITE_ERROR)
    return c_int(
        p.value()[]._fn_bind_double(Int(stmt), Int32(index), value)
    )


@inline(.always)
def _bind_null(stmt: StmtHandle, index: c_int) -> c_int:
    """Enlaza NULL con ``sqlite3_bind_null``."""
    var p = _ffi_ptr()
    if not p:
        return c_int(_SQLITE_ERROR)
    return c_int(p.value()[]._fn_bind_null(Int(stmt), Int32(index)))


@inline(.always)
def _bind_text(stmt: StmtHandle, index: c_int, value: StringSpan) -> c_int:
    """Enlaza texto UTF-8 copiándolo con ``SQLITE_TRANSIENT``."""
    var p = _ffi_ptr()
    if not p:
        return c_int(_SQLITE_ERROR)
    return c_int(
        p.value()[]._fn_bind_text(
            Int(stmt),
            Int32(index),
            Int(value.unsafe_ptr()),
            Int32(value.byte_length()),
            _transient(),
        )
    )


@inline(.always)
def _bind_blob(stmt: StmtHandle, index: c_int, value: Span[UInt8, _]) -> c_int:
    """Enlaza un blob copiándolo con ``SQLITE_TRANSIENT``."""
    var p = _ffi_ptr()
    if not p:
        return c_int(_SQLITE_ERROR)
    return c_int(
        p.value()[]._fn_bind_blob(
            Int(stmt),
            Int32(index),
            Int(value.unsafe_ptr()),
            Int32(len(value)),
            _transient(),
        )
    )


@inline(.always)
def _column_count(stmt: StmtHandle) -> c_int:
    """Devuelve el número de columnas del resultado."""
    var p = _ffi_ptr()
    if not p:
        return c_int(0)
    return c_int(p.value()[]._fn_column_count(Int(stmt)))


@inline(.always)
def _column_name(stmt: StmtHandle, index: c_int) -> String:
    """Devuelve el nombre de una columna del resultado."""
    var p = _ffi_ptr()
    if not p:
        return String()
    return _addr_to_cstr(
        p.value()[]._fn_column_name(Int(stmt), Int32(index))
    )


@inline(.always)
def _column_type(stmt: StmtHandle, index: c_int) -> c_int:
    """Devuelve la clase de almacenamiento de la columna actual."""
    var p = _ffi_ptr()
    if not p:
        return c_int(5)
    return c_int(p.value()[]._fn_column_type(Int(stmt), Int32(index)))


@inline(.always)
def _column_int64(stmt: StmtHandle, index: c_int) -> Int64:
    """Lee una columna como entero de 64 bits."""
    var p = _ffi_ptr()
    if not p:
        return 0
    return p.value()[]._fn_column_int64(Int(stmt), Int32(index))


@inline(.always)
def _column_double(stmt: StmtHandle, index: c_int) -> Float64:
    """Lee una columna como real de 64 bits."""
    var p = _ffi_ptr()
    if not p:
        return 0.0
    return p.value()[]._fn_column_double(Int(stmt), Int32(index))


@inline(.always)
def _column_bytes(stmt: StmtHandle, index: c_int) -> c_int:
    """Devuelve el número de bytes de la columna actual."""
    var p = _ffi_ptr()
    if not p:
        return c_int(0)
    return c_int(p.value()[]._fn_column_bytes(Int(stmt), Int32(index)))


@inline(.always)
def _column_text(stmt: StmtHandle, index: c_int) -> String:
    """Copia una columna TEXT como ``String`` sin validar UTF-8."""
    var nbytes = Int(_column_bytes(stmt, index))
    if nbytes == 0:
        return String()
    var p = _ffi_ptr()
    if not p:
        return String()
    var addr = p.value()[]._fn_column_text(Int(stmt), Int32(index))
    if addr == 0:
        return String()
    var bp = Pointer[UInt8, ImmUnsafeUntrackedOrigin](
        unsafe_from_address=addr
    )
    return String(unsafe_from_utf8=Span(unsafe_ptr=bp, length=nbytes))


@inline(.always)
def _column_blob(stmt: StmtHandle, index: c_int) -> List[UInt8]:
    """Copia una columna BLOB a un ``List[UInt8]`` propiedad del llamador."""
    var nbytes = Int(_column_bytes(stmt, index))
    if nbytes == 0:
        return List[UInt8]()
    var p = _ffi_ptr()
    if not p:
        return List[UInt8]()
    var addr = p.value()[]._fn_column_blob(Int(stmt), Int32(index))
    if addr == 0:
        return List[UInt8]()
    var bp = Pointer[UInt8, ImmUnsafeUntrackedOrigin](
        unsafe_from_address=addr
    )
    return copy_bytes_to_list(bp, nbytes)
