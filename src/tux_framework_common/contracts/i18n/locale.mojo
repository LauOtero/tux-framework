# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
"""I18nLocale — Detección y normalización avanzada de locales.

Extiende la funcionalidad del locale detector original con:
- Validación comp time de mensajes ICU
- Soporte ampliado de formatos Accept-Language
- Integración con ICU MessageFormat
- Detección de variantes y extensiones
"""

from std.math import Int
from std.collectables import String, Copyable, Movable, Writable


# -----------------------------------------------------------------------------
# Utilidades de texto (ASCII)
# -----------------------------------------------------------------------------


def ascii_lower(s: String) -> String:
    """Devuelve `s` en minúsculas (ASCII)."""
    return s.lower()


def ascii_upper(s: String) -> String:
    """Devuelve `s` en mayúsculas (ASCII)."""
    return s.upper()


def base_language(locale: String) -> String:
    """Extrae el idioma base de una etiqueta de locale.

    Tolera separadores '-' o '_': "es_ES" -> "es", "zh-CN" -> "zh".

    Args:
        locale: Etiqueta de locale o cadena vacía.

    Returns:
        El idioma base en minúsculas ("" si la entrada es vacía).
    """
    var t = String(locale.strip())
    var i = 0
    while i < t.byte_length():
        var b = t[byte=i]
        if b == "-" or b == "_":
            return String(t[byte=0:i]).lower()
        i += 1
    return t.lower()


# -----------------------------------------------------------------------------
# NormalizedLocale
# -----------------------------------------------------------------------------


struct NormalizedLocale(Copyable, Movable, Writable):
    """Etiqueta de locale normalizada: idioma + región + original.

    Representación textual: "ll_CC" si hay región, "ll" en caso contrario.
    Se obtiene con String(loc) gracias a la conformidad Writable.
    """

    var lang: String  # Idioma en minúsculas, p. ej. "en"
    var region: String  # Región en mayúsculas, p. ej. "US" (puede ser "")
    var raw: String  # Etiqueta original tal cual se recibió

    def __init__(out self, lang: String, region: String = "", raw: String = ""):
        self.lang = lang
        self.region = region
        self.raw = raw

    def write_to(self, mut writer: Some[Writer]):
        """Escribe "ll_CC" o "ll" (conformidad Writable)."""
        writer.write(self.lang)
        if self.region.byte_length() > 0:
            writer.write("_")
            writer.write(self.region)

    def is_empty(self) -> Bool:
        """True si no se pudo normalizar ningún idioma."""
        return self.lang.byte_length() == 0

    def code(self) -> String:
        """Devuelve la etiqueta normalizada como String ("ll" o "ll_CC")."""
        return String(self)


def normalize_locale_tag(tag: String) -> NormalizedLocale:
    """Normaliza una etiqueta de locale a idioma minúsculas / región mayúsculas.

    Acepta separadores '-' o '_' (p. ej. "en-US", "zh_CN", "FR@euro").

    Args:
        tag: Etiqueta de locale sin normalizar.

    Returns:
        NormalizedLocale con lang/region normalizados y raw = etiqueta recortada.
    """
    var t = String(tag.strip())
    var sep = -1
    var i = 0
    while i < t.byte_length():
        var b = t[byte=i]
        if b == "-" or b == "_":
            sep = i
            break
        i += 1
    var lang = t
    var region = String("")
    if sep >= 0:
        lang = String(t[byte=0:sep].strip())
        region = String(t[byte = sep + 1 : t.byte_length()].strip())
        # Descartar variantes tras '@' o '.' en la región (p. ej. "US@euro").
        var cut = -1
        var j = 0
        while j < region.byte_length():
            var rb = region[byte=j]
            if rb == "@" or rb == ".":
                cut = j
                break
            j += 1
        if cut >= 0:
            var truncated = String(region[byte=0:cut])
            region = truncated
    return NormalizedLocale(lang.lower(), region.upper(), t)


def normalize_locale(locale_str: String) -> NormalizedLocale:
    """Alias de normalize_locale_tag para compatibilidad de API."""
    return normalize_locale_tag(locale_str)


def locale_to_string(loc: NormalizedLocale) -> String:
    """Serializa un NormalizedLocale a "ll" o "ll_CC"."""
    return String(loc)


