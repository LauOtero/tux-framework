"""Dialecto SQL portable: quoting de identificadores y placeholders.

La API pública de DBBridge usa siempre ``?`` como marcador posicional. Este
módulo traduce la sentencia al dialecto del motor (``?`` -> ``$1..$n`` en
PostgreSQL) respetando literales de cadena, identificadores entrecomillados,
comentarios ``--``/``/* */`` y cadenas con etiqueta ``$tag$...$tag$``.
"""

from std.memory import Pointer
from std.sys.info import simd_width_of

from .bytes import copy_bytes_into
from .types import Backend, DbError, DbErrorKind

comptime _BYTE_WIDTH: Int = simd_width_of[DType.uint8]()
"""Ancho SIMD nativo del target para escaneos de bytes (KSC por compilación)."""

comptime _B_NUL: UInt8 = 0
comptime _B_QUOTE_D: UInt8 = 34
comptime _B_QUOTE_S: UInt8 = 39
comptime _B_DOLLAR: UInt8 = 36
comptime _B_DASH: UInt8 = 45
comptime _B_SLASH: UInt8 = 47
comptime _B_QUESTION: UInt8 = 63
comptime _B_TAB: UInt8 = 9
comptime _B_NL: UInt8 = 10
comptime _B_CR: UInt8 = 13
comptime _B_SPACE: UInt8 = 32


@inline(.always)
def _splat[width: Int](value: UInt8) -> SIMD[DType.uint8, width]:
    """Vector de ``width`` copias de ``value``."""
    return SIMD[DType.uint8, width](from_int=Int(value))


@inline(.always)
def _eq_mask[width: Int](
    v: SIMD[DType.uint8, width], value: UInt8
) -> SIMD[DType.uint8, width]:
    """Máscara 0/1 por carril indicando ``v[i] == value``."""
    return v.eq(_splat[width](value)).cast[DType.uint8]()


@inline(.always)
def _sql_special_mask[
    width: Int
](v: SIMD[DType.uint8, width]) -> SIMD[DType.uint8, width]:
    """Máscara 0/1 de bytes relevantes para el escáner SQL.

    Marca NUL, comillas, ``-``, ``/``, ``$`` y ``?`` (superset conservador de
    los delimitadores de literal, comentario, ``$tag$`` y marcador).
    """
    var m = _eq_mask[width](v, _B_NUL)
    m |= _eq_mask[width](v, _B_QUOTE_S)
    m |= _eq_mask[width](v, _B_QUOTE_D)
    m |= _eq_mask[width](v, _B_DASH)
    m |= _eq_mask[width](v, _B_SLASH)
    m |= _eq_mask[width](v, _B_DOLLAR)
    m |= _eq_mask[width](v, _B_QUESTION)
    return m


def _plain_run_end(p: Pointer[UInt8, _], start: Int, n: Int) -> Int:
    """Fin del tramo de bytes ordinarios desde ``start`` usando SIMD.

    Avanza en bloques de ``_BYTE_WIDTH`` bytes sin ningún byte especial; el
    bloque que contiene un delimitador (o la cola) se resuelve byte a byte.
    """
    var i = start
    while i + _BYTE_WIDTH <= n:
        var v = p.unsafe_load[width=_BYTE_WIDTH](i)
        var mask = _sql_special_mask[_BYTE_WIDTH](v)
        if mask.reduce_or() != 0:
            break
        i += _BYTE_WIDTH
    while i < n:
        var c = p.unsafe_load(i)
        if (
            c == _B_NUL
            or c == _B_QUOTE_S
            or c == _B_QUOTE_D
            or c == _B_DASH
            or c == _B_SLASH
            or c == _B_DOLLAR
            or c == _B_QUESTION
        ):
            return i
        i += 1
    return i


@inline(.always)
def _decimal_digits(value: Int) -> Int:
    """Número de dígitos decimales de ``value`` (>= 1)."""
    var digits = 1
    var x = value
    while x >= 10:
        x //= 10
        digits += 1
    return digits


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


