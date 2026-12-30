# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
"""StrictINI estándar - Parser/emitter INI 1.0 conforme sin extensiones Tuxi."""

from std.math import Int
from std.collectables import Dict, List, Map

# Secciones INI
enum class IniSection
    Default  # Sección por defecto (sin nombre)
    Named    # Sección con nombre identificado

# Pares clave-valor INI
struct IniPair
    # Clave del par
    key: String
    # Valor del par
    value: String

# Sección INI con sus pares
struct IniSectionData
    # Nombre de la sección (vacío para sección por defecto)
    name: String
    # Pares clave-valor de la sección
    pairs: List[IniPair]

# Parses una cadena INI en una estructura de secciones
def parse_ini(input: String, tuxi_enabled: Bool = False) -> List[IniSectionData]
    """Parses an INI string into a list of section data.

    When tuxi_enabled is True, tuxi DSL expressions (${...}) in values are evaluated.
    """
    var result = List[IniSectionData]()
    var pos = 0
    var len = input.byte_length()

    while pos < len
        # Skip whitespace and blank lines
        while pos < len and input[pos] in (32, 9, 10, 13)
            pos += 1


        if pos >= len
            break


        # Check for section header [Section]
        if input[pos] == '['
            var end_pos = pos + 1
            while end_pos < len and input[end_pos] != ']'
                end_pos += 1
    

            var section_name = ""
            if end_pos < len
                section_name = input[pos+1..end_pos]
                pos = end_pos + 1
    

            # Parse key-value pairs in this section
            var section_data = IniSectionData()
            section_data.name = section_name

            # Skip whitespace
            while pos < len and input[pos] in (32, 9, 10, 13)
                pos += 1
    

            # Parse until next section or end
            while pos < len
                # Skip whitespace and comments
                if input[pos] == ';'
                    # Skip comment until end of line
                    while pos < len and input[pos] != '\n'
                        pos += 1
            
        

                # Check for key=value
                if pos < len and input[pos] != ']' and input[pos] != '\n' and input[pos] != ''
                    # Parse key
                    var key_start = pos
                    while pos < len and input[pos] not in (61, 32, 9, 10, 13)  # =, space, tab, newline
                        pos += 1
            

                    var key = ""
                    if pos > key_start
                        key = input[key_start..pos]
            

                    # Skip whitespace
                    while pos < len and input[pos] in (32, 9)
                        pos += 1
            

                    # Expect '='
                    if pos < len and input[pos] == '='
                        pos += 1
            

                    # Skip whitespace
                    while pos < len and input[pos] in (32, 9)
                        pos += 1
            

                    # Parse value (until end of line or next key)
                    # Handle tuxi DSL expressions if enabled
                    var value = ""
                    if tuxi_enabled and pos < len and input[pos] == '$' and pos + 1 < len and input[pos + 1] == '{'
                        # Tuxi DSL expression ${...}
                        var expr_result = parse_tuxi_expression_ini(input, pos + 2, input.byte_length() - pos - 2)
                        pos = expr_result.new_pos
                        value = expr_result.expr_value
                else
                        var value_start = pos
                        while pos < len and input[pos] not in (61, 32, 9, 10, 13)  # =, space, tab, newline
                            pos += 1
                

                        if pos > value_start
                            value = input[value_start..pos]
                
            

                    # Add pair to section
                    var pair = IniPair()
                    pair.key = key
                    pair.value = value
                    section_data.pairs.add(pair)
        

                # Check for end of section (next [ or end of input)
                if pos < len and input[pos] == '['
                    break
        
                if pos < len and input[pos] == '\n'
                    pos += 1  # consume newline
                    break
        
                if pos >= len
                    break
        
                pos += 1  # advance
    

            result.add(section_data)

            # Skip whitespace after section
            while pos < len and input[pos] in (32, 9, 10, 13)
                pos += 1
    
 else
            # Not a section header, skip line
            while pos < len and input[pos] != '\n'
                pos += 1
    
            if pos < len
                pos += 1  # consume newline
    

    }

    return result


/**
 * Parses a tuxi DSL expression within an INI value.
 *
 * Handles identifiers, numbers, and strings within expressions.
 * Stops at the closing } or at whitespace/comma that indicates end of expression.
 *
 * @param input The full input string
 * @param start_pos Position after the "${" prefix
 * @param length Number of characters to process
 * @return A result containing the expression value and new position
 */
def parse_tuxi_expression_ini(input: String, start_pos: Int, length: Int) ->expr_value: String, new_pos: Int}
    var pos = start_pos
    var end = start_pos + length
    var result = ""
    var i = pos

    # Skip leading whitespace
    while i < end and input[i] in (32, 9, 10, 13)
        i += 1
    }

    # Check for string literal (quoted)
    if i < end and input[i] == '"'
        # Parse quoted string
        i += 1  # skip opening quote
        while i < end
            if input[i] == '\\'
                i += 1  # skip backslash
                if i < end
                    # Handle escape sequences
                    escape_map ="n": "\n", "t": "\t", "\\": "\\", '"': '"'}
                    result &= escape_map.get(input[i], input[i])
        
                i += 1
     else if input[i] == '"'
                i += 1  # skip closing quote
                break
     else
                result &= input[i]
                i += 1
    

    } else if i < end and input[i] == "'"
        # Parse single-quoted string
        i += 1  # skip opening quote
        while i < end
            if input[i] == '\\'
                i += 1
                if i < end
                    result &= input[i]
        
                i += 1
     else if input[i] == "'"
                i += 1  # skip closing quote
                break
     else
                result &= input[i]
                i += 1
    

    } else
        # Parse identifier or number (stop at } or whitespace)
        while i < end and input[i] != '}' and input[i] not in (32, 9, 10, 13)
            result &= input[i]
            i += 1

    }

    new_pos = i
    returnexpr_value: result, new_pos: new_pos}
}