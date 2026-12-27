"""Configuración tipada y parser de URIs para el cliente MariaDB/MySQL.

Soporta URIs ``mysql://usuario:clave@host:puerto/base?clave=valor`` y
``mariadb://...``. Parámetros de consulta reconocidos: ``unix_socket``,
``charset`` y ``connect_timeout``.
"""

from .errors import MysqlError


def _substr(s: String, start: Int, end: Int) -> String:
    """Extrae ``s[start:end]`` por bytes, recortado a los límites de ``s``."""
    var b = s.as_bytes()
    var n = len(b)
    var a = start if start > 0 else 0
    var e = end if end < n else n
    if a >= e:
        return String("")
    return String(StringSpan(unsafe_from_utf8=Span(b)[a:e]))


def _find_from(s: String, needle: String, start: Int) -> Int:
    """Busca ``needle`` en ``s`` desde ``start``; devuelve ``-1`` si no está."""
    var sb = s.as_bytes()
    var nb = needle.as_bytes()
    var limit = len(sb) - len(nb)
    var i = start
    while i <= limit:
        var ok = True
        for j in range(len(nb)):
            if sb[i + j] != nb[j]:
                ok = False
                break
        if ok:
            return i
        i += 1
    return -1


def _parse_uint(text: String, default_value: UInt32) -> UInt32:
    """Convierte dígitos ASCII a ``UInt32``; ante texto inválido usa el defecto.
    """
    if text.byte_length() == 0:
        return default_value
    var acc = UInt32(0)
    for b in text.as_bytes():
        if b < UInt8(48) or b > UInt8(57):
            return default_value
        acc = acc * UInt32(10) + UInt32(b - UInt8(48))
    return acc


struct ConnectionConfig(Copyable, Movable):
    """Parámetros de conexión a un servidor MariaDB/MySQL.

    Attributes:
        host: Nombre o IP del servidor.
        port: Puerto TCP (3306 por defecto).
        user: Usuario.
        password: Contraseña.
        database: Base de datos inicial.
        unix_socket: Ruta del socket Unix (vacío para TCP).
        charset: Juego de caracteres de la conexión.
        connect_timeout: Timeout de conexión en segundos.
        read_timeout: Timeout de lectura de red en segundos (0 = sin límite).
        write_timeout: Timeout de escritura de red en segundos (0 = sin límite).
    """

    var host: String
    var port: UInt16
    var user: String
    var password: String
    var database: String
    var unix_socket: String
    var charset: String
    var connect_timeout: UInt32
    var read_timeout: UInt32
    var write_timeout: UInt32

    def __init__(
        out self,
        *,
        host: StringSpan = "localhost",
        port: UInt16 = 3306,
        user: StringSpan = "",
        password: StringSpan = "",
        database: StringSpan = "",
        unix_socket: StringSpan = "",
        charset: StringSpan = "utf8mb4",
        connect_timeout: UInt32 = 10,
        read_timeout: UInt32 = 0,
        write_timeout: UInt32 = 0,
    ):
        """Construye la configuración de conexión.

        Args:
            host: Servidor destino.
            port: Puerto TCP.
            user: Usuario.
            password: Contraseña.
            database: Base de datos inicial.
            unix_socket: Socket Unix alternativo a TCP.
            charset: Juego de caracteres.
            connect_timeout: Timeout de conexión en segundos.
            read_timeout: Timeout de lectura en segundos (0 = sin límite).
            write_timeout: Timeout de escritura en segundos (0 = sin límite).
        """
        self.host = String(host)
        self.port = port
        self.user = String(user)
        self.password = String(password)
        self.database = String(database)
        self.unix_socket = String(unix_socket)
        self.charset = String(charset)
        self.connect_timeout = connect_timeout
        self.read_timeout = read_timeout
        self.write_timeout = write_timeout


def parse_connection_uri(uri: StringSpan) raises MysqlError -> ConnectionConfig:
    """Parsea una URI ``mysql://`` o ``mariadb://`` a ``ConnectionConfig``.

    Args:
        uri: URI de conexión.

    Returns:
        Configuración tipada.

    Raises:
        MysqlError: Si el esquema no es ``mysql://`` ni ``mariadb://``.
    """
    var s = String(uri)
    var scheme_end: Int
    if s.startswith("mysql://"):
        scheme_end = 8
    elif s.startswith("mariadb://"):
        scheme_end = 10
    else:
        raise MysqlError(
            sqlstate=String("HY000"),
            message="URI de conexión no soportada: " + s,
        )

    var path_pos = _find_from(s, "/", scheme_end)
    var auth_end = path_pos if path_pos >= 0 else s.byte_length()
    var authority = _substr(s, scheme_end, auth_end)
    var tail = _substr(
        s, path_pos, s.byte_length()
    ) if path_pos >= 0 else String("")

    var user = String("")
    var password = String("")
    var hostport = authority
    var at_pos = _find_from(authority, "@", 0)
    if at_pos >= 0:
        var userinfo = _substr(authority, 0, at_pos)
        hostport = _substr(authority, at_pos + 1, authority.byte_length())
        var colon = _find_from(userinfo, ":", 0)
        if colon >= 0:
            user = _substr(userinfo, 0, colon)
            password = _substr(userinfo, colon + 1, userinfo.byte_length())
        else:
            user = userinfo

    var host = String("localhost")
    var port = UInt16(3306)
    if hostport.byte_length() > 0:
        var hcolon = _find_from(hostport, ":", 0)
        if hcolon >= 0:
            host = _substr(hostport, 0, hcolon)
            var port_text = _substr(
                hostport, hcolon + 1, hostport.byte_length()
            )
            var parsed = _parse_uint(port_text, UInt32(3306))
            if parsed == 0 or parsed > 65535:
                raise MysqlError(
                    sqlstate=String("HY000"),
                    message="puerto inválido en la URI: " + port_text,
                )
            port = UInt16(parsed)
        else:
            host = hostport

    var database = String("")
    var unix_socket = String("")
    var charset = String("utf8mb4")
    var timeout = UInt32(10)
    var read_timeout = UInt32(0)
    var write_timeout = UInt32(0)

    if tail.byte_length() > 0:
        var qpos = _find_from(tail, "?", 0)
        if qpos >= 0:
            database = _substr(tail, 1, qpos)
            var query = _substr(tail, qpos + 1, tail.byte_length())
            var start = 0
            while start <= query.byte_length():
                var amp = _find_from(query, "&", start)
                var end = amp if amp >= 0 else query.byte_length()
                var pair = _substr(query, start, end)
                var eq = _find_from(pair, "=", 0)
                if eq >= 0:
                    var key = _substr(pair, 0, eq)
                    var value = _substr(pair, eq + 1, pair.byte_length())
                    if key == "unix_socket":
                        unix_socket = value
                    elif key == "charset":
                        if value.byte_length() > 0:
                            charset = value
                    elif key == "connect_timeout":
                        timeout = _parse_uint(value, UInt32(10))
                    elif key == "read_timeout":
                        read_timeout = _parse_uint(value, UInt32(0))
                    elif key == "write_timeout":
                        write_timeout = _parse_uint(value, UInt32(0))
                if amp < 0:
                    break
                start = amp + 1
        else:
            database = _substr(tail, 1, tail.byte_length())

    return ConnectionConfig(
        host=host,
        port=port,
        user=user,
        password=password,
        database=database,
        unix_socket=unix_socket,
        charset=charset,
        connect_timeout=timeout,
        read_timeout=read_timeout,
        write_timeout=write_timeout,
    )