# -----------------------------------------------------------------------------
# Parseo de Accept-Language mejorado
# -----------------------------------------------------------------------------


def parse_qvalue(s: String) -> Float64:
    """Parsea un valor q de Accept-Language (p. ej. "0.8") sin lanzar errores.

    Si la cadena no contiene dígitos, devuelve 0.0.
    """
    var whole = 0.0
    var frac = 0.0
    var scale = 1.0
    var in_frac = False
    for b in s.as_bytes():
        if b == 46:  # '.'
            in_frac = True
        elif b >= 48 and b <= 57:  # '0'..'9'
            var d = Float64(Int(b) - 48)
            if in_frac:
                scale = scale * 10.0
                frac = frac + d / scale
            else:
                whole = whole * 10.0 + d
    return whole + frac


def pick_best_tag(header: String) -> String:
    """Selecciona la etiqueta de mayor peso q en una cabecera Accept-Language.

    Respeta q-weights ("de;q=0.9, en;q=0.5"). En caso de empate se conserva
    la primera aparición (orden del encabezado), por lo que el resultado es
    determinista.

    Args:
        header: Cabecera Accept-Language o etiqueta de locale simple.

    Returns:
        La etiqueta ganadora sin normalizar, o "en_US" si la cabecera es vacía.
    """
    var best_tag = String("en_US")
    var best_q = -1.0
    for part in header.split(","):
        var seg = String(String(part).strip())
        if seg.byte_length() == 0:
            continue
        var sub = seg.split(";")
        var tag = String(String(sub[0]).strip())
        var q = 1.0
        var i = 1
        while i < len(sub):
            var p = String(String(sub[i]).strip())
            if p.startswith("q="):
                q = parse_qvalue(String(p[byte = 2 : p.byte_length()]))
            i += 1
        if q > best_q:
            best_q = q
            best_tag = tag
    return best_tag


# -----------------------------------------------------------------------------
# Detector (estructura sin estado)
# -----------------------------------------------------------------------------


struct LocaleDetector(Movable):
    """Detector de locales a partir de cabeceras Accept-Language.

    Estructura sin estado: puede instanciarse varias veces sin coste, o
    reutilizarse una sola vez como objeto de conveniencia.
    """

    def __init__(out self):
        pass

    def detect(self, header: String) -> NormalizedLocale:
        """Devuelve el NormalizedLocale de mayor peso q para `header`."""
        return normalize_locale_tag(pick_best_tag(header))

    def best_locale(self, header: String) -> NormalizedLocale:
        """Alias semántico de detect(): mejor locale soportado por la cabecera.
        """
        return self.detect(header)


def detect_locale_from_accept_language(header: String) -> NormalizedLocale:
    """Atajo funcional: NormalizedLocale de mayor peso q para `header`."""
    return LocaleDetector().detect(header)


def detect_locale(header: String) -> NormalizedLocale:
    """Atajo funcional equivalente a LocaleDetector.detect()."""
    return detect_locale_from_accept_language(header)


# -----------------------------------------------------------------------------
# Validación ICU comp time
# -----------------------------------------------------------------------------


def validate_icu_message_comptime(message: String) -> Bool:
    """Valida la estructura de llaves de un mensaje ICU MessageFormat.

    Comprueba que las llaves '{' y '}' estén balanceadas y que no existan
    marcadores vacíos "{}". Es una función pura, por lo que puede evaluarse
    en tiempo de compilación (comptime).

    Args:
        message: Mensaje candidato en formato ICU.

    Returns:
        True si la estructura de llaves es válida, False en caso contrario.
    """
    var depth = 0
    var prev_open = False
    for b in message.as_bytes():
        if b == 123:  # '{'
            depth += 1
            prev_open = True
        elif b == 125:  # '}'
            if depth == 0:
                return False
            if prev_open:
                return False
            depth -= 1
            prev_open = False
        else:
            prev_open = False
    return depth == 0


# -----------------------------------------------------------------------------
# IcuParser — Parser mejorado de ICU MessageFormat
# -----------------------------------------------------------------------------


