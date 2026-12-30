# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
"""PluralRules — Pluralización y formateo numérico para i18n (Mojo 1.3).

Implementa las reglas de pluralización CLDR/ICU para un conjunto de
locales y utilidades de formateo numérico (agrupación de millares).

Reglas soportadas (al menos): en_US, es_ES, fr_FR, ru_RU, pl_PL, zh_CN.

API principal:
- get_plural_form(count, locale) -> "zero"|"one"|"two"|"few"|"many"|"other"
- format_number(value)                      entero a texto
- format_number_with_thousands(value)       entero a texto con separador de miles

No usa variables globales (no soportadas en Mojo 1.3).
"""

from src.i18n.locale import base_language, Copyable, Movable, Writable


# -----------------------------------------------------------------------------
# Reglas de pluralización por idioma (CLDR)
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
    - Usa base_language() para extraer el idioma base
    - Las comprobaciones de idioma son deterministas y pueden ser evaluadas
      en comptime cuando el locale es conocido en compilación
    """
    var n = count
    if n < 0:
        n = -n
    var lang = base_language(locale)
    # Idiomas sin distinción de plural: siempre "other".
    # Estas comparaciones son deterministas y pueden ser evaluadas en comptime
    # cuando el locale es conocido en compilación (usando comptime if).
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


# -----------------------------------------------------------------------------
# Comp-time evaluable wrapper para get_plural_form
# -----------------------------------------------------------------------------
comptime def get_plural_form_comptime(count: Int, locale: String) -> String:
    """Versión comp-time evaluable de get_plural_form.

    Puede usarse en contextos de compilación como:
    - Tamaños de Array[T, N]
    - Valores de enum
    - Flags de decisión de ruta de código
    """
    var n = count
    if n < 0:
        n = -n
    var lang = base_language(locale)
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
        if n == 0 or n == 1:
            return "one"
        return "other"
    if n == 1:
        return "one"
    return "other"


# -----------------------------------------------------------------------------
# Formateo numérico
# -----------------------------------------------------------------------------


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