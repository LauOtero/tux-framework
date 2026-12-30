# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
"""StrictYAML estándar - Parser/emitter YAML 1.2 conforme sin extensiones Tuxi."""

from std.math import Int
from std.collectables import Dict, List, Map

# Niveles de anidación YAML
enum class YamlNodeType
    Mapping  #< Mapeo clave-valor
    Sequence #< Secuencia ordenada
    Scalar   #< Valor escalar (string, integer, float, boolean, null)

struct YamlScalar
    """Valor escalar YAML."""
    value: String
    node_type: YamlNodeType = YamlNodeType.Scalar
    style: String = ""  # Estilo de comillas: "", '"', '|', '>', etc.

    # Verifica si el escalar es nulo
    def is_null() -> Bool
        return self.value == ""

    # Obtiene el valor como entero si es posible
    def as_int() -> Optional[Int]
        return switch (self.value) {
            "" -> None
            _ -> try ParseInt(self.value)
        }

    # Obtiene el valor como booleano si es posible
    def as_bool() -> Bool
        return switch (self.value) {
            "true" -> True
            "false" -> False
            _ -> False
        }

# YAML node structure - holds a scalar value and type
struct YamlNode
    node_type: YamlNodeType
    data: YamlScalar

# Parses a YAML string into a YamlNode structure.
def parse_yaml(input: String, tuxi_enabled: Bool = False) -> YamlNode
    """Parses a YAML string into a YamlNode structure.

    When tuxi_enabled is True, tuxi DSL expressions (${...}) in values are evaluated.
    """
    var result = YamlNode(node_type: YamlNodeType.Scalar, data: YamlScalar(value: ""))
    var pos = 0
    var len = input.byte_length()

    # Skip leading whitespace
    while pos < len and input[pos] in (32, 9, 10, 13) {
        pos += 1
    }

    if pos >= len {
        result.node_type = YamlNodeType.Mapping
        result.data = YamlScalar(value: "")
        return result
    }

    # Determine node type based on first character
    var ch = input[pos]

    if ch == '{' {
        result.node_type = YamlNodeType.Mapping
        result.data = YamlScalar(value: "")
        pos += 1
        # Parse simple mapping - collect key-value pairs
        var map_data = ""
        while pos < input.byte_length() and input[pos] != '}' {
            # Skip whitespace
            while pos < input.byte_length() and input[pos] in (32, 9, 10, 13) {
                pos += 1
            }
            if pos >= input.byte_length() { break }
            # Parse key (simple string until : or end)
            if input[pos] == '"' {
                var key_scalar = parse_yaml_string(input, pos)
                pos += key_scalar.byte_length() + 2
                # Skip whitespace and expect :
                while pos < input.byte_length() and input[pos] in (32, 9, 10, 13) {
                    pos += 1
                }
                if pos < input.byte_length() and input[pos] == ':' {
                    pos += 1
                }
                # Parse value
                var val_result = parse_yaml_value_simple(input, pos, tuxi_enabled)
                pos = val_result.pos
                map_data &= key_scalar.value & "=" & val_result.value & ","
            } else {
                break
            }
        }
        result.data.value = map_data
    } else if ch == '[' {
        result.node_type = YamlNodeType.Sequence
        result.data = YamlScalar(value: "")
        pos += 1
        # Parse simple array
        var arr_data = ""
        while pos < input.byte_length() and input[pos] != ']' {
            # Skip whitespace
            while pos < input.byte_length() and input[pos] in (32, 9, 10, 13) {
                pos += 1
            }
            if pos >= input.byte_length() { break }
            # Parse value (simple scalar)
            var val_result = parse_yaml_value_simple(input, pos, tuxi_enabled)
            pos = val_result.pos
            arr_data &= val_result.value & ","
        }
        result.data.value = arr_data
    } else {
        # Parse scalar value, possibly with tuxi expression
        var val_result = parse_yaml_value_simple(input, pos, tuxi_enabled)
        pos = val_result.pos
        result.data.value = val_result.value
        result.data.node_type = val_result.node_type
        result.data.style = val_result.style
        result.node_type = YamlNodeType.Scalar
    }

    return result