struct IcuToken(Copyable, Movable):
    """Token de un mensaje ICU.

    kind: "text" | "argument" | "plural" | "select" | "selectordinal".
    name: nombre del argumento ("" para texto literal).
    raw:  contenido original del token (texto o interior de las llaves).
    """

    var kind: String
    var name: String
    var raw: String

    def __init__(out self, kind: String, name: String = "", raw: String = ""):
        self.kind = kind
        self.name = name
        self.raw = raw


struct IcuMessage(Copyable, Movable):
    """Resultado de parsear un mensaje ICU."""

    var tokens: List[IcuToken]
    var valid: Bool

    def __init__(
        out self, tokens: List[IcuToken] = List[IcuToken](), valid: Bool = True
    ):
        self.tokens = tokens.copy()
        self.valid = valid

    def arguments(self) -> List[String]:
        """Nombres de argumento únicos, en orden de aparición (determinista)."""
        var args = List[String]()
        for tok in self.tokens:
            if tok.kind == "text":
                continue
            var found = False
            for a in args:
                if a == tok.name:
                    found = True
                    break
            if not found:
                args.append(tok.name)
        return args^

    def has_plural(self) -> Bool:
        """True si el mensaje contiene al menos un plural/selectordinal."""
        for tok in self.tokens:
            if tok.kind == "plural" or tok.kind == "selectordinal":
                return True
        return False


# Utilidades internas deterministas
def _first_top_comma(s: String) -> Int:
    """Índice de byte de la primera coma a profundidad 0, o -1 si no hay.

    Escanea sobre `as_bytes()` para no tropezar con fronteras de codepoints
    en texto multibyte: los delimitadores '{', '}' y ',' son ASCII, por lo
    que los índices devueltos siempre caen en frontera válida.
    """
    var bs = s.as_bytes()
    var depth = 0
    var i = 0
    var n = s.byte_length()
    while i < n:
        var c = bs[i]
        if c == 123:  # '{'
            depth += 1
        elif c == 125:  # '}'
            depth -= 1
        elif c == 44 and depth == 0:  # ','
            return i
        i += 1
    return -1


def _classify_argument(inner: String) -> IcuToken:
    """Clasifica el interior de unas llaves como argumento simple o selector."""
    var comma = _first_top_comma(inner)
    if comma < 0:
        return IcuToken("argument", String(inner.strip()), inner)
    var name = String(String(inner[byte=0:comma]).strip())
    var rest = String(
        String(inner[byte = comma + 1 : inner.byte_length()]).strip()
    )
    var kw_end = _first_top_comma(rest)
    var keyword = rest
    if kw_end >= 0:
        keyword = String(rest[byte=0:kw_end])
    var stripped_kw = String(keyword.strip())  # temporal para evitar aliasing
    keyword = stripped_kw
    if keyword == "plural" or keyword == "select" or keyword == "selectordinal":
        return IcuToken(keyword, name, inner)
    # No es un selector reconocido: tratar como argumento mixto.
    return IcuToken("argument", name, inner)


# Parser mejorado
def parse_icu_string(message: String) -> IcuMessage:
    """Parsea un mensaje ICU MessageFormat en tokens.

    Args:
        message: Mensaje ICU (p. ej. "Invalid: {pos}" o
                 "{count, plural, one {# item} other {# items}}").

    Returns:
        IcuMessage con la lista de tokens y el flag de validez (llaves
        balanceadas).
    """
    var tokens = List[IcuToken]()
    var valid = True
    var bs = message.as_bytes()
    var n = message.byte_length()
    var i = 0
    var text_start = 0
    while i < n:
        var c = bs[i]
        if c == 123:  # '{'
            if i > text_start:
                tokens.append(
                    IcuToken("text", "", String(message[byte=text_start:i]))
                )
            var depth = 1
            var j = i + 1
            while j < n and depth > 0:
                var cj = bs[j]
                if cj == 123:  # '{'
                    depth += 1
                elif cj == 125:  # '}'
                    depth -= 1
                j += 1
            if depth != 0:
                # Llaves desbalanceadas: registrar el resto como texto y salir.
                valid = False
                tokens.append(IcuToken("text", "", String(message[byte=i:n])))
                text_start = n
                break
            var inner = String(message[byte = i + 1 : j - 1])
            tokens.append(_classify_argument(inner))
            i = j
            text_start = j
        else:
            i += 1
    if text_start < n:
        tokens.append(IcuToken("text", "", String(message[byte=text_start:n])))
    return IcuMessage(tokens, valid)


