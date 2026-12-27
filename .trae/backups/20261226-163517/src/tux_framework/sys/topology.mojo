"""Sondeo de topología real: cachés, núcleos híbridos, VRAM y NUMA (Fase V).

En Linux se leen `/sys/devices/system/cpu/cpu0/cache/index*/size`,
`/sys/devices/system/node/online`, `/sys/devices/system/cpu/cpu*/cpu_capacity`
y `/sys/class/drm/card*/device/mem_info_vram_total`. En macOS se usa
`sysctlbyname` (`hw.l1dcachesize`, `hw.l2cachesize`, `hw.l3cachesize`,
`hw.memsize`, `hw.nperflevels`). Los parsers son puros y validables con texto
sintético.
"""

from std.sys.info import CompilationTarget

from tux_framework.sys.fs import path_exists, read_text_or_empty
from tux_framework.sys.hwcaps import sysctl_int64


@fieldwise_init
struct Topology(Copyable, Movable, ImplicitlyCopyable):
    """Resumen de topología de la CPU y memoria del host."""

    var l1d_bytes: Int
    var l2_bytes: Int
    var l3_bytes: Int
    var vram_bytes: UInt64
    var memory_bytes: UInt64
    var numa_nodes: Int
    var hybrid: Bool

    @staticmethod
    def probe() -> Topology:
        comptime if CompilationTarget.is_macos():
            return Topology._probe_macos()
        return Topology._probe_linux()

    @staticmethod
    def _probe_macos() -> Topology:
        var l1 = Int(sysctl_int64("hw.l1dcachesize"))
        var l2 = Int(sysctl_int64("hw.l2cachesize"))
        var l3 = Int(sysctl_int64("hw.l3cachesize"))
        var mem = sysctl_int64("hw.memsize")
        if l1 < 0:
            l1 = 0
        if l2 < 0:
            l2 = 0
        if l3 < 0:
            l3 = 0
        if mem < 0:
            mem = 0
        var hybrid = sysctl_int64("hw.nperflevels") > 1
        return Topology(
            l1d_bytes=_clamp_nonneg(l1),
            l2_bytes=_clamp_nonneg(l2),
            l3_bytes=_clamp_nonneg(l3),
            vram_bytes=0,
            memory_bytes=UInt64(mem),
            numa_nodes=1,
            hybrid=hybrid,
        )

    @staticmethod
    def _probe_linux() -> Topology:
        var l1 = parse_cache_size(
            read_text_or_empty(
                "/sys/devices/system/cpu/cpu0/cache/index0/size"
            )
        )
        var l2 = parse_cache_size(
            read_text_or_empty(
                "/sys/devices/system/cpu/cpu0/cache/index2/size"
            )
        )
        var l3 = parse_cache_size(
            read_text_or_empty(
                "/sys/devices/system/cpu/cpu0/cache/index3/size"
            )
        )
        var numa = parse_numa_count(
            read_text_or_empty("/sys/devices/system/node/online")
        )
        if numa == 0:
            numa = parse_numa_count(
                read_text_or_empty("/sys/devices/system/node/possible")
            )
        if numa == 0:
            numa = 1
        var hybrid = _linux_hybrid()
        var memory = parse_meminfo_total_bytes(
            read_text_or_empty("/proc/meminfo")
        )
        var vram: UInt64 = 0
        for card in range(4):
            var path = (
                "/sys/class/drm/card"
                + String(card)
                + "/device/mem_info_vram_total"
            )
            var txt = read_text_or_empty(path)
            if txt.byte_length() > 0:
                var bytes = parse_uint_dec(txt)
                if bytes > vram:
                    vram = bytes
        return Topology(
            l1d_bytes=l1,
            l2_bytes=l2,
            l3_bytes=l3,
            vram_bytes=vram,
            memory_bytes=memory,
            numa_nodes=numa,
            hybrid=hybrid,
        )


def _clamp_nonneg(value: Int) -> Int:
    if value < 0:
        return 0
    return value


def _is_digit(b: Byte) -> Bool:
    return Int(b) >= 48 and Int(b) <= 57


def parse_cache_size(text: String) -> Int:
    """Traduce `32K`, `512K`, `64M` o bytes a entero (0 si vacío)."""
    var b = text.strip().as_bytes()
    var n = len(b)
    var value = 0
    var seen = False
    var i = 0
    while i < n and _is_digit(b[i]):
        value = value * 10 + (Int(b[i]) - 48)
        seen = True
        i += 1
    if not seen:
        return 0
    if i < n:
        var c = Int(b[i])
        if c == 75 or c == 107:  # K / k
            value *= 1024
        elif c == 77 or c == 109:  # M / m
            value *= 1024 * 1024
        elif c == 71 or c == 103:  # G / g
            value *= 1024 * 1024 * 1024
    return value


def parse_uint_dec(text: String) -> UInt64:
    """Parsea un entero decimal sin signo (0 si no hay dígitos)."""
    var b = text.strip().as_bytes()
    var n = len(b)
    var value: UInt64 = 0
    for i in range(n):
        if not _is_digit(b[i]):
            break
        value = value * UInt64(10) + UInt64(Int(b[i]) - 48)
    return value


def parse_numa_count(text: String) -> Int:
    """Cuenta nodos en listas NUMA tipo `0`, `0-1`, `0,2-3`."""
    var s = text.strip()
    if s.byte_length() == 0:
        return 0
    var count = 0
    for part in s.split(","):
        var p = part.strip().as_bytes()
        var n = len(p)
        var start = 0
        var end = 0
        var have_start = False
        var in_end = False
        for i in range(n):
            var c = Int(p[i])
            if c == 45:  # '-'
                in_end = True
                continue
            if _is_digit(p[i]):
                var d = Int(p[i]) - 48
                if in_end:
                    end = end * 10 + d
                else:
                    start = start * 10 + d
                    have_start = True
        if not have_start:
            continue
        if not in_end:
            end = start
        if end < start:
            end = start
        count += end - start + 1
    return count


def parse_meminfo_total_bytes(text: String) -> UInt64:
    """Extrae `MemTotal:` (kB) de `/proc/meminfo` y lo devuelve en bytes."""
    for raw in text.split("\n"):
        var line = raw.strip()
        if line.startswith("MemTotal:"):
            var b = line.as_bytes()
            var n = len(b)
            var j = 0
            while j < n and Int(b[j]) != 58:  # ':'
                j += 1
            var kb: UInt64 = 0
            var seen = False
            for k in range(j + 1, n):
                if _is_digit(b[k]):
                    kb = kb * UInt64(10) + UInt64(Int(b[k]) - 48)
                    seen = True
                elif seen:
                    break
            return kb * UInt64(1024)
    return 0


def _linux_hybrid() -> Bool:
    if path_exists("/sys/devices/cpu_core") and path_exists(
        "/sys/devices/cpu_atom"
    ):
        return True
    var first: Int = 0
    for cpu in range(16):
        var path = (
            "/sys/devices/system/cpu/cpu"
            + String(cpu)
            + "/cpu_capacity"
        )
        var txt = read_text_or_empty(path)
        if txt.byte_length() == 0:
            continue
        var cap = Int(parse_uint_dec(txt))
        if cap <= 0:
            continue
        if first == 0:
            first = cap
        elif cap != first:
            return True
    return False
