# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
"""SystemThermal - Monitoreo térmico del sistema.

Monitoreo de temperatura de componentes críticos con alertas y políticas
de degradación segura basadas en umbrales configurables.
"""

from std.math import Int, Float64
from std.atomic import Atomic
from tux_framework.common.errors import HalError

# Umbrales térmicos
enum class ThermalThreshold
    NORMAL      = 0
    WARNING     = 1
    CRITICAL    = 2
    SHUTDOWN    = 3

# Lectura de temperatura
struct ThermalReading
    """Lectura actual de temperatura."""
    component: String
    temperature_celsius: Float64
    threshold: ThermalThreshold = ThermalThreshold.NORMAL
    timestamp_ns: Int = 0

# Estado térmico del sistema
struct ThermalState
    """Estado térmico global del sistema."""
    cpu_temp_celsius: Float64 = 0.0
    gpu_temp_celsius: Float64 = 0.0
    motherboard_temp_celsius: Float64 = 0.0
    max_component_temp: Float64 = 0.0
    critical_threshold_celsius: Float64 = 80.0
    warning_threshold_celsius: Float64 = 70.0
    is_critical: Atomic[Bool] = Atomic[Bool](False)
    is_warning: Atomic[Bool] = Atomic[Bool](False)

def init(critical_threshold: Float64 = 80.0, warning_threshold: Float64 = 70.0) -> ThermalState
    var state = ThermalState()
    state.critical_threshold_celsius = critical_threshold
    state.warning_threshold_celsius = warning_threshold
    return state

# Actualizar lectura de temperatura
def update_reading(self, component: String, temperature: Float64) -> Bool
    var was_critical = self.is_critical.load()
    var was_warning = self.is_warning.load()
    
    if temperature >= self.critical_threshold_celsius {
        self.is_critical = Atomic[Bool](True)
        if !was_critical {
            # Trigger critical alert
            return True
        }
    } else if temperature >= self.warning_threshold_celsius {
        self.is_warning = Atomic[Bool](True)
        if !was_warning {
            # Trigger warning alert
            return True
        }
    } else {
        # Temperature is normal, clear flags if no other component is critical
        # Simplified: always keep flags if already set
    }
    
    # Update temperatures
    match (component) {
        case ("CPU") => self.cpu_temp_celsius = temperature
        case ("GPU") => self.gpu_temp_celsius = temperature
        case ("MOTHERBOARD") => self.motherboard_temp_celsius = temperature
    }
    
    # Update max temperature
    if temperature > self.max_component_temp {
        self.max_component_temp = temperature
    }
    
    return True