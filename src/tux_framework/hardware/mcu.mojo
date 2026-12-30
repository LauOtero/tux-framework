# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
"""SystemMCU - Controlador de Microcontrolador Unificado.

Interface genérico para comunicación con microcontroladores externos
(Arduino, STM32, ESP32, etc.) vía UART, SPI o I2C.
"""

from std.math import Int
from std.collectables import Array, String
from tux_framework.common.errors import HalError

# Protocolos de comunicación MCU
enum class McuProtocol
    UART    #< Comunicación UART serial
    SPI     #< Comunicación SPI
    I2C     #< Comunicación I2C

# Estado de conexión MCU
enum class McuConnectionState
    Disconnected = 0
    Connecting = 1
    Connected = 2
    Error = 3

# Información de configuración MCU
struct McuConfig
    """Configuración de comunicación con el microcontrolador."""
    protocol: McuProtocol
    port: String = "/dev/ttyUSB0"
    baud_rate: Int = 115200
    data_bits: Int = 8
    stop_bits: Float64 = 1.0
    parity: String = "NONE"
    timeout_ms: Int = 1000

# Estado del MCU
struct McuState
    """Estado actual del microcontrolador."""
    connection: McuConnectionState = McuConnectionState.Disconnected
    firmware_version: String = ""
    uptime_ns: Int = 0
    error_count: Int = 0

def init(protocol: McuProtocol, port: String = "/dev/ttyUSB0", baud_rate: Int = 115200) -> McuConfig
    var config = McuConfig()
    config.protocol = protocol
    config.port = port
    config.baud_rate = baud_rate
    return config