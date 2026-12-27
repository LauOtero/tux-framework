"""Vigilancia portable de señales para servicios POSIX (`tux_framework.sys`).

`StopWatcher` instala manejadores para `SIGINT`/`SIGTERM` que escriben el
número de señal en una tubería de auto-lectura; el bucle de eventos incluye
el extremo de lectura en `poll(2)` para despertar de inmediato.
`install_sigpipe_ignore()` evita que un cliente que cierra su socket aborte al
escritor.

Portable Linux/macOS; sin asignación dinámica y sin estado global mutable
(salvo el descriptor fijo de escritura que el manejador de señal necesita).
"""

from std.ffi import c_int, c_size_t, external_call
from std.memory import unsafe_stack_allocation
from std.sys.info import CompilationTarget

comptime SIGNAL_SIGINT: Int32 = 2
comptime SIGNAL_SIGTERM: Int32 = 15
comptime SIGNAL_SIGPIPE: Int32 = 13

comptime SIGNAL_PIPE_WRITE_FD: Int32 = 200
"""Descriptor fijo de escritura usado por el manejador (async-signal-safe)."""

comptime _POLLIN_EVENT: UInt16 = 1


def _on_signal(sig: c_int):
    """Manejador mínimo seguro para señal: escribe el número en la tubería."""
    var byte = unsafe_stack_allocation[1, UInt8]()
    byte.unsafe_store(0, UInt8(Int(sig) & 0xFF))
    _ = external_call["write", Int64](
        c_int(SIGNAL_PIPE_WRITE_FD), byte, c_size_t(1)
    )


def _ignore_sigpipe(sig: c_int):
    """Manejador no-op para `SIGPIPE` (ignora escrituras en sockets cerrados).
    """
    pass


def install_sigpipe_ignore() -> Bool:
    """Instala un manejador no-op para `SIGPIPE`; degrada si no hay señal."""
    comptime if CompilationTarget.is_linux() or CompilationTarget.is_macos():
        return external_call["signal", Int64](
            c_int(SIGNAL_SIGPIPE), _ignore_sigpipe
        ) != Int64(-1)
    return False


@fieldwise_init
struct StopWatcher(Movable):
    """Tubería de auto-lectura con manejador de `SIGINT`/`SIGTERM`."""

    var fd: Int32
    var active: Bool
    var signo: Int32

    @staticmethod
    def create() -> StopWatcher:
        """Crea la tubería e instala el manejador; inactivo si falla."""
        comptime if (
            CompilationTarget.is_linux() or CompilationTarget.is_macos()
        ):
            var fds = unsafe_stack_allocation[2, Int32]()
            if external_call["pipe", c_int](UInt64(Int(fds))) != 0:
                return StopWatcher(fd=Int32(-1), active=False, signo=Int32(0))
            var rfd = fds.unsafe_load(0)
            var wfd = fds.unsafe_load(1)
            if (
                external_call["dup2", c_int](
                    c_int(wfd), c_int(SIGNAL_PIPE_WRITE_FD)
                )
                < 0
            ):
                _ = external_call["close", c_int](c_int(rfd))
                _ = external_call["close", c_int](c_int(wfd))
                return StopWatcher(fd=Int32(-1), active=False, signo=Int32(0))
            if wfd != SIGNAL_PIPE_WRITE_FD:
                _ = external_call["close", c_int](c_int(wfd))
            var ok = True
            if external_call["signal", Int64](
                c_int(SIGNAL_SIGINT), _on_signal
            ) == Int64(-1):
                ok = False
            if external_call["signal", Int64](
                c_int(SIGNAL_SIGTERM), _on_signal
            ) == Int64(-1):
                ok = False
            if ok:
                return StopWatcher(fd=Int32(rfd), active=True, signo=Int32(0))
            _ = external_call["close", c_int](c_int(rfd))
            _ = external_call["close", c_int](c_int(SIGNAL_PIPE_WRITE_FD))
        return StopWatcher(fd=Int32(-1), active=False, signo=Int32(0))

    def pending(mut self) -> Bool:
        """True si llegó `SIGINT`/`SIGTERM` (consume el evento pendiente)."""
        if not self.active:
            return False
        var pfd = Array[UInt32, 2](fill=UInt32(0))
        pfd[0] = UInt32(self.fd)
        pfd[1] = UInt32(_POLLIN_EVENT)
        var rc = external_call["poll", c_int, num_fixed_args=3](
            UInt64(Int(pfd.unsafe_ptr())), c_size_t(1), c_int(0)
        )
        if rc <= 0:
            return False
        if (pfd[1] >> UInt32(16)) == UInt32(0):
            return False
        var byte = unsafe_stack_allocation[1, UInt8]()
        var n = external_call["read", Int64](c_int(self.fd), byte, c_size_t(1))
        if n <= 0:
            return False
        self.signo = Int32(byte.unsafe_load(0))
        return True

    def last_signal(self) -> Int32:
        """Último número de señal consumido (0 si ninguno)."""
        return self.signo

    def close(mut self):
        """Cierra la tubería y deja el vigilante inactivo."""
        if not self.active:
            return
        if self.fd >= 0:
            _ = external_call["close", c_int](c_int(self.fd))
        _ = external_call["close", c_int](c_int(SIGNAL_PIPE_WRITE_FD))
        self.fd = Int32(-1)
        self.active = False
