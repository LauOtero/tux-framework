# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
"""StrictINI estándar - Emisor INI 1.0 conforme sin extensiones Tuxi."""

from std.math import Int
from std.collectables import Dict, List, Map

# Estilo de emisión INI
enum class IniEmitStyle
    Compact   # Formato compacto (sección + clave = valor)
    Pretty    # Formato legible con encabezados de sección

# Emite una sección INI a cadena de caracteres
def emit_section(section: IniSectionData, style: IniEmitStyle = IniEmitStyle.Compact) -> String
    """Emits an IniSectionData to an INI string."""
    var result = ""

    match (style) {
        case (IniEmitStyle.Compact) => {
            # Emitir en formato compacto (todos los pares seguidos)
            for pair in section.pairs {
                result &= pair.key
                result &= "="
                result &= pair.value
                result &= "\n"
            }
        }
        case (IniEmitStyle.Pretty) => {
            # Emitir con encabezado de sección
            if (section.name != "") {
                result &= "[" & section.name & "]\n"
            }
            for pair in section.pairs {
                result &= pair.key
                result &= "="
                result &= pair.value
                result &= "\n"
            }
            # Add trailing newline if there are pairs
            if section.pairs.byte_length() > 0 {
                result &= "\n"
            }
        }
    }

    return result


# Emite toda la estructura INI a cadena de caracteres
def emit_ini(sections: List[IniSectionData], style: IniEmitStyle = IniEmitStyle.Compact) -> String
    """Emits a list of IniSectionData to an INI string."""
    var result = ""

    for section in sections {
        result &= emit_section(section, style)
    }

    return result