# Simple YAML value parser - returns value and node type info
def parse_yaml_value_simple(input: String, var pos: Int, tuxi_enabled: Bool = False) -> {value: String, node_type: YamlNodeType, style: String, new_pos: Int}
    """Parses a simple YAML value."""
    # Skip whitespace
    while pos < input.byte_length() and input[pos] in (32, 9, 10, 13) {
        pos += 1
    }

    if pos >= input.byte_length() {
        return {value: "", node_type: YamlNodeType.Scalar, style: "", new_pos: pos}
    }

    var ch = input[pos]

    if ch == '"' {
        # Double-quoted string
        var str_val = ""
        var i = pos + 1
        while i < input.byte_length() {
            if input[i] == '\\' {
                i += 1
                if i < input.byte_length() {
                    escape_map = {"n": "\n", "t": "\t", "\\": "\\", '"': '"'}
                    str_val &= escape_map.get(input[i], input[i])
                }
                i += 1
            } else if input[i] == '"' {
                i += 1
                break
            } else {
                str_val &= input[i]
                i += 1
            }
        }
        return {value: str_val, node_type: YamlNodeType.Scalar, style: "\"", new_pos: i}
    } else if ch == "'" {
        # Single-quoted string
        var str_val = ""
        var i = pos + 1
        while i < input.byte_length() {
            if input[i] == '\\' {
                i += 1
                if i < input.byte_length() {
                    str_val &= input[i]
                }
                i += 1
            } else if input[i] == "'" {
                i += 1
                break
            } else {
                str_val &= input[i]
                i += 1
            }
        }
        return {value: str_val, node_type: YamlNodeType.Scalar, style: "'", new_pos: i}
    } else if ch == '$' and tuxi_enabled and pos + 1 < input.byte_length() and input[pos + 1] == '{' {
        # Tuxi DSL expression ${...}
        var expr_result = parse_tuxi_expression_yaml(input, pos + 2, input.byte_length() - pos - 2)
        return {value: expr_result.expr_value, node_type: YamlNodeType.Scalar, style: "", new_pos: expr_result.new_pos}
    } else {
        # Parse plain identifier or number
        var value_start = pos
        while pos < input.byte_length() and input[pos] not in (32, 9, 10, 13, ':', '{', '}', '[', ']') {
            pos += 1
        }
        var value = input[value_start..pos]
        return {value: value, node_type: YamlNodeType.Scalar, style: "", new_pos: pos}
    }


# Parses a YAML string (between quotes)
def parse_yaml_string(input: String, pos: Int) -> YamlScalar
    """Parses a YAML string, returns the scalar."""
    var result = YamlScalar()
    result.node_type = YamlNodeType.Scalar
    # Skip opening quote
    var i = pos + 1
    var str_val = ""

    if i < input.byte_length() and input[i] == '"' {
        # Double-quoted, handle escapes
        i += 1
        while i < input.byte_length() {
            if input[i] == '\\' {
                i += 1
                if i < input.byte_length() {
                    escape_map = {"n": "\n", "t": "\t", "\\": "\\", '"': '"'}
                    str_val &= escape_map.get(input[i], input[i])
                }
                i += 1
            } else if input[i] == '"' {
                i += 1
                break
            } else {
                str_val &= input[i]
                i += 1
            }
        }
    } else if i < input.byte_length() and input[i] == "'" {
        # Single-quoted
        i += 1
        while i < input.byte_length() {
            if input[i] == '\\' {
                i += 1
                if i < input.byte_length() {
                    str_val &= input[i]
                }
                i += 1
            } else if input[i] == "'" {
                i += 1
                break
            } else {
                str_val &= input[i]
                i += 1
            }
        }
    }

    result.value = str_val
    return result


/**
 * Parses a tuxi DSL expression within a YAML value.
 *
 * Handles identifiers, numbers, and strings within expressions.
 * Stops at the closing } or at whitespace that indicates end of expression.
 *
 * @param input The full input string
 * @param start_pos Position after the "${" prefix
 * @param length Number of characters to process
 * @return A result containing the expression value and new position
 */
def parse_tuxi_expression_yaml(input: String, start_pos: Int, length: Int) -> {expr_value: String, new_pos: Int}
    var pos = start_pos
    var end = start_pos + length
    var result = ""
    var i = pos

    # Skip leading whitespace
    while i < end and input[i] in (32, 9, 10, 13) {
        i += 1
    }

    # Check for string literal (quoted)
    if i < end and input[i] == '"' {
        # Parse quoted string
        i += 1  # skip opening quote
        while i < end {
            if input[i] == '\\' {
                i += 1  # skip backslash
                if i < end {
                    # Handle escape sequences
                    escape_map = {"n": "\n", "t": "\t", "\\": "\\", '"': '"'}
                    result &= escape_map.get(input[i], input[i])
                }
                i += 1
            } else if input[i] == '"' {
                i += 1  # skip closing quote
                break
            } else {
                result &= input[i]
                i += 1
            }
        }
    } else if i < end and input[i] == "'" {
        # Parse single-quoted string
        i += 1  # skip opening quote
        while i < end {
            if input[i] == '\\' {
                i += 1
                if i < end {
                    result &= input[i]
                }
                i += 1
            } else if input[i] == "'" {
                i += 1  # skip closing quote
                break
            } else {
                result &= input[i]
                i += 1
            }
        }
    } else {
        # Parse identifier or number (stop at whitespace)
        while i < end and input[i] not in (32, 9, 10, 13) {
            result &= input[i]
            i += 1
        }
    }

    new_pos = i
    return {expr_value: result, new_pos: new_pos}
}