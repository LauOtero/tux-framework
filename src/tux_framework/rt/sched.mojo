"""Scheduling de tiempo real y sonda de aislamiento de CPU (`tux_framework.rt`).

Portable Linux/macOS: `sched_setscheduler` (SCHED_FIFO) solo en Linux (Darwin
no ofrece planificación FIFO/DEADLINE de usuario), CPUs online vía `sysconf`,
y aislamiento vía `/sys/devices/system/cpu/isolated` (Linux).
"""

from std.collections import Array
from std.ffi import c_int, external_call
from std.memory import unsafe_stack_allocation
from std.sys.info import CompilationTarget

from tux_framework.sys.fs import read_text_or_empty

comptime _IS_MACOS = CompilationTarget.is_macos()
comptime _SC_NPROCESSORS_ONLN_LINUX: Int32 = 84
comptime _SC_NPROCESSORS_ONLN_MACOS: Int32 = 58
comptime _SCHED_FIFO: Int32 = 1

comptime ISOLATED_PATH = "/sys/devices/system/cpu/isolated"
comptime ONLINE_PATH = "/sys/devices/system/cpu/online"

comptime MAX_CPU_IDS: Int = 256
"""Capacidad máxima de una lista de CPUs (sin asignación dinámica)."""


struct CpuList(Copyable, Movable):
    """Lista fija y ordenada de índices de CPU (sin duplicados, 0 malloc).

    Se usa para los núcleos aislados y para el reparto housekeeping/RT. El
    resultado de `parse_cpu_list` respeta el orden de aparición y omite tokens
    no numéricos (`domain`, `managed_irq`, ...) de `isolcpus=`/`nohz_full=`.
    """

    var cpus: Array[UInt32, MAX_CPU_IDS]
    var count: Int

    def __init__(out self):
        self.cpus = Array[UInt32, MAX_CPU_IDS](fill=UInt32(0))
        self.count = 0

    def add(mut self, cpu: UInt32):
        """Añade `cpu` si aún no está y hay capacidad."""
        if self.count >= MAX_CPU_IDS:
            return
        for i in range(self.count):
            if self.cpus[i] == cpu:
                return
        self.cpus[self.count] = cpu
        self.count += 1

    def contains(self, cpu: Int) -> Bool:
        """True si `cpu` (no negativo) está en la lista."""
        if cpu < 0:
            return False
        for i in range(self.count):
            if Int(self.cpus[i]) == cpu:
                return True
        return False

    def at(self, index: Int) -> UInt32:
        """Índice de CPU en la posición `index` (0 <= index < count)."""
        return self.cpus[index]


def _digits_to_int(spec: String, start: Int, end: Int) -> Int:
    """Convierte `spec[start:end]` a entero decimal; -1 si no son dígitos."""
    var bytes = spec.as_bytes()
    if start >= end:
        return -1
    var value = 0
    for i in range(start, end):
        var c = bytes[i]
        if c < UInt8(48) or c > UInt8(57):
            return -1
        value = value * 10 + Int(c - UInt8(48))
    return value


def parse_cpu_list(spec: String) -> CpuList:
    """Parsea una lista de CPUs `"N,M,A-B"` a un `CpuList` fijo.

    Ignora tokens no numéricos (p. ej. `domain,managed_irq` en `isolcpus=`) y
    expande los rangos de forma inclusiva. Los separadores aceptados son
    coma, espacio, tabulador y salto de línea.
    """
    var out = CpuList()
    var bytes = spec.as_bytes()
    var n = len(bytes)
    var i = 0
    while i < n:
        while i < n and not (bytes[i] >= UInt8(48) and bytes[i] <= UInt8(57)):
            i += 1
        if i >= n:
            break
        var start = i
        while i < n and bytes[i] >= UInt8(48) and bytes[i] <= UInt8(57):
            i += 1
        var lo = _digits_to_int(spec, start, i)
        var hi = lo
        if i < n and bytes[i] == UInt8(45):  # '-'
            i += 1
            var hstart = i
            while i < n and bytes[i] >= UInt8(48) and bytes[i] <= UInt8(57):
                i += 1
            hi = _digits_to_int(spec, hstart, i)
        if lo >= 0 and hi >= lo:
            for cpu in range(lo, hi + 1):
                out.add(UInt32(cpu))
        while i < n and not (
            bytes[i] == UInt8(44)
            or bytes[i] == UInt8(32)
            or bytes[i] == UInt8(9)
            or bytes[i] == UInt8(10)
        ):
            i += 1
    return out^


def _sc_onln() -> Int32:
    comptime if _IS_MACOS:
        return _SC_NPROCESSORS_ONLN_MACOS
    else:
        return _SC_NPROCESSORS_ONLN_LINUX


def online_cpus() -> Int:
    """Número de CPUs online del sistema (sysconf; nunca lanza)."""
    var n = external_call["sysconf", Int64](c_int(_sc_onln()))
    if n >= 1:
        return Int(n)
    return 1


def isolated_cpus() -> String:
    """Texto de `/sys/devices/system/cpu/isolated` (vacío si no disponible)."""
    comptime if _IS_MACOS:
        return String("")
    return read_text_or_empty(ISOLATED_PATH)


def cpu_is_isolated(cpu: Int) -> Bool:
    """True si `cpu` está aislado (`nohz_full`/`isolcpus`), según sysfs."""
    if cpu < 0:
        return False
    return parse_cpu_list(isolated_cpus()).contains(cpu)


def set_fifo_current(priority: Int) -> Bool:
    """Aplica SCHED_FIFO al hilo actual (Linux). Devuelve False si falla.

    `priority` debe estar en [1, 99]; en macOS o sin privilegios devuelve
    `False` sin abortar (degradación segura).
    """
    if priority < 1 or priority > 99:
        return False
    comptime if _IS_MACOS:
        return False
    else:
        var param = unsafe_stack_allocation[1, Int32]()
        param.unsafe_store(0, Int32(priority))
        var rc = external_call["sched_setscheduler", c_int, num_fixed_args=3](
            c_int(0),
            c_int(_SCHED_FIFO),
            UInt64(Int(param)),
        )
        return rc == 0
