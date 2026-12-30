# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
"""StrictYAML estándar - Emisor YAML 1.2 conforme sin extensiones Tuxi."""

from std.math import Int
from std.collectables import Dict, List, Map

# Estilo de emisión YAML
enum class YamlEmitStyle
    Plain   #< Sin comillas (valor simple)
    Double  #< Comillas dobles
    Single  #< Comillas simples
    Literal #< Bloque literal (preserva saltos de línea)
    Folded  #< Bloque plegado (los saltos de línea se convierten en espacios)

struct YamlPair
    # Par clave-valor YAML
    key: String
    value: String

# Emite un nodo YAML a cadena de caracteres
def emit_mapping(pairs: List[YamlPair], indent: Int = 0) -> String
    var result = ""
    var pad = "  "  # indent de 2 espacios
    for pair in pairs {
        result &= pad * indent
        result &= pair.key
        result &= ": "
        result &= pair.value
        result &= "\n"
    }
    return result

# Emite una secuencia YAML
def emit_sequence(items: List[String], indent: Int = 0) -> String
    var result = ""
    var pad = "  "
    for item in items {
        result &= pad * indent
        result &= "- "
        result &= item
        result &= "\n"
    }
    return result

# Emite un escalar YAML respetando el estilo
def emit_scalar(value: String, style: YamlEmitStyle = YamlEmitStyle.Plain) -> String
    var result = value
    match (style) {
        case (YamlEmitStyle.Double) => result = "\"" & value & "\""
        case (YamlEmitStyle.Single) => result = "'" & value & "'"
        case _ => ;;  # Plain: sin comillas
    }
    return result