def quote_identifier(
    backend: Backend, name: StringSpan
) raises DbError -> String:
    """Entrecomilla un identificador SQL según el dialecto del motor.

    Args:
        backend: Motor destino.
        name: Identificador sin entrecomillar.

    Returns:
        Identificador entrecomillado, escapando las comillas internas.

    Raises:
        DbError: Si ``name`` está vacío o contiene un byte NUL.
    """
    var n = name.byte_length()
    if n == 0:
        raise DbError(
            DbErrorKind.invalid_parameter,
            "dbbridge: identificador vacío",
        )
    var quote = UInt8(96) if backend == Backend.mysql else UInt8(34)
    var b = name.as_bytes()
    var needs_escape = False
    for i in range(n):
        if b[i] == 0:
            raise DbError(
                DbErrorKind.invalid_parameter,
                "dbbridge: identificador con byte NUL",
            )
        if b[i] == quote:
            needs_escape = True
    # Camino común: sin comillas internas se copia en bloque con SIMD.
    if not needs_escape:
        var out = List[UInt8](unsafe_uninit_length=n + 2)
        out[0] = quote
        copy_bytes_into(out.unsafe_ptr().unsafe_offset(1), b.unsafe_ptr(), n)
        out[n + 1] = quote
        return String(StringSpan(unsafe_from_utf8=Span(out)))
    var out = List[UInt8](capacity=n + 2)
    out.append(quote)
    for i in range(n):
        if b[i] == quote:
            out.append(b[i])
        out.append(b[i])
    out.append(quote)
    return String(StringSpan(unsafe_from_utf8=Span(out)))


def _match_at(
    b: Span[UInt8, _], pos: Int, token: List[UInt8], token_len: Int
) -> Bool:
    """Indica si ``b`` contiene ``token`` a partir de ``pos``."""
    if pos + token_len > len(b):
        return False
    for k in range(token_len):
        if b[pos + k] != token[k]:
            return False
    return True


def _translate_postgres(sql: StringSpan, q: Int) -> String:
    """Traduce ``?`` a ``$1..$n`` fuera de literales y comentarios.

    El tramo ordinario (la mayor parte del SQL) se salta con máscaras SIMD y
    se copia en bloque con ``copy_bytes_into``; el búfer de salida se reserva
    una sola vez con la cota ``n + q·digitos(q)`` donde ``q`` es el número de
    ``?`` contado vectorialmente junto con la validación.

    Args:
        sql: Sentencia SQL ya validada.
        q: Número total de bytes ``?`` en ``sql`` (cota superior de parámetros).
    """
    var b = sql.as_bytes()
    var n = len(b)
    var p = sql.unsafe_ptr()
    var extra = 0
    if q > 0:
        extra = q * _decimal_digits(q)
    var out = List[UInt8](unsafe_uninit_length=n + extra)
    var i = 0
    var o = 0
    var param_index = 0
    while i < n:
        var c = b[i]
        # Literal de cadena con comillas simples ('' escapa una comilla).
        if c == _B_QUOTE_S:
            out[o] = c
            o += 1
            i += 1
            while i < n:
                var ch = b[i]
                out[o] = ch
                o += 1
                if ch == _B_QUOTE_S:
                    if i + 1 < n and b[i + 1] == _B_QUOTE_S:
                        out[o] = b[i + 1]
                        o += 1
                        i += 2
                        continue
                    i += 1
                    break
                i += 1
            continue
        # Identificador entrecomillado ("" escapa una comilla).
        if c == _B_QUOTE_D:
            out[o] = c
            o += 1
            i += 1
            while i < n:
                var ch = b[i]
                out[o] = ch
                o += 1
                if ch == _B_QUOTE_D:
                    if i + 1 < n and b[i + 1] == _B_QUOTE_D:
                        out[o] = b[i + 1]
                        o += 1
                        i += 2
                        continue
                    i += 1
                    break
                i += 1
            continue
        # Comentario de línea.
        if c == _B_DASH and i + 1 < n and b[i + 1] == _B_DASH:
            while i < n and b[i] != _B_NL:
                out[o] = b[i]
                o += 1
                i += 1
            continue
        # Comentario de bloque.
        if c == _B_SLASH and i + 1 < n and b[i + 1] == UInt8(42):
            while i < n:
                if b[i] == UInt8(42) and i + 1 < n and b[i + 1] == _B_SLASH:
                    out[o] = b[i]
                    out[o + 1] = b[i + 1]
                    o += 2
                    i += 2
                    break
                out[o] = b[i]
                o += 1
                i += 1
            continue
        # Cadena con etiqueta $tag$...$tag$.
        if c == _B_DOLLAR:
            var j = i + 1
            while j < n and (
                (b[j] >= UInt8(65) and b[j] <= UInt8(90))
                or (b[j] >= UInt8(97) and b[j] <= UInt8(122))
                or (b[j] >= UInt8(48) and b[j] <= UInt8(57))
                or b[j] == UInt8(95)
            ):
                j += 1
            if j < n and b[j] == _B_DOLLAR:
                var tag = List[UInt8]()
                for k in range(i, j + 1):
                    tag.append(b[k])
                for k in range(len(tag)):
                    out[o] = tag[k]
                    o += 1
                i = j + 1
                while i < n:
                    if _match_at(b, i, tag, len(tag)):
                        for k in range(len(tag)):
                            out[o] = tag[k]
                            o += 1
                        i += len(tag)
                        break
                    out[o] = b[i]
                    o += 1
                    i += 1
                continue
        # Marcador posicional.
        if c == _B_QUESTION:
            param_index += 1
            out[o] = _B_DOLLAR
            o += 1
            var digits = _decimal_digits(param_index)
            var pos = o + digits
            var x = param_index
            while x > 0:
                pos -= 1
                out[pos] = UInt8(48 + (x % 10))
                x //= 10
            o += digits
            i += 1
            continue
        # Tramo ordinario: salto SIMD y copia en bloque.
        var run_end = _plain_run_end(p, i, n)
        if run_end > i:
            copy_bytes_into(
                out.unsafe_ptr().unsafe_offset(o),
                b.unsafe_ptr().unsafe_offset(i),
                run_end - i,
            )
            o += run_end - i
            i = run_end
            continue
        # Byte especial suelto que no abrió literal/comentario/tag/marcador
        # (p. ej. '-' o '/' aislados): se copia tal cual y se avanza.
        out[o] = c
        o += 1
        i += 1
    return String(StringSpan(unsafe_from_utf8=Span(out)[0:o]))