def parse_icu(message: String) -> IcuMessage:
    """Alias de parse_icu_string (API pública)."""
    return parse_icu_string(message)


def extract_arguments(message: String) -> List[String]:
    """Devuelve los nombres de argumento únicos de un mensaje ICU."""
    return parse_icu_string(message).arguments()


def icu_valid(message: String) -> Bool:
    """Valida un mensaje ICU: llaves balanceadas y sin marcadores vacíos.

    Args:
        message: Mensaje candidato.

    Returns:
        True si el mensaje es sintácticamente válido.
    """
    return (
        validate_icu_message_comptime(message)
        and parse_icu_string(message).valid
    )


# -----------------------------------------------------------------------------
# PluralRules — Pluralización mejorada CLDR/ICU
# -----------------------------------------------------------------------------


def _plural_ru(n: Int) -> String:
    """Pluralización para ruso (ru_RU) según CLDR."""
    var m10 = n % 10
    var m100 = n % 100
    if m10 == 1 and m100 != 11:
        return "one"
    if m10 >= 2 and m10 <= 4 and not (m100 >= 12 and m100 <= 14):
        return "few"
    if m10 == 0 or (m10 >= 5 and m10 <= 9) or (m100 >= 11 and m100 <= 14):
        return "many"
    return "other"


def _plural_pl(n: Int) -> String:
    """Pluralización para polaco (pl_PL) según CLDR."""
    var m10 = n % 10
    var m100 = n % 100
    if n == 1:
        return "one"
    if m10 >= 2 and m10 <= 4 and not (m100 >= 12 and m100 <= 14):
        return "few"
    if m10 <= 1 or (m10 >= 5 and m10 <= 9) or (m100 >= 12 and m100 <= 14):
        return "many"
    return "other"


def get_plural_form(count: Int, locale: String) -> String:
    """Determina la categoría plural ("one", "few", "many", "other", ...).

    Args:
        count: Valor numérico entero a pluralizar (los negativos usan su valor absoluto).
        locale: Código de locale (p. ej. "es_ES", "ru-RU", "zh_CN").

    Returns:
        La categoría plural CLDR correspondiente como String.
    """
    var n = count
    if n < 0:
        n = -n
    var lang = base_language(locale)
    # Idiomas sin distinción de plural: siempre "other".
    if (
        lang == "zh"
        or lang == "ja"
        or lang == "ko"
        or lang == "vi"
        or lang == "th"
    ):
        return "other"
    if lang == "ru" or lang == "uk" or lang == "be":
        return _plural_ru(n)
    if lang == "pl":
        return _plural_pl(n)
    if lang == "fr":
        # En francés 0 y 1 comparten la forma singular ("one").
        if n == 0 or n == 1:
            return "one"
        return "other"
    # en, es, de, it, pt, nl, ... : singular sólo para 1.
    if n == 1:
        return "one"
    return "other"


# Formateo numérico mejorado
def format_number(value: Int) -> String:
    """Convierte un entero a su representación decimal (sin separadores)."""
    return String(value)


def format_number_with_thousands(value: Int, separator: String = ",") -> String:
    """Formatea un entero agrupando los millares con `separator`.

    Ejemplo: 1234567 -> "1,234,567"; -42 -> "-42".

    Args:
        value: Entero a formatear.
        separator: Cadena usada como separador de millares (por defecto ",").

    Returns:
        El número formateado como String.
    """
    var neg = value < 0
    var n = value
    if neg:
        n = -n
    var digits = String(n)
    var dl = digits.byte_length()
    var out = String("")
    var count = 0
    var i = dl - 1
    while i >= 0:
        var digit = String(digits[byte=i])  # temporal para evitar aliasing
        out = digit + out
        count += 1
        if count % 3 == 0 and i > 0:
            out = separator + out
        i -= 1
    if neg:
        out = "-" + out
    return out


# -----------------------------------------------------------------------------
# CatalogLoader — Cargador mejorado de catálogos
# -----------------------------------------------------------------------------


from std.collections import Dict, List
from std.pathlib import Path


# Avoid import cycle: these will be imported at usage time


# -----------------------------------------------------------------------------
# DynamicI18n — Descubrimiento y recarga dinámica mejorados
# -----------------------------------------------------------------------------


