"""Capa FFI dinámica sobre ``libmariadb`` (Connector/C 3.x).

La biblioteca se carga con ``dlopen`` una sola vez por proceso (``_Global``) y
todas las funciones C se resuelven por símbolo. Los punteros opacos
(``MYSQL*``, ``MYSQL_STMT*``, ``MYSQL_RES*``) viajan como direcciones ``Int``
porque en Mojo 1.3 ``Pointer`` no admite el valor nulo.

Este módulo es la única capa del paquete ``mariadb`` que habla con C. Las
estructuras ``MysqlBind`` y ``_MysqlFieldPrefix`` replican el prefijo de
``MYSQL_BIND`` y ``MYSQL_FIELD`` definidos en ``mariadb_stmt.h`` (paquete
``mariadb-connector-c``; mínimo probado 3.4.12).
"""

from std.ffi import CStringSpan, OwnedDLHandle, RTLD, _Global, c_char
from std.memory import Pointer
from std.sys import CompilationTarget
from std.sys.info import size_of

from ._dlopen import open_library, resolve_symbol
from tux_framework.crypto.params import secure_zero
from ..types.errors import MysqlError

comptime MYSQL = Int
"""Dirección de un ``MYSQL*`` (``0`` = nulo)."""

comptime MYSQL_STMT = Int
"""Dirección de un ``MYSQL_STMT*`` (``0`` = nulo)."""

comptime MYSQL_RES = Int
"""Dirección de un ``MYSQL_RES*`` (``0`` = nulo)."""


# ---------------------------------------------------------------------------
# Tipos ABI (cabecera local /usr/include/mysql/mariadb_stmt.h)
# ---------------------------------------------------------------------------


struct MysqlBind(Copyable, Movable):
    """Réplica exacta de ``MYSQL_BIND`` (112 bytes en LP64).

    Los campos ``*_addr`` llevan direcciones C (``0`` = nulo).
    """

    var length: Int
    var is_null: Int
    var buffer: Int
    var error: Int
    var row_ptr: Int
    var store_param_func: Int
    var fetch_result: Int
    var skip_result: Int
    var buffer_length: UInt64
    var offset: UInt64
    var length_value: UInt64
    var flags: UInt32
    var pack_length: UInt32
    var buffer_type: Int32
    var error_value: Int8
    var is_unsigned: Int8
    var long_data_used: Int8
    var is_null_value: Int8
    var extension: Int

    def __init__(out self):
        """Inicializa un binding con todos los campos a cero."""
        self.length = 0
        self.is_null = 0
        self.buffer = 0
        self.error = 0
        self.row_ptr = 0
        self.store_param_func = 0
        self.fetch_result = 0
        self.skip_result = 0
        self.buffer_length = 0
        self.offset = 0
        self.length_value = 0
        self.flags = 0
        self.pack_length = 0
        self.buffer_type = 0
        self.error_value = 0
        self.is_unsigned = 0
        self.long_data_used = 0
        self.is_null_value = 0
        self.extension = 0


@fieldwise_init
struct _MysqlFieldPrefix(Copyable, Movable):
    """Prefijo de ``MYSQL_FIELD`` hasta ``type`` (120 bytes en LP64)."""

    var name: Int
    var org_name: Int
    var table: Int
    var org_table: Int
    var db: Int
    var catalog: Int
    var def_val: Int
    var length: UInt64
    var max_length: UInt64
    var name_length: UInt32
    var org_name_length: UInt32
    var table_length: UInt32
    var org_table_length: UInt32
    var db_length: UInt32
    var catalog_length: UInt32
    var def_length: UInt32
    var flags: UInt32
    var decimals: UInt32
    var charsetnr: UInt32
    var type: UInt32


@fieldwise_init
struct FieldInfo(Copyable, Movable):
    """Metadatos mínimos de una columna de resultado."""

    var name: String
    var type: UInt32
    var charsetnr: UInt32
    var max_length: UInt64


# ---------------------------------------------------------------------------
# Constantes del protocolo
# ---------------------------------------------------------------------------

