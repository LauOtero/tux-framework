# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
"""StrictJSON estándar - Parser/emitter JSON 1.1 conforme sin extensiones Tuxi."""

from std.math import Int
from std.collectables import Dict, List, Map

# Tipos de nodos JSON
enum class JsonNodeType
    Object  #< Objeto JSON
    Array   #< Arreglo JSON [ ]
    Scalar  #< Valor escalar (string, integer, float, boolean, null)

struct JsonScalar
    """Valor escalar JSON."""
    value: String
    node_type: JsonNodeType = JsonNodeType.Scalar

    # Verifica si el escalar es null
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

# Parses a JSON string into a JsonNode
def parse_json(input: String, tuxi_enabled: Bool = False) -> JsonNode
    """Parses a JSON string into a JsonNode structure.

    When tuxi_enabled is True, tuxi DSL expressions (${...}) are evaluated.
    """
    var result = JsonNode()
    var pos = 0
    var len = input.byte_length()

    # Skip leading whitespace
    while pos < len and input[pos] in (32, 9, 10, 13)  # space, tab, newline, carriage return
        pos += 1

    if pos >= len
        result.node_type = JsonNodeType.Object
        result.data = Map[String, JsonNode]()
        return result

    # Parse value based on first character
    var ch = input[pos]

    if ch == '{'
        result.node_type = JsonNodeType.Object
        result.data = Map[String, JsonNode]()
        pos += 1
        parse_json_object(input, pos, result.data, tuxi_enabled)
    else if ch == '['
        result.node_type = JsonNodeType.Array
        result.data = List[JsonNode]()
        pos += 1
        parse_json_array(input, pos, result.data, tuxi_enabled)
    else if ch == '"'
        result.node_type = JsonNodeType.Scalar
        result.data = parse_json_string(input, pos)
        pos += result.data.byte_length() + 2  # skip string including quotes
    else if ch == 't' or ch == 'f'
        result.node_type = JsonNodeType.Scalar
        var bool_str = ""
        if ch == 't'
            bool_str = "true"
        else
            bool_str = "false"
        # Consume "true" or "false"
        for i in range(4)
            if pos + i < len
                bool_str[i] = input[pos + i]

        result.value = bool_str
        if bool_str == "true"
            result.node_type = JsonNodeType.Scalar  # will be treated as bool
        else
            result.node_type = JsonNodeType.Scalar

    else if ch == 'n'
        result.node_type = JsonNodeType.Scalar
        result.value = "null"
        # Consume "null"
        for i in range(4)
            if pos + i < len
                result.value[i] = input[pos + i]
        # Parse number
        result.node_type = JsonNodeType.Scalar
        var num_str = ""
        while pos < len and input[pos] in (48..57, 45, 46, 95) {  # digits, minus, underscore
            num_str &= input[pos]
            pos += 1
        }
        result.value = num_str
    }

    return result


def parse_json_object(input: String, var pos: Int, var obj: Map[String, JsonNode], tuxi_enabled: Bool = False) -> Int
    """Parses a JSON object, returns updated position."""
    while pos < input.byte_length() {
        # Skip whitespace
        while pos < input.byte_length() and input[pos] in (32, 9, 10, 13) {
            pos += 1
        }

        if pos >= input.byte_length() or input[pos] == '}' {
            pos += 1
            return pos
        }

        # Parse key (should be a string)
        if input[pos] == '"' {
            var key = parse_json_string(input, pos)
            pos += key.byte_length() + 2  # including quotes

            # Skip whitespace
            while pos < input.byte_length() and input[pos] in (32, 9, 10, 13) {
                pos += 1
            }

            # Expect ':'
            if pos < input.byte_length() and input[pos] == ':' {
                pos += 1
            }

            # Parse value
            var val = parse_json_value(input, pos, tuxi_enabled)
            pos = val.pos
            obj[key.value] = val.node

            # Skip whitespace
            while pos < input.byte_length() and input[pos] in (32, 9, 10, 13) {
                pos += 1
            }

            # Expect ',' or '}'
            if pos < input.byte_length() and input[pos] == ',' {
                pos += 1
            } else if pos < input.byte_length() and input[pos] == '}' {
                pos += 1
                return pos
            }
        } else {
            break
        }
    }
    return pos


