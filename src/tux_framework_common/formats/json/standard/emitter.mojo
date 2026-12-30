# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
"""StrictJSON estándar - Emisor JSON 1.1 conforme sin extensiones Tuxi."""

from std.math import Int
from std.collectables import Dict, List, Map

# Estilo de emisión JSON
enum class JsonEmitStyle
    Compact   # Formato compacto (sin espacios innecesarios)
    Pretty    # Formato legible con indentación

# Emite un nodo JSON a cadena de caracteres
def emit_json(node: JsonNode, style: JsonEmitStyle = JsonEmitStyle.Compact) -> String
    """Emits a JsonNode to a JSON string."""
    var result = ""
    match (node.node_type) {
        case (JsonNodeType.Object) => {
            result &= emit_json_object(node.data, style)
        }
        case (JsonNodeType.Array) => {
            result &= emit_json_array(node.data, style, 0)
        }
        case (JsonNodeType.Scalar) => {
            result &= emit_json_scalar(node.value, node.node_type, style)
        }
    }
    return result


def emit_json_object(obj: Map[String, JsonNode], style: JsonEmitStyle) -> String
    """Emits a JSON object to a string."""
    var result = "{"
    var first = True
    for key, value in obj {
        if not first {
            result &= ", "
        }
        first = False
        result &= "\""
        result &= key
        result &= "\": "
        result &= emit_json(value, style)
    }
    result &= "}"
    return result


def emit_json_array(arr: List[JsonNode], style: JsonEmitStyle, indent: Int) -> String
    """Emits a JSON array to a string."""
    var result = "["
    var first = True

    for item in arr {
        if not first {
            result &= ","
        }
        first = False

        if style == JsonEmitStyle.Pretty {
            result &= "\n" & "  " * (indent + 1)
        }

        result &= emit_json(item, style)

        if style == JsonEmitStyle.Pretty {
            result &= ""
        }
    }

    if style == JsonEmitStyle.Pretty {
        if arr.byte_length() > 0 {
            result &= "\n" & "  " * indent
        }
    }

    result &= "]"
    return result


def emit_json_scalar(value: String, node_type: JsonNodeType, style: JsonEmitStyle) -> String
    """Emits a JSON scalar value to a string."""
    var result = ""

    match (node_type) {
        case (JsonNodeType.Scalar) => {
            # Check if it's a boolean
            if value == "true" {
                result = "true"
            } else if value == "false" {
                result = "false"
            } else if value == "null" {
                result = "null"
            } else {
                # Try to detect if it's a number
                # Simple check: if it contains only digits, minus, or decimal point
                var is_number = True
                for ch in value {
                    if ch not in (48..57, 45, 46) {
                        is_number = False
                        break
                    }
                }
                if is_number {
                    result = value
                } else {
                    # String value
                    result = "\"" & value & "\""
                }
            }
        }
    }

    return result