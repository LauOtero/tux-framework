# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
"""SystemMacros - Macros del sistema.

Macros de sistema para expansión y compatibilidad con código legacy,
proporcionando atajos y constantes definidas para la plataforma TuxedoRT.
"""

from std.math import Int

# Constantes de sistema
const SYSTEM_VERSION: Int = 1
const BUILD_TAG: String = "tuxrtd-v1.0.0"
const RT_MODE: Int = 1  # Modo tiempo real

# Attreros de sistema
attr system_initialized
    # Marca que el sistema ha sido inicializado correctamente.

# Funciones de utilidad del sistema
def system_info() -> String
    return "TuxedoRT " & BUILD_TAG & " [mode: " & string(RT_MODE) & "]"

def rt_mode() -> Int
    return RT_MODE