comptime MYSQL_TYPE_TINY = 1
comptime MYSQL_TYPE_SHORT = 2
comptime MYSQL_TYPE_LONG = 3
comptime MYSQL_TYPE_FLOAT = 4
comptime MYSQL_TYPE_DOUBLE = 5
comptime MYSQL_TYPE_NULL = 6
comptime MYSQL_TYPE_LONGLONG = 8
comptime MYSQL_TYPE_INT24 = 9
comptime MYSQL_TYPE_YEAR = 13
comptime MYSQL_TYPE_TINY_BLOB = 249
comptime MYSQL_TYPE_MEDIUM_BLOB = 250
comptime MYSQL_TYPE_LONG_BLOB = 251
comptime MYSQL_TYPE_BLOB = 252
comptime MYSQL_TYPE_VAR_STRING = 253
comptime MYSQL_TYPE_STRING = 254

comptime MYSQL_NO_DATA = 100
comptime MYSQL_DATA_TRUNCATED = 101

comptime MYSQL_OPT_CONNECT_TIMEOUT = 0
comptime MYSQL_OPT_READ_TIMEOUT = 11
comptime MYSQL_OPT_WRITE_TIMEOUT = 12

comptime STMT_ATTR_UPDATE_MAX_LENGTH = 0


# ---------------------------------------------------------------------------
# Utilidades de cadenas C
# ---------------------------------------------------------------------------


def _c_string(s: String) -> List[UInt8]:
    """Copia ``s`` a un buffer NUL-terminado para argumentos ``const char*``.

    Args:
        s: Texto de origen.

    Returns:
        Lista de bytes con un ``0`` final; el llamador debe mantenerla viva
        durante la llamada C.
    """
    var n = s.byte_length()
    var src = s.unsafe_ptr()
    var buf = List[UInt8](capacity=n + 1)
    for i in range(n):
        buf.append(src[unsafe_offset=i])
    buf.append(0)
    return buf^


def _cstr_to_string(addr: Int) -> String:
    """Copia a ``String`` una cadena C situada en ``addr`` (``0`` -> vacío).

    Args:
        addr: Dirección de una cadena NUL-terminada.

    Returns:
        Copia propia del texto.
    """
    if addr == 0:
        return String("")
    var p = Pointer[c_char, ImmUntrackedOrigin](unsafe_from_address=addr)
    return String(StringSpan(unsafe_from_utf8=CStringSpan(unsafe_from_ptr=p)))


# ---------------------------------------------------------------------------
# Tabla de funciones
# ---------------------------------------------------------------------------


def _dl_sym[
    FT: TrivialRegisterPassable
](lib: OwnedDLHandle, name: String) raises -> FT:
    """Resuelve el símbolo C ``name`` como valor invocable ``FT``.

    Delega en ``tux_framework.sys.dynlib.resolve_symbol`` (HalError tipado).

    Args:
        lib: Handle de la biblioteca abierta.
        name: Símbolo a resolver.

    Returns:
        Función C tipada lista para invocar.

    Raises:
        HalError: Si el símbolo no existe en la biblioteca.
    """
    return resolve_symbol[FT](lib, name, "mariadb")


def libmariadb_library_file() -> String:
    """Nombre desnudo de ``libmariadb`` en la plataforma actual.

    Returns:
        ``libmariadb.so.3`` en Linux, ``libmariadb.3.dylib`` en macOS. La
        versión mayor 3 es el ABI de MariaDB Connector/C 3.x soportado
        (mínimo 3.4.12, ``pixi.toml``).
    """
    comptime if CompilationTarget.is_macos():
        return String("libmariadb.3.dylib")
    else:
        return String("libmariadb.so.3")


def _load_library(lib_path: String) raises -> OwnedDLHandle:
    """Carga ``libmariadb`` desde la ruta explícita o la búsqueda estándar.

    Args:
        lib_path: Ruta explícita o cadena vacía para autodetección.

    Returns:
        Handle de la biblioteca abierta.

    Raises:
        Error: Si la ruta explícita no carga o ninguna candidata de
            ``open_library`` carga en la plataforma actual.
    """
    comptime FLAGS = RTLD.NOW | RTLD.GLOBAL | RTLD.NODELETE
    if lib_path.byte_length() > 0:
        try:
            return OwnedDLHandle(lib_path, FLAGS)
        except e:
            raise Error(
                "mariadb: no se pudo cargar libmariadb ('"
                + lib_path
                + "'): "
                + String(e)
            )
    return open_library(
        "mariadb", libmariadb_library_file(), FLAGS, lib_subdir="mariadb"
    )


