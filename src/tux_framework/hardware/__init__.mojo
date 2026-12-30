"""Hardware abstraction layer (Mojo nativo).

Módulos:
    thermal    - Monitoreo térmico del sistema con alertas y políticas
    gpio       - Control GPIO
    mcu        - Interfaz MCU
"""
from .thermal import (
    ThermalThreshold,
    ThermalReading,
    ThermalState,
    init,
    update_reading,
)

__all__ = [
    "ThermalThreshold",
    "ThermalReading",
    "ThermalState",
    "init",
    "update_reading",
]