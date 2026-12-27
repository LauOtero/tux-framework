"""Registro estructurado por `stderr` sobre `contracts.logging` (`tux_framework.sys`).

`Logger` filtra por nivel mínimo y escribe una línea canónica
`[NIVEL] módulo: mensaje` mediante una única `write(2)`, sin syslog ni estado
global. El nombre de módulo es un parámetro para que cualquier consumidor lo
configure sin acoplar el framework a un proyecto concreto.
"""

from std.ffi import c_int, c_size_t, external_call

from contracts.logging import LogLevel, format_log


struct Logger(Copyable, Movable):
    """Registro acotado por nivel mínimo; `LogLevel` de `contracts.logging`."""

    var module_name: String
    var min_level: LogLevel

    def __init__(
        out self,
        module_name: String = String(""),
        min_level: LogLevel = LogLevel.info,
    ):
        """Crea un logger para `module_name` con el nivel mínimo indicado."""
        self.module_name = String(module_name)
        self.min_level = min_level

    @staticmethod
    def from_verbose(module_name: String, verbose: Int) -> Logger:
        """Construye el logger a partir de un nivel numérico (`0..3`).

        `0=error`, `1=warn`, `2=info` (por defecto), `>=3=debug`.
        """
        if verbose <= 0:
            return Logger(module_name, LogLevel.error)
        if verbose == 1:
            return Logger(module_name, LogLevel.warn)
        if verbose >= 3:
            return Logger(module_name, LogLevel.debug)
        return Logger(module_name, LogLevel.info)

    def would_emit(self, level: LogLevel) -> Bool:
        """True si un mensaje de `level` alcanza el nivel mínimo configurado."""
        return level.rank() >= self.min_level.rank()

    def emit(self, level: LogLevel, message: String):
        """Escribe la línea canónica en `stderr` si supera el umbral."""
        if not self.would_emit(level):
            return
        var line = format_log(level, self.module_name, message) + "\n"
        _ = external_call["write", Int64](
            c_int(2), line.as_c_string_span(), c_size_t(line.byte_length())
        )

    def error(self, message: String):
        """Emite un mensaje de nivel ERROR."""
        self.emit(LogLevel.error, message)

    def warn(self, message: String):
        """Emite un mensaje de nivel WARN."""
        self.emit(LogLevel.warn, message)

    def info(self, message: String):
        """Emite un mensaje de nivel INFO."""
        self.emit(LogLevel.info, message)

    def debug(self, message: String):
        """Emite un mensaje de nivel DEBUG."""
        self.emit(LogLevel.debug, message)