def parse_catalog_filename(path: String) -> CatalogSource:
    """Extrae entity, locale y formato del nombre `[entity].[locale].yaml|ini`.

    Args:
        path: Ruta (o nombre) del archivo de catálogo.

    Returns:
        CatalogSource; con entity/locale vacíos si el nombre no coincide.
    """
    var last = -1
    var i = 0
    while i < path.byte_length():
        if path[byte=i] == "/":
            last = i
        i += 1
    var name = path
    if last >= 0:
        name = String(path[byte = last + 1 : path.byte_length()])
    var parts = name.split(".")
    if len(parts) < 3:
        return CatalogSource("", "", path, "")
    var entity = String(parts[0])
    var locale = String(parts[1])
    var fmt = String(parts[len(parts) - 1])
    return CatalogSource(entity, locale, path, fmt)


def discover_supported_locales(
    base_dir: String,
) raises -> Dict[String, List[String]]:
    """Descubre los locales soportados por cada entidad en `base_dir`.

    Args:
        base_dir: Directorio con archivos `[entity].[locale].yaml|ini`.

    Returns:
        Dict: entidad -> lista ordenada de locales.
    """
    var result = Dict[String, List[String]]()
    var loader = CatalogLoader(base_dir)
    var sources = loader.discover()
    for src in sources:
        if src.entity.byte_length() == 0:
            continue
        var lst = result.get(src.entity, List[String]())
        if not _contains(lst, src.locale):
            lst.append(src.locale)
        result[src.entity] = lst^
    # Ordenar determinísticamente los locales de cada entidad.
    var keys = List[String]()
    for entry in result.items():
        keys.append(entry.key)
    _sort(keys)
    for k in keys:
        var lst = result[k].copy()
        _sort(lst)
        result[k] = lst^
    return result^


def _contains(items: List[String], value: String) -> Bool:
    """True si `value` está en `items`."""
    for item in items:
        if item == value:
            return True
    return False


def _join(items: List[String], sep: String) -> String:
    """Une los elementos de `items` con `sep`."""
    var out = String("")
    for idx in range(len(items)):
        if idx > 0:
            out += sep
        out += items[idx]
    return out


def normalize_locale_string(locale: String) -> String:
    """Normaliza una etiqueta de locale a "ll" o "ll_CC" (via locale_detector)."""
    var norm: NormalizedLocale = normalize_locale(locale)
    return String(norm)


def get_i18n_config(registry: LocaleRegistry) -> Dict[String, String]:
    """Deriva la configuración i18n a partir del registro de catálogos.

    Los idiomas y regiones soportados se obtienen de los locales cargados y
    se devuelven ordenados (determinista).

    Args:
        registry: Registro de catálogos ya poblado.

    Returns:
        Diccionario de configuración (clave -> valor).
    """
    var langs = List[String]()
    var regions = List[String]()
    for entry in registry.catalogs.items():
        for le in entry.value.items():
            var loc = le.key
            var base = base_language(loc)
            if base.byte_length() > 0 and not _contains(langs, base):
                langs.append(base)
            var us = loc.find("_")
            if us >= 0:
                var region = String(loc[byte = us + 1 : loc.byte_length()])
                if region.byte_length() > 0 and not _contains(regions, region):
                    regions.append(region)
    _sort(langs)
    _sort(regions)

    var config = Dict[String, String]()
    config["enabled"] = "true"
    config["default_locale"] = "en_US"
    config["fallback_locale"] = "en_US"
    config["supported_languages"] = _join(langs, ",")
    config["supported_regions"] = _join(regions, ",")
    config["cache_enabled"] = "true"
    return config^


def reload_catalogs(
    mut registry: LocaleRegistry, base_dir: String, entity_filter: String = ""
) raises:
    """Recarga los catálogos desde disco en el mismo registro (hot-reload).

    Descarta el contenido actual y vuelve a descubrir/cargar desde `base_dir`.

    Args:
        registry: Registro a vaciar y repoblar.
        base_dir: Directorio con los catálogos.
        entity_filter: Si no es vacío, sólo carga esa entidad.
    """
    registry = LocaleRegistry()
    var loader = CatalogLoader(base_dir, entity_filter)
    loader.load_all(registry)


