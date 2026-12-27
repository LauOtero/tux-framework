"""Sondas de kernel, energía e IRQ (`tux_framework.sys`).

Lecturas/escrituras sobre `/proc` y `/sys` (Linux) con degradación segura en
macOS (valores neutros cuando el nodo no existe). Sin asignación dinámica ni
dependencias de MAX.
"""

from std.pathlib import Path

from contracts.errors import HalError, HalErrorKind
from tux_framework.sys.fs import path_exists, read_text_or_empty

comptime KERNEL_MIN_MAJOR: Int = 5

comptime GOVERNOR_PATH: String = (
    "/sys/devices/system/cpu/cpu0/cpufreq/scaling_governor"
)
comptime NO_TURBO_PATH: String = (
    "/sys/devices/system/cpu/intel_pstate/no_turbo"
)
comptime BOOST_PATH: String = "/sys/devices/system/cpu/cpufreq/boost"
comptime RT_RUNTIME_PATH: String = "/proc/sys/kernel/sched_rt_runtime_us"


@fieldwise_init
struct KernelInfo(Copyable, Movable, ImplicitlyCopyable):
    """Versión del kernel Linux detectada (`major/minor/patch`)."""

    var major: Int
    var minor: Int
    var patch: Int
    var linux: Bool


def parse_kernel_version(text: String) -> Tuple[Int, Int, Int]:
    """Extrae `major.minor.patch` de una cadena tipo `Linux version 6.8.0`."""
    var bytes = text.as_bytes()
    var n = len(bytes)
    var i = 0
    while i < n and not (bytes[i] >= UInt8(48) and bytes[i] <= UInt8(57)):
        i += 1
    if i >= n:
        return (0, 0, 0)
    var major = 0
    while i < n and bytes[i] >= UInt8(48) and bytes[i] <= UInt8(57):
        major = major * 10 + Int(bytes[i] - UInt8(48))
        i += 1
    var minor = 0
    var patch = 0
    if i < n and bytes[i] == UInt8(46):
        i += 1
        while i < n and bytes[i] >= UInt8(48) and bytes[i] <= UInt8(57):
            minor = minor * 10 + Int(bytes[i] - UInt8(48))
            i += 1
        if i < n and bytes[i] == UInt8(46):
            i += 1
            while i < n and bytes[i] >= UInt8(48) and bytes[i] <= UInt8(57):
                patch = patch * 10 + Int(bytes[i] - UInt8(48))
                i += 1
    return (major, minor, patch)


def kernel_probe() -> KernelInfo:
    """Sondea `/proc/version`; en macOS devuelve `linux=False`."""
    var text = read_text_or_empty("/proc/version")
    if text.byte_length() == 0:
        return KernelInfo(0, 0, 0, False)
    var v = parse_kernel_version(text)
    return KernelInfo(v[0], v[1], v[2], True)


def kernel_supported(info: KernelInfo) -> Bool:
    """True si es Linux con versión >= `KERNEL_MIN_MAJOR`."""
    return info.linux and info.major >= KERNEL_MIN_MAJOR


def cpu_governor() -> String:
    """Governor cpufreq de `cpu0` (vacío si no hay cpufreq o en macOS)."""
    return String(read_text_or_empty(GOVERNOR_PATH).strip())


def set_cpu_governor(governor: String) raises HalError:
    """Escribe el governor de `cpu0` (requiere permisos de root)."""
    guard path_exists(GOVERNOR_PATH) else:
        raise HalError(
            kind=HalErrorKind.not_supported,
            detail="cpufreq no disponible",
            device=-1,
        )
    try:
        Path(GOVERNOR_PATH).write_text(governor)
    except e:
        raise HalError(
            kind=HalErrorKind.device_fault,
            detail=String(e),
            device=-1,
        )


def turbo_disabled() -> Bool:
    """True si Intel pstate `no_turbo=1` o `boost=0`."""
    var nt = read_text_or_empty(NO_TURBO_PATH).strip()
    if nt == "1":
        return True
    var boost = read_text_or_empty(BOOST_PATH).strip()
    return boost == "0"


def rt_runtime_us() -> Int:
    """Valor de `sched_rt_runtime_us` (µs) o -1 si no disponible."""
    var text = String(read_text_or_empty(RT_RUNTIME_PATH).strip())
    if text.byte_length() == 0:
        return -1
    try:
        return Int(text)
    except:
        return -1


def irq_lines() -> Int:
    """Número aproximado de fuentes IRQ en `/proc/interrupts` (0 si no)."""
    var text = read_text_or_empty("/proc/interrupts")
    if text.byte_length() == 0:
        return 0
    var count = 0
    for raw in text.split("\n"):
        var line = raw.strip()
        var lb = line.as_bytes()
        if len(lb) > 0 and lb[0] >= UInt8(48) and lb[0] <= UInt8(57):
            count += 1
    return count