struct MariadbFFI(Movable):
    """Tabla de funciones de ``libmariadb`` cargada en tiempo de ejecución."""

    var _lib: OwnedDLHandle

    var _fn_init: def(Int) thin abi("C") -> Int
    var _fn_real_query: def(Int, Int, UInt64) thin abi("C") -> Int32
    var _fn_real_connect: def(
        Int, Int, Int, Int, Int, UInt32, Int, UInt32
    ) thin abi("C") -> Int
    var _fn_close: def(Int) thin abi("C") -> None
    var _fn_errno: def(Int) thin abi("C") -> UInt32
    var _fn_error: def(Int) thin abi("C") -> Int
    var _fn_sqlstate: def(Int) thin abi("C") -> Int
    var _fn_options: def(Int, Int32, Int) thin abi("C") -> Int32
    var _fn_set_charset: def(Int, Int) thin abi("C") -> Int32
    var _fn_ping: def(Int) thin abi("C") -> Int32
    var _fn_server_version: def(Int) thin abi("C") -> UInt64
    var _fn_client_version: def() thin abi("C") -> UInt64
    var _fn_autocommit: def(Int, Int8) thin abi("C") -> Int8
    var _fn_commit: def(Int) thin abi("C") -> Int8
    var _fn_rollback: def(Int) thin abi("C") -> Int8

    var _fn_stmt_init: def(Int) thin abi("C") -> Int
    var _fn_stmt_prepare: def(Int, Int, UInt64) thin abi("C") -> Int32
    var _fn_stmt_bind_param: def(Int, Int) thin abi("C") -> Int8
    var _fn_stmt_bind_result: def(Int, Int) thin abi("C") -> Int8
    var _fn_stmt_execute: def(Int) thin abi("C") -> Int32
    var _fn_stmt_fetch: def(Int) thin abi("C") -> Int32
    var _fn_stmt_fetch_column: def(Int, Int, UInt32, UInt64) thin abi(
        "C"
    ) -> Int32
    var _fn_stmt_store_result: def(Int) thin abi("C") -> Int32
    var _fn_stmt_free_result: def(Int) thin abi("C") -> Int8
    var _fn_stmt_close: def(Int) thin abi("C") -> Int8
    var _fn_stmt_attr_set: def(Int, Int32, Int) thin abi("C") -> Int8
    var _fn_stmt_result_metadata: def(Int) thin abi("C") -> Int
    var _fn_stmt_num_rows: def(Int) thin abi("C") -> UInt64
    var _fn_stmt_affected_rows: def(Int) thin abi("C") -> UInt64
    var _fn_stmt_insert_id: def(Int) thin abi("C") -> UInt64
    var _fn_stmt_errno: def(Int) thin abi("C") -> UInt32
    var _fn_stmt_error: def(Int) thin abi("C") -> Int
    var _fn_stmt_sqlstate: def(Int) thin abi("C") -> Int
    var _fn_stmt_field_count: def(Int) thin abi("C") -> UInt32
    var _fn_stmt_param_count: def(Int) thin abi("C") -> UInt64

    var _fn_num_fields: def(Int) thin abi("C") -> UInt32
    var _fn_fetch_field_direct: def(Int, UInt32) thin abi("C") -> Int
    var _fn_free_result: def(Int) thin abi("C") -> None

    def __init__(out self, lib_path: String = "") raises:
        """Carga ``libmariadb`` y resuelve todos los símbolos empleados.

        Args:
            lib_path: Ruta explícita; si está vacía se busca el soname de la
                plataforma con ``_dlopen.open_library`` (``$CONDA_PREFIX/lib``,
                junto al ejecutable, su ``../lib`` y el rpath del binario).

        Raises:
            Error: Si la biblioteca no se puede cargar o falta un símbolo.
        """
        self._lib = _load_library(lib_path)
        self._fn_init = _dl_sym[def(Int) thin abi("C") -> Int](
            self._lib, "mysql_init"
        )
        self._fn_real_query = _dl_sym[
            def(Int, Int, UInt64) thin abi("C") -> Int32
        ](self._lib, "mysql_real_query")
        self._fn_real_connect = _dl_sym[
            def(
                Int, Int, Int, Int, Int, UInt32, Int, UInt32
            ) thin abi("C") -> Int
        ](self._lib, "mysql_real_connect")
        self._fn_close = _dl_sym[def(Int) thin abi("C") -> None](
            self._lib, "mysql_close"
        )
        self._fn_errno = _dl_sym[def(Int) thin abi("C") -> UInt32](
            self._lib, "mysql_errno"
        )
        self._fn_error = _dl_sym[def(Int) thin abi("C") -> Int](
            self._lib, "mysql_error"
        )
        self._fn_sqlstate = _dl_sym[def(Int) thin abi("C") -> Int](
            self._lib, "mysql_sqlstate"
        )
        self._fn_options = _dl_sym[def(Int, Int32, Int) thin abi("C") -> Int32](
            self._lib, "mysql_options"
        )
        self._fn_set_charset = _dl_sym[def(Int, Int) thin abi("C") -> Int32](
            self._lib, "mysql_set_character_set"
        )
        self._fn_ping = _dl_sym[def(Int) thin abi("C") -> Int32](
            self._lib, "mysql_ping"
        )
        self._fn_server_version = _dl_sym[def(Int) thin abi("C") -> UInt64](
            self._lib, "mysql_get_server_version"
        )
        self._fn_client_version = _dl_sym[def() thin abi("C") -> UInt64](
            self._lib, "mysql_get_client_version"
        )
        self._fn_autocommit = _dl_sym[def(Int, Int8) thin abi("C") -> Int8](
            self._lib, "mysql_autocommit"
        )
        self._fn_commit = _dl_sym[def(Int) thin abi("C") -> Int8](
            self._lib, "mysql_commit"
        )
        self._fn_rollback = _dl_sym[def(Int) thin abi("C") -> Int8](
            self._lib, "mysql_rollback"
        )
        self._fn_stmt_init = _dl_sym[def(Int) thin abi("C") -> Int](
            self._lib, "mysql_stmt_init"
        )
        self._fn_stmt_prepare = _dl_sym[
            def(Int, Int, UInt64) thin abi("C") -> Int32
        ](self._lib, "mysql_stmt_prepare")
        self._fn_stmt_bind_param = _dl_sym[def(Int, Int) thin abi("C") -> Int8](
            self._lib, "mysql_stmt_bind_param"
        )
        self._fn_stmt_bind_result = _dl_sym[
            def(Int, Int) thin abi("C") -> Int8
        ](self._lib, "mysql_stmt_bind_result")
        self._fn_stmt_execute = _dl_sym[def(Int) thin abi("C") -> Int32](
            self._lib, "mysql_stmt_execute"
        )
        self._fn_stmt_fetch = _dl_sym[def(Int) thin abi("C") -> Int32](
            self._lib, "mysql_stmt_fetch"
        )
        self._fn_stmt_fetch_column = _dl_sym[
            def(Int, Int, UInt32, UInt64) thin abi("C") -> Int32
        ](self._lib, "mysql_stmt_fetch_column")
        self._fn_stmt_store_result = _dl_sym[def(Int) thin abi("C") -> Int32](
            self._lib, "mysql_stmt_store_result"
        )
        self._fn_stmt_free_result = _dl_sym[def(Int) thin abi("C") -> Int8](
            self._lib, "mysql_stmt_free_result"
        )
        self._fn_stmt_close = _dl_sym[def(Int) thin abi("C") -> Int8](
            self._lib, "mysql_stmt_close"
        )
        self._fn_stmt_attr_set = _dl_sym[
            def(Int, Int32, Int) thin abi("C") -> Int8
        ](self._lib, "mysql_stmt_attr_set")
        self._fn_stmt_result_metadata = _dl_sym[def(Int) thin abi("C") -> Int](
            self._lib, "mysql_stmt_result_metadata"
        )
        self._fn_stmt_num_rows = _dl_sym[def(Int) thin abi("C") -> UInt64](
            self._lib, "mysql_stmt_num_rows"
        )
        self._fn_stmt_affected_rows = _dl_sym[def(Int) thin abi("C") -> UInt64](
            self._lib, "mysql_stmt_affected_rows"
        )
        self._fn_stmt_insert_id = _dl_sym[def(Int) thin abi("C") -> UInt64](
            self._lib, "mysql_stmt_insert_id"
        )
        self._fn_stmt_errno = _dl_sym[def(Int) thin abi("C") -> UInt32](
            self._lib, "mysql_stmt_errno"
        )
        self._fn_stmt_error = _dl_sym[def(Int) thin abi("C") -> Int](
            self._lib, "mysql_stmt_error"
        )
        self._fn_stmt_sqlstate = _dl_sym[def(Int) thin abi("C") -> Int](
            self._lib, "mysql_stmt_sqlstate"
        )
        self._fn_stmt_field_count = _dl_sym[def(Int) thin abi("C") -> UInt32](
            self._lib, "mysql_stmt_field_count"
        )
        self._fn_stmt_param_count = _dl_sym[def(Int) thin abi("C") -> UInt64](
            self._lib, "mysql_stmt_param_count"
        )
        self._fn_num_fields = _dl_sym[def(Int) thin abi("C") -> UInt32](
            self._lib, "mysql_num_fields"
        )
        self._fn_fetch_field_direct = _dl_sym[
            def(Int, UInt32) thin abi("C") -> Int
        ](self._lib, "mysql_fetch_field_direct")
        self._fn_free_result = _dl_sym[def(Int) thin abi("C") -> None](
            self._lib, "mysql_free_result"
        )

    # -- conexión -----------------------------------------------------------

    def init(self) -> MYSQL:
        """Reserva un ``MYSQL*`` con ``mysql_init(NULL)``.

        Returns:
            Dirección del handle o ``0`` si no hay memoria.
        """
        return self._fn_init(0)

    def close(self, conn: MYSQL) -> None:
        """Cierra y libera ``conn`` con ``mysql_close``."""
        if conn != 0:
            self._fn_close(conn)

    def real_connect(
        self,
        conn: MYSQL,
        host: String,
        user: String,
        password: String,
        database: String,
        port: UInt32,
        unix_socket: String,
    ) -> MYSQL:
        """Llama a ``mysql_real_connect`` con los parámetros dados.

        Args:
            conn: Handle inicializado.
            host: Servidor (vacío para localhost).
            user: Usuario.
            password: Contraseña (puede ser vacía).
            database: Base de datos inicial (puede ser vacía).
            port: Puerto TCP.
            unix_socket: Socket Unix (vacío para TCP).

        Returns:
            El mismo handle si la conexión se establece, ``0`` si falla.
        """
        var host_buf = _c_string(host)
        var user_buf = _c_string(user)
        var pass_buf = _c_string(password)
        var db_buf = _c_string(database)
        var sock_buf = _c_string(unix_socket)
        var host_addr = (
            Int(host_buf.unsafe_ptr()) if host.byte_length() > 0 else 0
        )
        var user_addr = (
            Int(user_buf.unsafe_ptr()) if user.byte_length() > 0 else 0
        )
        var pass_addr = (
            Int(pass_buf.unsafe_ptr()) if password.byte_length() > 0 else 0
        )
        var db_addr = (
            Int(db_buf.unsafe_ptr()) if database.byte_length() > 0 else 0
        )
        var sock_addr = (
            Int(sock_buf.unsafe_ptr()) if unix_socket.byte_length() > 0 else 0
        )
        var result = self._fn_real_connect(
            conn,
            host_addr,
            user_addr,
            pass_addr,
            db_addr,
            port,
            sock_addr,
            UInt32(0),
        )
        # Borra la contraseña en claro del búfer temporal antes de liberarlo.
        if password.byte_length() > 0:
            secure_zero(pass_buf.unsafe_ptr(), password.byte_length())
        _ = host_buf^
        _ = user_buf^
        _ = pass_buf^
        _ = db_buf^
        _ = sock_buf^
        return result

    def errno_of(self, conn: MYSQL) -> UInt32:
        """Código de error nativo de la conexión."""
        if conn == 0:
            return UInt32(0)
        return self._fn_errno(conn)

    def error_message(self, conn: MYSQL) -> String:
        """Mensaje de error de ``conn`` copiado a ``String``."""
        if conn == 0:
            return String("")
        return _cstr_to_string(self._fn_error(conn))

    def sqlstate_of_conn(self, conn: MYSQL) -> String:
        """SQLSTATE de ``conn`` copiado a ``String``."""
        if conn == 0:
            return String("")
        return _cstr_to_string(self._fn_sqlstate(conn))

    def set_character_set(self, conn: MYSQL, charset: String) -> Int32:
        """Fija el juego de caracteres de la conexión."""
        var buf = _c_string(charset)
        var rc = self._fn_set_charset(conn, Int(buf.unsafe_ptr()))
        _ = buf^
        return rc

    def set_timeout(self, conn: MYSQL, option: Int32, seconds: UInt32) -> Int32:
        """Configura una opción de timeout de libmariadb."""
        var value = List[UInt32](length=1, fill=seconds)
        var rc = self._fn_options(conn, option, Int(value.unsafe_ptr()))
        _ = value^
        return rc

    def ping(self, conn: MYSQL) -> Bool:
        """Comprueba la conexión con ``mysql_ping``."""
        if conn == 0:
            return False
        return self._fn_ping(conn) == 0

    def server_version(self, conn: MYSQL) -> UInt64:
        """Versión numérica del servidor (p. ej. ``130102``)."""
        if conn == 0:
            return UInt64(0)
        return self._fn_server_version(conn)

    def client_version(self) -> UInt64:
        """Versión numérica de la biblioteca cliente."""
        return self._fn_client_version()

    def autocommit(self, conn: MYSQL, enabled: Bool) -> Bool:
        """Activa o desactiva el autocommit."""
        return self._fn_autocommit(conn, Int8(1) if enabled else Int8(0)) == 0

    def commit(self, conn: MYSQL) -> Bool:
        """Confirma la transacción actual."""
        return self._fn_commit(conn) == 0

    def rollback(self, conn: MYSQL) -> Bool:
        """Revierte la transacción actual."""
        return self._fn_rollback(conn) == 0

    # -- sentencias preparadas ---------------------------------------------

    def real_query(self, conn: MYSQL, sql: String) -> Int32:
        """Ejecuta SQL por el protocolo de texto (una sola sentencia).

        Args:
            conn: Handle de conexión.
            sql: Texto SQL.

        Returns:
            ``0`` si tuvo éxito; distinto de cero en error.
        """
        var buf = _c_string(sql)
        var rc = self._fn_real_query(
            conn, Int(buf.unsafe_ptr()), UInt64(sql.byte_length())
        )
        _ = buf^
        return rc

    def stmt_init(self, conn: MYSQL) -> MYSQL_STMT:
        """Crea un ``MYSQL_STMT*``."""
        return self._fn_stmt_init(conn)

    def stmt_prepare(self, stmt: MYSQL_STMT, sql: String) -> Int32:
        """Prepara ``sql`` (un solo statement) en ``stmt``."""
        var buf = _c_string(sql)
        var rc = self._fn_stmt_prepare(
            stmt, Int(buf.unsafe_ptr()), UInt64(sql.byte_length())
        )
        _ = buf^
        return rc

    def stmt_bind_param(self, stmt: MYSQL_STMT, binds_addr: Int) -> Bool:
        """Enlaza los parámetros de entrada."""
        return self._fn_stmt_bind_param(stmt, binds_addr) == 0

    def stmt_bind_result(self, stmt: MYSQL_STMT, binds_addr: Int) -> Bool:
        """Enlaza los buffers de salida."""
        return self._fn_stmt_bind_result(stmt, binds_addr) == 0

    def stmt_execute(self, stmt: MYSQL_STMT) -> Int32:
        """Ejecuta la sentencia preparada."""
        return self._fn_stmt_execute(stmt)

    def stmt_fetch(self, stmt: MYSQL_STMT) -> Int32:
        """Avanza a la siguiente fila (0, 1, 100, 101)."""
        return self._fn_stmt_fetch(stmt)

    def stmt_fetch_column(
        self, stmt: MYSQL_STMT, bind_addr: Int, col: UInt32, offset: UInt64
    ) -> Int32:
        """Lee una columna concreta de la fila actual."""
        return self._fn_stmt_fetch_column(stmt, bind_addr, col, offset)

    def stmt_store_result(self, stmt: MYSQL_STMT) -> Int32:
        """Materializa el resultado en el cliente."""
        return self._fn_stmt_store_result(stmt)

    def stmt_free_result(self, stmt: MYSQL_STMT) -> None:
        """Libera el result set almacenado por ``mysql_stmt_store_result``."""
        if stmt != 0:
            _ = self._fn_stmt_free_result(stmt)

    def stmt_close(self, stmt: MYSQL_STMT) -> None:
        """Libera el statement."""
        if stmt != 0:
            _ = self._fn_stmt_close(stmt)

    def stmt_update_max_length(self, stmt: MYSQL_STMT) -> Bool:
        """Pide a libmariadb actualizar ``MYSQL_FIELD.max_length``."""
        var flag = List[UInt8](length=1, fill=1)
        var rc = self._fn_stmt_attr_set(
            stmt, Int32(STMT_ATTR_UPDATE_MAX_LENGTH), Int(flag.unsafe_ptr())
        )
        _ = flag^
        return rc == 0

    def stmt_result_metadata(self, stmt: MYSQL_STMT) -> MYSQL_RES:
        """Devuelve el ``MYSQL_RES*`` de metadatos del resultado."""
        return self._fn_stmt_result_metadata(stmt)

    def stmt_num_rows(self, stmt: MYSQL_STMT) -> UInt64:
        """Número de filas del resultado materializado."""
        return self._fn_stmt_num_rows(stmt)

    def stmt_affected_rows(self, stmt: MYSQL_STMT) -> UInt64:
        """Filas afectadas por la última ejecución."""
        return self._fn_stmt_affected_rows(stmt)

    def stmt_insert_id(self, stmt: MYSQL_STMT) -> UInt64:
        """Último identificador autoincremental insertado."""
        return self._fn_stmt_insert_id(stmt)

    def stmt_errno(self, stmt: MYSQL_STMT) -> UInt32:
        """Código de error nativo del statement."""
        return self._fn_stmt_errno(stmt)

    def stmt_error(self, stmt: MYSQL_STMT) -> String:
        """Mensaje de error del statement."""
        return _cstr_to_string(self._fn_stmt_error(stmt))

    def stmt_sqlstate(self, stmt: MYSQL_STMT) -> String:
        """SQLSTATE del statement."""
        return _cstr_to_string(self._fn_stmt_sqlstate(stmt))

    def stmt_field_count(self, stmt: MYSQL_STMT) -> UInt32:
        """Número de columnas del resultado."""
        return self._fn_stmt_field_count(stmt)

    def stmt_param_count(self, stmt: MYSQL_STMT) -> UInt64:
        """Número de parámetros de la sentencia."""
        return self._fn_stmt_param_count(stmt)

    def num_fields(self, meta: MYSQL_RES) -> UInt32:
        """Número de columnas en un resultado de metadatos."""
        if meta == 0:
            return UInt32(0)
        return self._fn_num_fields(meta)

    def field_info(self, meta: MYSQL_RES, index: UInt32) -> FieldInfo:
        """Lee los metadatos de la columna ``index``."""
        var addr = self._fn_fetch_field_direct(meta, index)
        var p = Pointer[_MysqlFieldPrefix, ImmUntrackedOrigin](
            unsafe_from_address=addr
        )
        return FieldInfo(
            name=_cstr_to_string(p[].name),
            type=p[].type,
            charsetnr=p[].charsetnr,
            max_length=p[].max_length,
        )

    def free_result(self, meta: MYSQL_RES) -> None:
        """Libera un ``MYSQL_RES*`` (incluidos los metadatos)."""
        if meta != 0:
            self._fn_free_result(meta)