def parse_json_array(input: String, var pos: Int, var arr: List[JsonNode], tuxi_enabled: Bool = False) -> Int
    """Parses a JSON array, returns updated position."""
    while pos < input.byte_length() {
        # Skip whitespace
        while pos < input.byte_length() and input[pos] in (32, 9, 10, 13) {
            pos += 1
        }

        if pos >= input.byte_length() or input[pos] == ']' {
            pos += 1
            return pos
        }

        # Parse value
        var val = parse_json_value(input, pos, tuxi_enabled)
        arr.add(val.node)
        pos = val.pos

        # Skip whitespace
        while pos < input.byte_length() and input[pos] in (32, 9, 10, 13) {
            pos += 1
        }

        # Expect ',' or ']'
        if pos < input.byte_length() and input[pos] == ',' {
            pos += 1
        } else if pos < input.byte_length() and input[pos] == ']' {
            pos += 1
            return pos
        } else {
            break
        }
    }
    return pos


def parse_json_value(input: String, var pos: Int, tuxi_enabled: Bool = False) -> {node: JsonNode, pos: Int}
    """Parses a JSON value, returns node and updated position.

    When tuxi_enabled is True, looks for tuxi DSL expressions ${...}.
    """
    # Skip whitespace
    while pos < input.byte_length() and input[pos] in (32, 9, 10, 13) {
        pos += 1
    }

    if pos >= input.byte_length() {
        return {node: JsonNode(), pos: pos}
    }

    var ch = input[pos]

    if ch == '{' {
        var obj = JsonNode()
        obj.node_type = JsonNodeType.Object
        obj.data = Map[String, JsonNode]()
        pos += 1
        parse_json_object(input, pos, obj.data, tuxi_enabled)
        return {node: obj, pos: pos}
    } else if ch == '[' {
        var arr = JsonNode()
        arr.node_type = JsonNodeType.Array
        arr.data = List[JsonNode]()
        pos += 1
        parse_json_array(input, pos, arr.data, tuxi_enabled)
        return {node: arr, pos: pos}
    } else if ch == '"' {
        var scalar = JsonNode()
        scalar.node_type = JsonNodeType.Scalar
        scalar.data = parse_json_string(input, pos)
        pos += scalar.data.byte_length() + 2
        return {node: scalar, pos: pos}
    } else if ch == '$' and tuxi_enabled and pos + 1 < input.byte_length() and input[pos + 1] == '{' {
        # Tuxi DSL expression ${...}
        var expr_result = parse_tuxi_expression(input, pos + 2, input.byte_length() - pos - 2)
        pos = expr_result.new_pos
        var scalar = JsonNode()
        scalar.node_type = JsonNodeType.Scalar
        scalar.data = expr_result.expr_value
        return {node: scalar, pos: pos}
    } else if ch == 't' or ch == 'f' {
        var bool_node = JsonNode()
        bool_node.node_type = JsonNodeType.Scalar
        var bool_str = input[pos..pos+4]  # simplified
        bool_node.value = bool_str
        pos += 4
        return {node: bool_node, pos: pos}
    } else if ch == 'n' {
        var null_node = JsonNode()
        null_node.node_type = JsonNodeType.Scalar
        null_node.value = "null"
        pos += 4
        return {node: null_node, pos: pos}
    } else {
        # Parse number
        var num_str = ""
        while pos < input.byte_length() and input[pos] in (48..57, 45, 46) {
            num_str &= input[pos]
            pos += 1
        }
        var scalar = JsonNode()
        scalar.node_type = JsonNodeType.Scalar
        scalar.value = num_str
        return {node: scalar, pos: pos}
    }


/**
 * Parses a tuxi DSL expression between ${ and }.
 *
 * Handles identifiers, numbers, and strings within expressions.
 *
 * @param input The full input string
 * @param start_pos Position after the "${" prefix
 * @param length Number of characters to process
 * @return A result containing the expression value and new position
 */
def parse_tuxi_expression(input: String, start_pos: Int, length: Int) -> {expr_value: String, new_pos: Int}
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
        # Parse identifier or number
        while i < end and input[i] not in (32, 9, 10, 13, '}', '{') {
            result &= input[i]
            i += 1
        }
    }

    new_pos = i
    return {expr_value: result, new_pos: new_pos}
}