def translate_placeholders(
    backend: Backend, sql: StringSpan
) raises DbError -> String:
    """Adapta los marcadores ``?`` al dialecto del motor destino.

    Args:
        backend: Motor destino.
        sql: Sentencia SQL con marcadores ``?``.

    Returns:
        La sentencia con ``$1, $2, ...`` para PostgreSQL o intacta para
        SQLite y MariaDB/MySQL.

    Raises:
        DbError: Si la sentencia está vacía.
    """
    match backend:
        case .postgres:
            var q = _scan_questions_checked(sql)
            return _translate_postgres(sql, q)
        case .sqlite | .mysql:
            validate_sql(sql)
            return String(sql)


def _scan_questions_checked(sql: StringSpan) raises DbError -> Int:
    """Valida la sentencia y cuenta ``?`` en una sola pasada SIMD.

    Args:
        sql: Sentencia SQL.

    Returns:
        Número de bytes ``?`` presentes en ``sql``.

    Raises:
        DbError: Si contiene un byte NUL o está vacía.
    """
    var n = sql.byte_length()
    var p = sql.unsafe_ptr()
    var total = 0
    var has_content = False
    var i = 0
    while i + _BYTE_WIDTH <= n:
        var v = p.unsafe_load[width=_BYTE_WIDTH](i)
        if _eq_mask[_BYTE_WIDTH](v, _B_NUL).reduce_or() != 0:
            raise DbError(
                DbErrorKind.invalid_parameter,
                "dbbridge: la sentencia contiene un byte NUL",
            )
        total += Int(_eq_mask[_BYTE_WIDTH](v, _B_QUESTION).reduce_add())
        if not has_content:
            var ws = _eq_mask[_BYTE_WIDTH](v, _B_SPACE)
            ws |= _eq_mask[_BYTE_WIDTH](v, _B_TAB)
            ws |= _eq_mask[_BYTE_WIDTH](v, _B_NL)
            ws |= _eq_mask[_BYTE_WIDTH](v, _B_CR)
            if ws.reduce_and() == 0:
                has_content = True
        i += _BYTE_WIDTH
    var b = sql.as_bytes()
    while i < n:
        var c = b[i]
        if c == _B_NUL:
            raise DbError(
                DbErrorKind.invalid_parameter,
                "dbbridge: la sentencia contiene un byte NUL",
            )
        if c == _B_QUESTION:
            total += 1
        if (
            not has_content
            and c != _B_SPACE
            and c != _B_TAB
            and c != _B_NL
            and c != _B_CR
        ):
            has_content = True
        i += 1
    if not has_content:
        raise DbError(
            DbErrorKind.invalid_parameter,
            "dbbridge: la sentencia SQL está vacía",
        )
    return total