struct _Loaded(Movable):
    """Resultado de carga perezosa de la biblioteca."""

    var ffi: Optional[MariadbFFI]
    var error: String

    def __init__(out self):
        try:
            self.ffi = MariadbFFI()
            self.error = String("")
        except e:
            self.ffi = None
            self.error = String(e)


def _assert_abi_layouts() -> None:
    """Verifica en compilación el tamaño de las réplicas ABI de MariaDB.

    Cualquier cambio de layout en ``MysqlBind`` o ``_MysqlFieldPrefix`` rompe
    la compilación en lugar de corromper la memoria en tiempo de ejecución.
    """
    comptime assert size_of[MysqlBind]() == 112
    comptime assert size_of[_MysqlFieldPrefix]() == 120


def _open_ffi() -> _Loaded:
    """Carga la tabla FFI una sola vez por proceso y valida el ABI."""
    _assert_abi_layouts()
    return _Loaded()


comptime _FFI = _Global["mariadb_mojo_libmariadb", _open_ffi]


def mariadb_ffi() raises MysqlError -> ref[MutUntrackedOrigin] MariadbFFI:
    """Devuelve la tabla FFI compartida del proceso.

    Returns:
        Referencia mutable a la única instancia de ``MariadbFFI``.

    Raises:
        MysqlError: Con SQLSTATE ``08001`` si ``libmariadb`` no está
            instalada o falta un símbolo.
    """
    try:
        ref loaded = _FFI.get_or_create_ptr()[]
        if not loaded.ffi:
            raise Error(loaded.error)
        return loaded.ffi.unsafe_value()
    except e:
        raise MysqlError(
            errno=UInt32(2002),
            sqlstate=String("08001"),
            message=String(e),
        )
