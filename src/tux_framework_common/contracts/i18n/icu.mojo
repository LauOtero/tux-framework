# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
"""IcuParser — Parser y validador de mensajes ICU MessageFormat (Mojo 1.3).

Reconoce y clasifica los siguientes elementos de ICU MessageFormat:
- Argumentos simples:        {name}
- Plural:                    {count, plural, one {..} other {..}}
- Select:                    {gender, select, male {..} female {..}}
- Selectordinal:             {pos, selectordinal, one {..} other {..}}

API principal:
- parse_icu_string(message) -> IcuMessage   (tokens + validez)
- icu_valid(message) -> Bool
- extract_arguments(message) -> List[String]
- validate_icu_message_comptime(message) -> Bool   (re-exportada)

No usa variables globales (no soportadas en Mojo 1.3).
"""

from std.collections import List

from src.i18n.locale import validate_icu_message_comptime


# -----------------------------------------------------------------------------
# Tokens y resultado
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


# -----------------------------------------------------------------------------
# Utilidades internas
# -----------------------------------------------------------------------------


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


# -----------------------------------------------------------------------------
# Parser
# -----------------------------------------------------------------------------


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