# -----------------------------------------------------------------------------
# I18nContext — Motor de internacionalización completo
# -----------------------------------------------------------------------------


from src.i18n.locale import validate_icu_message_comptime
from src.i18n.catalogs import CatalogLoader, LocaleRegistry, CatalogSource
from src.i18n.plural import get_plural_form
from src.i18n.icu import (
    IcuToken,
    parse_icu_string,
    icu_valid,
    validate_icu_message_comptime,
)


# Avoid import cycle issues - these are lazy-loaded


# Internal utilities (not exported)


def _is_numeric(s: String) -> Bool:
    """True si `s` representa un entero (dígitos con signo opcional)."""
    var has_digit = False
    for b in s.as_bytes():
        if b == 45:  # '-'
            continue
        if b >= 48 and b <= 57:  # '0'..'9'
            has_digit = True
        else:
            return False
    return has_digit


def _to_int(s: String) -> Int:
    """Convierte dígitos (con signo opcional) a Int; 0 si no hay dígitos."""
    var n = 0
    var neg = False
    for b in s.as_bytes():
        if b == 45:  # '-'
            neg = True
        elif b >= 48 and b <= 57:
            n = n * 10 + (Int(b) - 48)
    if neg:
        return -n
    return n


def _find_top_comma(s: String) -> Int:
    """Índice de byte de la primera coma a profundidad de llaves 0, o -1.

    Escanea sobre `as_bytes()` para tolerar texto multibyte; los
    delimitadores ASCII garantizan índices en frontera de codepoint.
    """
    var bs = s.as_bytes()
    var depth = 0
    var n = s.byte_length()
    var i = 0
    while i < n:
        var c = bs[i]
        if c == 123:  # '{'
            depth += 1
        elif c == 125:  # '}'
            depth -= 1
        elif c == 44 and depth == 0:  # ','
            return i
        i += 1
    return -1


