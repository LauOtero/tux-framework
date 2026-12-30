"""Registro estructurado transversal (compartido entre Mojo y MAX).

Formato determinista y sin asignación dinámica implícita en la ruta de
formateo: `format_log` construye una línea `[NIVEL] módulo: mensaje`.
"""

enum LogLevel(Comparable, Hashable, ImplicitlyCopyable, Writable):
    """Niveles de registro ordenados de menor a mayor severidad."""

    case debug
    case info
    case warn
    case error

    # rank: base de todo (orden y label)
    @inline(.always)
    def rank(self) -> Int:
        match self:
            case .debug: return 0
            case .info:  return 1
            case .warn:  return 2
            case .error: return 3

    # label devuelve StringLiteral -> 0 asignaciones
    #    (StringLiteral convierte implícitamente a String si hace falta)
    @inline(.always)
    def label(self) -> StringLiteral:
        match self:
            case .debug: return "DEBUG"
            case .info:  return "INFO"
            case .warn:  return "WARN"
            case .error: return "ERROR"

    # orden por severidad. Comparable deriva <=, >, >= de __lt__ + __eq__
    @inline(.always)
    def __lt__(self, other: Self) -> Bool:
        return self.rank() < other.rank()

    # Writable: print(level) usa label() sin asignar
    def write_to(self, mut writer: Some[Writable]):
        writer.write(self.label())

    # parse manual (1.3 no tiene string_to_enum)
    @inline(.always)
    @staticmethod
    def parse(name: String) -> Optional[Self]:
        match name:
            case "debug": return Optional(Self.debug)
            case "info":  return Optional(Self.info)
            case "warn":  return Optional(Self.warn)
            case "error": return Optional(Self.error)
            case _:       return None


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