def validate_sql(sql: StringSpan) raises DbError -> None:
    """Valida que la sentencia no esté vacía ni contenga bytes NUL.

    Escanea en bloques de ``_BYTE_WIDTH`` bytes con máscaras SIMD: detección de
    NUL (``eq(0)``) y de contenido no blanco (``eq`` de espacio/tab/CR/LF con
    ``reduce_and``); la cola se resuelve escalarmente.

    Args:
        sql: Sentencia SQL.

    Raises:
        DbError: Si la sentencia es inválida.
    """
    var n = sql.byte_length()
    var p = sql.unsafe_ptr()
    var has_content = False
    var i = 0
    while i + _BYTE_WIDTH <= n:
        var v = p.unsafe_load[width=_BYTE_WIDTH](i)
        if _eq_mask[_BYTE_WIDTH](v, _B_NUL).reduce_or() != 0:
            raise DbError(
                DbErrorKind.invalid_parameter,
                "dbbridge: la sentencia contiene un byte NUL",
            )
        if not has_content:
            var ws = _eq_mask[_BYTE_WIDTH](v, _B_SPACE)
            ws |= _eq_mask[_BYTE_WIDTH](v, _B_TAB)
            ws |= _eq_mask[_BYTE_WIDTH](v, _B_NL)
            ws |= _eq_mask[_BYTE_WIDTH](v, _B_CR)
            if ws.reduce_and() == 0:
                has_content = True
        i += _BYTE_WIDTH
    var b = sql.as_bytes()
    while i < n:
        var c = b[i]
        if c == _B_NUL:
            raise DbError(
                DbErrorKind.invalid_parameter,
                "dbbridge: la sentencia contiene un byte NUL",
            )
        if (
            not has_content
            and c != _B_SPACE
            and c != _B_TAB
            and c != _B_NL
            and c != _B_CR
        ):
            has_content = True
        i += 1
    if not has_content:
        raise DbError(
            DbErrorKind.invalid_parameter,
            "dbbridge: la sentencia SQL está vacía",
        )


def redact_dsn(dsn: String) -> String:
    """Oculta la contraseña de una URI para logs y mensajes de error.

    Args:
        dsn: URI potencialmente con credenciales.

    Returns:
        URI con la contraseña sustituida por ``***`` si estaba presente.
    """
    var scheme = _find_from(dsn, "://", 0)
    if scheme < 0:
        return dsn.copy()
    var auth_start = scheme + 3
    var slash = _find_from(dsn, "/", auth_start)
    var auth_end = slash if slash >= 0 else dsn.byte_length()
    var at = _find_from(dsn, "@", auth_start)
    if at < 0 or at > auth_end:
        return dsn.copy()
    var colon = _find_from(dsn, ":", auth_start)
    if colon < 0 or colon > at:
        return dsn.copy()
    var out = _substr(dsn, 0, colon + 1)
    out += "***"
    out += _substr(dsn, at, dsn.byte_length())
    return out


@inline(.always)
def _ascii_lower(c: UInt8) -> UInt8:
    if c >= UInt8(65) and c <= UInt8(90):
        return c + UInt8(32)
    return c