def _selector_tail(inner: String) -> String:
    """Devuelve las opciones de un selector: "name, plural, <opciones>" -> "<opciones>."""
    var c1 = _find_top_comma(inner)
    if c1 < 0:
        return String("")
    var rest = String(inner[byte = c1 + 1 : inner.byte_length()])
    var c2 = _find_top_comma(rest)
    if c2 < 0:
        return String("")
    return String(rest[byte = c2 + 1 : rest.byte_length()]


def _parse_selector_options(tail: String) -> List[Tuple[String, String]]:
    """Parsea "one {..} other {..}" -> [(clave, cuerpo), ...] (orden original).

    Escanea sobre `as_bytes()` para tolerar cuerpos multibyte; los cortes en
    claves/cuerpos caen siempre en delimitadores ASCII ('{', '}', espacios).
    """
    var opts = List[Tuple[String, String]]()
    var tail_bytes = tail.as_bytes()
    var n = tail.byte_length()
    var i = 0
    while i < n:
        if _is_space_byte_branch(tail, i):
            i += 1
            continue
        # Leer la clave de la opción hasta espacio o '{'.
        var ks = i
        while i < n:
            var c = tail_bytes[i]
            if _is_space_byte_branch(tail, i) or c == 123:  # '{'
                break
            i += 1
        var key = String(tail[byte=ks:i])
        while i < n and _is_space_byte_branch(tail, i):
            i += 1
        if i < n and tail_bytes[i] == 123:  # '{'
            var depth = 1
            var body_start = i + 1
            var j = i + 1
            while j < n and depth > 0:
                var cj = tail_bytes[j]
                if cj == 123:  # '{'
                    depth += 1
                elif cj == 125:  # '}'
                    depth -= 1
                j += 1
            var body = String(tail[byte = body_start : j - 1])
            opts.append((key, body))
            i = j
        else:
            break
    return opts^


def _is_space_byte_branch(s: String, i: Int) -> Bool:
    """True si el byte en la posición `i` de `s` es un espacio en blanco."""
    var c = s.as_bytes()[i]
    return c == 32 or c == 10 or c == 9 or c == 13  # ' ' '\n' '\t' '\r'


def _replace_hash(s: String, value: String) -> String:
    """Sustituye '#' por `value` (marcador de número de ICU plural)."""
    var parts = s.split("#")
    var out = String("")
    for idx in range(len(parts)):
        if idx > 0:
            out += value
        out += parts[idx]
    return out


# -----------------------------------------------------------------------------
# Formateo ICU mejorado
# -----------------------------------------------------------------------------


def _resolve_selector(
    tok: IcuToken, params: Dict[String, String], locale: String
) -> String:
    """Resuelve un token plural/select/selectordinal con los parámetros dados."""
    var sel = params.get(tok.name, "")
    if sel.byte_length() == 0:
        return "{" + tok.raw + "}"
    var opts = _parse_selector_options(_selector_tail(tok.raw))
    var chosen = String("")
    var other = String("")
    for pair in opts:
        var key = pair[0]
        if key == "other":
            other = pair[1]
        if key == sel:
            chosen = pair[1]
        if (
            key.startswith("=")
            and _is_numeric(sel)
            and _to_int(key) == _to_int(sel)
        ):
            chosen = pair[1]
    # Para plural/selectordinal, resolver también por categoría CLDR.
    if chosen.byte_length() == 0 and (
        tok.kind == "plural" or tok.kind == "selectordinal"
    ):
        if _is_numeric(sel):
            var form = get_plural_form(_to_int(sel), locale)
            for pair in opts:
                if pair[0] == form:
                    chosen = pair[1]
                    break
    var body = chosen
    if body.byte_length() == 0:
        body = other
    if body.byte_length() == 0:
        return "{" + tok.raw + "}"
    var rendered = _eval_message(body, params, locale)
    if tok.kind == "plural" or tok.kind == "selectordinal":
        rendered = _replace_hash(rendered, sel)
    return rendered


def _eval_message(
    message: String, params: Dict[String, String], locale: String
) -> String:
    """Evalúa recursivamente un mensaje ICU."""
    var parsed = parse_icu_string(message)
    var out = String("")
    for tok in parsed.tokens:
        if tok.kind == "text":
            out += tok.raw
        elif tok.kind == "argument":
            var v = params.get(tok.name, "")
            if v.byte_length() > 0:
                out += v
            else:
                out += "{" + tok.name + "}"
        else:
            out += _resolve_selector(tok, params, locale)
    return out


def format_message(
    message: String, params: Dict[String, String], locale: String = "en_US"
) -> String:
    """Formatea un mensaje ICU con los parámetros dados.

    Soporta placeholders simples ({name}), plurales ({count, plural, ...}),
    select / selectordinal ({x, select, ...}) y el marcador '#' de plural.

    Args:
        message: Mensaje ICU.
        params: Parámetros (nombre -> valor textual).
        locale: Locale para las reglas plurales (por defecto "en_US").

    Returns:
        El mensaje formateado. Los placeholders sin valor se conservan tal cual.
    """
    if message.find("{") < 0:
        return message
    return _eval_message(message, params, locale)


def icu_valid(message: String) -> Bool:
    """Valida un mensaje ICU (llaves balanceadas y sin marcadores vacíos)."""
    return (
        validate_icu_message_comptime(message)
        and parse_icu_string(message).valid
    )


# -----------------------------------------------------------------------------
# I18nContext — Contexto de internacionalización completo
# -----------------------------------------------------------------------------


struct I18nContext(Movable):
    """Contexto i18n: registra los catálogos una vez y los reutiliza.

    Es el reemplazo funcional del estado global de procesos: el llamador
    construye un único contexto por aplicación/entidad.
    """

    var registry: LocaleRegistry
    var entity: String
    var default_locale: String
    var base_dir: String

    def __init__(
        out self,
        base_dir: String,
        entity: String = "_app",
        default_locale: String = "en_US",
    ) raises:
        """Descubre y carga los catálogos de `entity` desde `base_dir` (una vez).

        Args:
            base_dir: Directorio con los archivos `[entity].[locale].yaml|ini`.
            entity: Entidad cuyos catálogos se cargan (p. ej. "cartesian").
            default_locale: Locale de respaldo cuando la traducción no existe.
        """
        self.base_dir = base_dir
        self.entity = entity
        self.default_locale = default_locale
        self.registry = LocaleRegistry()
        self._load()

    def _load(mut self) raises:
        """Carga (o recarga) los catálogos y fija el locale por defecto."""
        var loader = CatalogLoader(self.base_dir, self.entity)
        loader.load_all(self.registry)
        if self.default_locale.byte_length() > 0:
            self.registry.default_locales[self.entity] = self.default_locale

    def reload(mut self) raises:
        """Recarga los catálogos desde disco (soporte de hot-reload)."""
        self.registry = LocaleRegistry()
        self._load()

    def _resolve(self, key: String, locale: String) -> String:
        """Busca `key` aplicando la cadena de fallback; "" si no existe."""
        var loc = locale
        if loc.byte_length() == 0:
            loc = self.default_locale
        return lookup_message(self.registry, self.entity, loc, key)

    def t(
        self,
        key: String,
        locale: String = "",
        params: Dict[String, String] = Dict[String, String](),
    ) -> String:
        """Traduce `key` en `locale` con fallback y formatea `params`.

        Devuelve la clave original si no hay traducción disponible.
        """
        var loc = locale
        if loc.byte_length() == 0:
            loc = self.default_locale
        var value = self._resolve(key, loc)
        if value.byte_length() == 0:
            return key
        return format_message(value, params, loc)

    def t_plural(
        self,
        key: String,
        count: Int,
        locale: String = "",
        params: Dict[String, String] = Dict[String, String](),
    ) -> String:
        """Traduce un mensaje con plural.

        Primero intenta un mensaje ICU plural en `key`; si no existe, busca
        la clave `<key>_<forma_plural>` (p. ej. `items_one` / `items_other`).
        """
        var loc = locale
        if loc.byte_length() == 0:
            loc = self.default_locale
        var value = self._resolve(key, loc)
        if value.byte_length() == 0:
            var form = get_plural_form(count, loc)
            value = self._resolve(key + "_" + form, loc)
        if value.byte_length() == 0:
            return key
        var p = params.copy()
        p["count"] = String(count)
        p["n"] = String(count)
        var parsed = parse_icu_string(value)
        for tok in parsed.tokens:
            if tok.kind == "plural" or tok.kind == "selectordinal":
                p[tok.name] = String(count)
        return format_message(value, p, loc)

    def t_select(
        self,
        key: String,
        locale: String = "",
        params: Dict[String, String] = Dict[String, String](),
    ) -> String:
        """Traduce un mensaje select (busca `key` y luego `key.select`)."""
        var loc = locale
        if loc.byte_length() == 0:
            loc = self.default_locale
        var value = self._resolve(key, loc)
        if value.byte_length() == 0:
            value = self._resolve(key + ".select", loc)
        if value.byte_length() == 0:
            return key
        return format_message(value, params, loc)

    def t_selectordinal(
        self,
        key: String,
        locale: String = "",
        params: Dict[String, String] = Dict[String, String](),
    ) -> String:
        """Traduce un mensaje selectordinal (busca `key` y luego `key.selectordinal`)."""
        var loc = locale
        if loc.byte_length() == 0:
            loc = self.default_locale
        var value = self._resolve(key, loc)
        if value.byte_length() == 0:
            value = self._resolve(key + ".selectordinal", loc)
        if value.byte_length() == 0:
            return key
        return format_message(value, params, loc)

    def t_attribute(
        self,
        key: String,
        locale: String = "",
        params: Dict[String, String] = Dict[String, String](),
    ) -> String:
        """Traduce un atributo (p. ej. ".label"). Devuelve la clave si falta."""
        var loc = locale
        if loc.byte_length() == 0:
            loc = self.default_locale
        var value = self._resolve(key, loc)
        if value.byte_length() == 0:
            return key
        return format_message(value, params, loc)

    def t_term(self, key: String) -> String:
        """Devuelve un término de marca sin traducir (los términos no se localizan)."""
        return key


# -----------------------------------------------------------------------------
# Re-exports y API pública
# -----------------------------------------------------------------------------


# API pública de i18n - re-exports from submodules
public API i18n_locale
    /// Módulo de detección y normalización de locales
    locale

public API i18n_catalogs
    /// Módulo de cargador y registro de catálogos
    catalogs

public API i18n_dynamic
    /// Módulo de descubrimiento y recarga dinámica
    dynamic

public API i18n_icu
    /// Módulo de parser y validación ICU
    icu

public API i18n_plural
    /// Módulo de reglas de pluralización
    plural

public API i18n_api
    /// Contexto i18n principal y funciones de traducción
    api