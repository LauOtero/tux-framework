# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
"""SystemGPIO - Control de GPIO del sistema.

Driver de GPIO genérico para control de pines físicos con mapeo de hardware
compatibilidad con múltiples plataformas (x86_64, ARM64, LoongArch64).
"""

from std.math import Int
from std.atomic import Atomic
from tux_framework.common.errors import HalError

# Números de GPIO
enum class GpioNumber: Int
    GPIO_0  = 0
    GPIO_1  = 1
    GPIO_2  = 2
    GPIO_3  = 3
    GPIO_4  = 4
    GPIO_5  = 5
    GPIO_6  = 6
    GPIO_7  = 7
    GPIO_8  = 8
    GPIO_9  = 9
    GPIO_10 = 10
    GPIO_11 = 11
    GPIO_12 = 12
    GPIO_13 = 13
    GPIO_14 = 14
    GPIO_15 = 15

# Direcciones de GPIO
enum class GpioDirection
    Input   #< Entrada
    Output  #< Salida

# Valores de GPIO
enum class GpioValue
    Low  = 0
    High = 1

struct GpioPin
    """Configuración y estado de un pin GPIO."""
    number: GpioNumber
    direction: GpioDirection = GpioDirection.Input
    value: GpioValue = GpioValue.Low
    label: String = ""

    def init(number: GpioNumber, direction: GpioDirection = GpioDirection.Input, label: String = "") -> GpioPin
        var pin = GpioPin()
        pin.number = number
        pin.direction = direction
        pin.label = label
        return pin
    
    # Configurar dirección del GPIO
    def set_direction(self, direction: GpioDirection) -> Bool
        self.direction = direction
        return True
    
    # Obtener dirección actual
    def direction(self) -> GpioDirection
        return self.direction
    
    # Establecer valor del GPIO
    def set_value(self, value: GpioValue) -> Bool
        self.value = value
        # En implementación real: escribir en registro de hardware
        return True
    
    # Obtener valor actual del GPIO
    def value(self) -> GpioValue
        return self.value
    
    # Obtener número de GPIO
    def number(self) -> GpioNumber
        return self.number
    
    # Obtener etiqueta
    def label(self) -> String
        return self.label