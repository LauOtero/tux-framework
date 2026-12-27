"""Registro estructurado transversal (compartido entre Mojo y MAX).

Formato determinista y sin asignación dinámica implícita en la ruta de
formateo: `format_log` construye una línea `[NIVEL] módulo: mensaje`.
"""

enum LogLevel(Equatable, ImplicitlyCopyable):
    """Niveles de registro ordenados de menor a mayor severidad."""

    case debug
    case info
    case warn
    case error

    @inline(.always)
    def rank(self) -> Int:
        match self:
            case .debug:
                return 0
            case .info:
                return 1
            case .warn:
                return 2
            case .error:
                return 3

    def label(self) -> String:
        match self:
            case .debug:
                return "DEBUG"
            case .info:
                return "INFO"
            case .warn:
                return "WARN"
            case .error:
                return "ERROR"


@fieldwise_init
struct LogSink(Copyable, Movable, ImplicitlyCopyable):
    """Sink de registro acotado por nivel; contabiliza los eventos emitidos."""

    var level: LogLevel
    var emitted: UInt64

    def __init__(out self, level: LogLevel = LogLevel.info):
        self.level = level
        self.emitted = UInt64(0)

    def would_emit(self, level: LogLevel) -> Bool:
        return level.rank() >= self.level.rank()

    def emit(mut self, level: LogLevel, module: String, message: String) -> Bool:
        """Registra un evento si supera el nivel; devuelve si se emitió."""
        if not self.would_emit(level):
            return False
        self.emitted += 1
        return True


def format_log(level: LogLevel, module: String, message: String) -> String:
    """Construye la línea canónica `[NIVEL] módulo: mensaje`."""
    return "[" + level.label() + "] " + module + ": " + message