def _password_kw_len(b: Span[UInt8, _], i: Int) -> Int:
    """Largo de una palabra clave ``password=``/``pwd=`` en ``i`` o 0.

    Compara sin distinguir mayúsculas y exige límite de palabra previo (inicio,
    espacio, punto y coma, comilla o salto) para no redactar subcadenas.
    """
    var n = len(b)
    if i > 0:
        var prev = b[i - 1]
        if (
            prev != UInt8(32)
            and prev != UInt8(9)
            and prev != UInt8(10)
            and prev != UInt8(13)
            and prev != UInt8(59)
            and prev != UInt8(39)
            and prev != UInt8(34)
        ):
            return 0
    # "password=" (9) / "pwd=" (4)
    if i + 9 <= n:
        var kw = StringSpan("password=").as_bytes()
        var ok = True
        for k in range(9):
            if _ascii_lower(b[i + k]) != kw[k]:
                ok = False
                break
        if ok:
            return 9
    if i + 4 <= n:
        var kw4 = StringSpan("pwd=").as_bytes()
        if (
            _ascii_lower(b[i]) == kw4[0]
            and _ascii_lower(b[i + 1]) == kw4[1]
            and _ascii_lower(b[i + 2]) == kw4[2]
            and _ascii_lower(b[i + 3]) == kw4[3]
        ):
            return 4
    return 0


def redact_secrets(text: String) -> String:
    """Redacta credenciales en un mensaje de error o log.

    Cubre contraseñas en URIs (``esquema://usuario:clave@host``) y claves
    ``password=...``/``pwd=...`` de cadenas de conexión de libpq. El resto del
    texto se conserva byte a byte.

    Args:
        text: Mensaje potencialmente con credenciales.

    Returns:
        Texto con las contraseñas sustituidas por ``***``.
    """
    var b = text.as_bytes()
    var n = len(b)
    var out = List[UInt8](unsafe_uninit_length=n)
    var o = 0
    var i = 0
    while i < n:
        # URI con credenciales: "://" seguido de autoridad y "usuario:clave@".
        if (
            i + 2 < n
            and b[i] == UInt8(58)
            and b[i + 1] == UInt8(47)
            and b[i + 2] == UInt8(47)
        ):
            out[o] = b[i]
            out[o + 1] = b[i + 1]
            out[o + 2] = b[i + 2]
            o += 3
            i += 3
            var auth_start = i
            var j = i
            while (
                j < n
                and b[j] != UInt8(47)
                and b[j] != UInt8(32)
                and b[j] != UInt8(9)
                and b[j] != UInt8(10)
                and b[j] != UInt8(13)
                and b[j] != UInt8(39)
                and b[j] != UInt8(34)
            ):
                j += 1
            var auth_end = j
            var at = -1
            for k in range(auth_start, auth_end):
                if b[k] == UInt8(64):
                    at = k
            var colon = -1
            if at >= 0:
                for k in range(auth_start, at):
                    if b[k] == UInt8(58):
                        colon = k
                        break
            if colon >= 0:
                for k in range(auth_start, colon + 1):
                    out[o] = b[k]
                    o += 1
                out[o] = UInt8(42)
                out[o + 1] = UInt8(42)
                out[o + 2] = UInt8(42)
                o += 3
                for k in range(at, auth_end):
                    out[o] = b[k]
                    o += 1
            else:
                for k in range(auth_start, auth_end):
                    out[o] = b[k]
                    o += 1
            i = auth_end
            continue
        var kw_len = _password_kw_len(b, i)
        if kw_len > 0:
            for k in range(i, i + kw_len):
                out[o] = b[k]
                o += 1
            i += kw_len
            var j = i
            while (
                j < n
                and b[j] != UInt8(32)
                and b[j] != UInt8(9)
                and b[j] != UInt8(10)
                and b[j] != UInt8(13)
                and b[j] != UInt8(39)
                and b[j] != UInt8(34)
                and b[j] != UInt8(59)
            ):
                j += 1
            if j > i:
                out[o] = UInt8(42)
                out[o + 1] = UInt8(42)
                out[o + 2] = UInt8(42)
                o += 3
            i = j
            continue
        out[o] = b[i]
        o += 1
        i += 1
    return String(StringSpan(unsafe_from_utf8=Span(out)[0:o]))
