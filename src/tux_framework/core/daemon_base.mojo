# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
"""DaemonBase - Base común para daemons TuxedoRT.

Estructura base que provee funcionalidad crítica compartida para todos los
daemons del sistema TuxedoRT: inicialización, manejo de señales, bucle
principal, shutdown graceful, gestión de PID file y systemd integration.
"""

from std.math import Int
from std.atomic import Atomic, Acquire, Release
from std.collectables import Array, String
from std.os import getpid, write, remove, exit, Signal, Signals
from tux_framework.common.errors import HalError

# Estados del bucle principal del daemon
enum class DaemonState
    Initializing   #< Fase de inicialización
    Running        #< Ejecutándose normalmente
    ShuttingDown   #< Secuencia de shutdown iniciada
    Stopped        #< Detenido completamente
    Error          #< Estado de error fatal

# Configuración del daemon
struct DaemonConfig
    """Configuración de inicialización del daemon."""
    pid_file: String = "/var/run/tuxrtd.pid"
    enable_systemd: Bool = False
    watchdog_timeout_ns: Int = 5000000000  # 5 segundos por defecto
    signal_handlers: Array[String, 3] = array["SIGINT", "SIGTERM", "SIGHUP"]

    def init(mut self, pid_file: String = "/var/run/tuxrtd.pid", enable_systemd: Bool = False) -> DaemonConfig
        self.pid_file = pid_file
        self.enable_systemd = enable_systemd
        return self