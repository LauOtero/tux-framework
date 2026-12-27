"""Ajuste dinámico del kernel Linux (`tux_framework.sys`).

Aplica y revierte en caliente, sin editar el gestor de arranque, los
mecanismos de rendimiento y determinismo disponibles en Linux:

1. cgroup v2 `cpuset` con partición exclusiva `isolated` (o `root` si el
   kernel no soporta `cpuset.cpus.exclusive`);
2. afinidad de IRQ fuera de las CPUs dedicadas (`/proc/irq/N/smp_affinity` y
   `/proc/irq/default_smp_affinity`);
3. *governor* `performance` por CPU (`cpufreq/scaling_governor`);
4. bloqueo de C-states (`/dev/cpu_dma_latency`);
5. Transparent Huge Pages en `madvise`;
6. *throttling* RT desactivado (`/proc/sys/kernel/sched_rt_runtime_us = -1`);
7. colas de trabajo no ligadas restringidas (`workqueue/cpumask`).

Cada operación guarda el valor previo y es idempotente; `restore_all` lo
revierte. Sin asignación dinámica en el estado (tablas fijas) y con
degradación segura: en macOS todas las operaciones son `unavailable` y ningún
fallo provoca `abort`.

Las rutas cuelgan de `root` (vacío en producción, prefijo alternativo para
pruebas con un árbol sysfs simulado). El límite de CPUs es `TUNE_MAX_CPUS`
(256) y el de IRQs guardadas `TUNE_MAX_IRQS` (128), ambos acotados.
"""

from std.ffi import c_int, c_size_t, external_call
from std.memory import MutPointer, unsafe_stack_allocation
from std.origin import MutUntrackedOrigin
from std.sys.info import CompilationTarget

from tux_framework.rt.sched import parse_cpu_list
from tux_framework.sys.fs import path_exists, read_text_or_empty

comptime TUNE_MAX_CPUS: Int = 256
"""Capacidad máxima de las máscaras de CPU del ajuste (bits)."""

comptime TUNE_MASK_WORDS: Int = 8
"""Palabras de 32 bits de una máscara de `TUNE_MAX_CPUS` CPUs."""

comptime TUNE_MAX_IRQS: Int = 128
"""Máximo de IRQs cuyo estado previo se guarda para revertir."""

comptime TUNE_IRQ_SCAN_LIMIT: Int = 1024
"""Tope del barrido de `/proc/irq/0..N-1`."""

comptime TUNE_CGROUP_ROOT: String = "/sys/fs/cgroup"
comptime TUNE_DEFAULT_CGROUP: String = "tux_framework_rt"
comptime TUNE_ONLINE_PATH: String = "/sys/devices/system/cpu/online"
comptime TUNE_THP_PATH: String = "/sys/kernel/mm/transparent_hugepage/enabled"
comptime TUNE_RT_RUNTIME_PATH: String = "/proc/sys/kernel/sched_rt_runtime_us"
comptime TUNE_WORKQUEUE_CPUMASK_PATH: String = (
    "/sys/devices/virtual/workqueue/cpumask"
)
comptime TUNE_DMA_LATENCY_PATH: String = "/dev/cpu_dma_latency"
comptime TUNE_IRQ_ROOT: String = "/proc/irq"

comptime _EACCES: Int = 13
comptime _EBUSY: Int = 16
comptime _EEXIST: Int = 17
comptime _ENOENT: Int = 2
comptime _EPERM: Int = 1
comptime _EROFS: Int = 30
comptime _SC_NPROCESSORS_ONLN_LINUX: Int32 = 84
comptime _SC_NPROCESSORS_ONLN_MACOS: Int32 = 58
comptime _CGROUP2_SUPER_MAGIC: Int64 = 0x63677270
comptime _IRQ_MAX_CANDIDATES: Int = 512

comptime _IS_LINUX = CompilationTarget.is_linux()

comptime _O_WRONLY: Int = 1
comptime _O_TRUNC: Int = 512


enum TuneOutcome(Equatable, ImplicitlyCopyable):
    """Resultado de aplicar un mecanismo de ajuste del kernel."""

    case applied
    case unavailable
    case failed


def _errno_value() -> Int:
    """Último `errno` del hilo actual (0 en macOS o si no disponible)."""
    comptime if not _IS_LINUX:
        return 0
    else:
        var ptr = external_call[
            "__errno_location", MutPointer[Int32, MutUntrackedOrigin]
        ]()
        return Int(ptr.unsafe_load(0))


def _write_fd(fd: Int32, value: String) -> Bool:
    """Escribe `value` completo en `fd` en una sola llamada `write(2)`."""
    var data = String(value)
    var total = data.byte_length()
    if total == 0:
        return True
    var rc = external_call["write", Int64](
        c_int(fd), data.as_c_string_span(), c_size_t(total)
    )
    return rc == Int64(total)


def write_sysfs(path: String, value: String) -> Int:
    """Escribe `value` en un nodo sysfs/procfs existente.

    Devuelve 0 en éxito o el `errno` del sistema (nunca lanza). Requiere Linux;
    en macOS devuelve `_EROFS`.
    """
    comptime if not _IS_LINUX:
        return _EROFS
    var owned = String(path)
    var fd = external_call["open", c_int, num_fixed_args=2](
        owned.as_c_string_span(),
        c_int(_O_WRONLY | _O_TRUNC),
    )
    if fd < 0:
        var err = _errno_value()
        return err if err != 0 else _EPERM
    var ok = _write_fd(Int32(fd), value)
    var err = _errno_value() if not ok else 0
    _ = external_call["close", c_int](c_int(fd))
    if not ok:
        return err if err != 0 else 5
    return 0


def _mkdir(path: String, mode: Int = 493) -> Int:
    """Crea un directorio; devuelve 0 o `errno`."""
    comptime if not _IS_LINUX:
        return _EROFS
    var owned = String(path)
    var rc = external_call["mkdir", c_int](owned.as_c_string_span(), Int(mode))
    if rc == 0:
        return 0
    var err = _errno_value()
    return err if err != 0 else _EPERM


def _rmdir(path: String) -> Int:
    """Elimina un directorio vacío; devuelve 0 o `errno`."""
    comptime if not _IS_LINUX:
        return _EROFS
    var owned = String(path)
    var rc = external_call["rmdir", c_int](owned.as_c_string_span())
    if rc == 0:
        return 0
    var err = _errno_value()
    return err if err != 0 else _EPERM


def online_cpu_ids(mut out: Array[UInt32, TUNE_MAX_CPUS]) -> Int:
    """Rellena `out` con las CPUs online y devuelve su número.

    Si `/sys/devices/system/cpu/online` no está disponible usa `sysconf`
    (`0..N-1`). Nunca lanza; requiere `out` de `TUNE_MAX_CPUS` entradas.
    """
    var n = 0
    var bytes = read_text_or_empty(TUNE_ONLINE_PATH).as_bytes()
    var limit = len(bytes)
    if limit > 0:
        var i = 0
        while i < limit:
            while i < limit and not (
                bytes[i] >= UInt8(48) and bytes[i] <= UInt8(57)
            ):
                i += 1
            if i >= limit:
                break
            var lo = 0
            while i < limit and bytes[i] >= UInt8(48) and bytes[i] <= UInt8(57):
                lo = lo * 10 + Int(bytes[i] - UInt8(48))
                i += 1
            var hi = lo
            if i < limit and bytes[i] == UInt8(45):  # '-'
                i += 1
                var hstart = i
                hi = 0
                while (
                    i < limit
                    and bytes[i] >= UInt8(48)
                    and bytes[i] <= UInt8(57)
                ):
                    hi = hi * 10 + Int(bytes[i] - UInt8(48))
                    i += 1
                if i == hstart:
                    hi = lo
            if lo >= 0 and hi >= lo:
                var cpu = lo
                while cpu <= hi and n < TUNE_MAX_CPUS:
                    out[n] = UInt32(cpu)
                    n += 1
                    cpu += 1
    if n == 0:
        var sc: Int32 = _SC_NPROCESSORS_ONLN_LINUX
        comptime if not _IS_LINUX:
            sc = _SC_NPROCESSORS_ONLN_MACOS
        var rc = external_call["sysconf", Int64](c_int(sc))
        var total = Int(rc) if rc >= 1 else 1
        if total > TUNE_MAX_CPUS:
            total = TUNE_MAX_CPUS
        for cpu in range(total):
            out[cpu] = UInt32(cpu)
        n = total
    return n


def parse_cpumask_hex[
    NG: Int
](text: String, mut out: Array[UInt32, NG], cap: Int) -> Int:
    """Parsea una máscara CPU hexadecimal del kernel (grupos de 32 bits).

    Acepta el formato de `/proc/irq/N/smp_affinity` (`f`, `ff0f`,
    `00000000,0000000f`) y escribe en `out` los índices de CPU activos hasta
    `cap` y un máximo de `TUNE_MAX_CPUS`. Devuelve el número escrito.
    """
    if cap <= 0:
        return 0
    var limit = cap
    if limit > TUNE_MAX_CPUS:
        limit = TUNE_MAX_CPUS
    if limit > NG:
        limit = NG
    var tmp = Array[UInt32, TUNE_MASK_WORDS](fill=UInt32(0))
    var words = Array[UInt32, TUNE_MASK_WORDS](fill=UInt32(0))
    var bytes = text.as_bytes()
    var n = len(bytes)
    var i = 0
    while i < n and (
        bytes[i] == UInt8(32) or bytes[i] == UInt8(9) or bytes[i] == UInt8(10)
    ):
        i += 1
    var nw = 0
    while i < n and nw < TUNE_MASK_WORDS:
        var value: UInt32 = 0
        var digits = 0
        while i < n:
            var c = Int(bytes[i])
            if c >= 48 and c <= 57:
                if digits < 8:
                    value = (value << 4) | UInt32(c - 48)
                    digits += 1
                i += 1
            elif c >= 97 and c <= 102:
                if digits < 8:
                    value = (value << 4) | UInt32(c - 97 + 10)
                    digits += 1
                i += 1
            elif c >= 65 and c <= 70:
                if digits < 8:
                    value = (value << 4) | UInt32(c - 65 + 10)
                    digits += 1
                i += 1
            else:
                break
        if digits > 0:
            tmp[nw] = value
            nw += 1
        if i < n and bytes[i] == UInt8(44):  # ','
            i += 1
        else:
            break
    for k in range(nw):
        words[k] = tmp[nw - 1 - k]
    var count = 0
    for w in range(TUNE_MASK_WORDS):
        if count >= limit:
            break
        var bits = words[w]
        for b in range(32):
            if count >= limit:
                break
            if (bits & (UInt32(1) << UInt32(b))) != 0:
                out[count] = UInt32(w * 32 + b)
                count += 1
    return count


def _hex_digit(value: Int) -> String:
    """Carácter hexadecimal en minúscula de un nibble `0..15`."""
    if value < 10:
        return chr(48 + value)
    return chr(97 + value - 10)


def _hex_word(word: UInt32, pad8: Bool) -> String:
    """Representa `word` en hexadecimal (8 dígitos si `pad8`)."""
    var out = String()
    var started = False
    var shift = 28
    while shift >= 0:
        var nibble = Int((word >> UInt32(shift)) & UInt32(0xF))
        if pad8 or nibble != 0 or started or shift == 0:
            out += _hex_digit(nibble)
            started = True
        shift -= 4
    return out^


def format_cpumask_hex[NG: Int](cpus: Array[UInt32, NG], count: Int) -> String:
    """Formatea una lista de CPUs como máscara hexadecimal del kernel.

    El grupo más significativo se imprime sin ceros a la izquierda y los
    grupos inferiores con 8 dígitos separados por comas (`f`, `8,0000000f`),
    formato aceptado por `smp_affinity` y `workqueue/cpumask`.
    """
    var words = Array[UInt32, TUNE_MASK_WORDS](fill=UInt32(0))
    var limit = count
    if limit > NG:
        limit = NG
    for i in range(limit):
        var cpu = Int(cpus[i])
        if cpu >= 0 and cpu < TUNE_MAX_CPUS:
            words[cpu // 32] |= UInt32(1) << UInt32(cpu % 32)
    var hi = TUNE_MASK_WORDS - 1
    while hi > 0 and words[hi] == 0:
        hi -= 1
    var out = _hex_word(words[hi], False)
    var w = hi - 1
    while w >= 0:
        out += ","
        out += _hex_word(words[w], True)
        w -= 1
    return out^


def format_cpumask_list[NG: Int](cpus: Array[UInt32, NG], count: Int) -> String:
    """Formatea una lista de CPUs en rangos `"0-3,5"` (formato `cpuset`)."""
    var bits = Array[UInt32, TUNE_MASK_WORDS](fill=UInt32(0))
    var limit = count
    if limit > NG:
        limit = NG
    for i in range(limit):
        var cpu = Int(cpus[i])
        if cpu >= 0 and cpu < TUNE_MAX_CPUS:
            bits[cpu // 32] |= UInt32(1) << UInt32(cpu % 32)
    var any = False
    for w in range(TUNE_MASK_WORDS):
        if bits[w] != 0:
            any = True
            break
    if not any:
        return String("")
    var out = String()
    var first = True
    var cpu = 0
    while cpu < TUNE_MAX_CPUS:
        var word = bits[cpu // 32]
        var active = (word & (UInt32(1) << UInt32(cpu % 32))) != 0
        if not active:
            cpu += 1
            continue
        var start = cpu
        cpu += 1
        while cpu < TUNE_MAX_CPUS:
            var w2 = bits[cpu // 32]
            var act = (w2 & (UInt32(1) << UInt32(cpu % 32))) != 0
            if not act:
                break
            cpu += 1
        if not first:
            out += ","
        first = False
        out += String(start)
        if cpu - 1 > start:
            out += "-"
            out += String(cpu - 1)
    return out^


def parse_thp_policy(text: String) -> String:
    """Extrae la política activa `[...]` de THP `enabled` (o primer token)."""
    var bytes = text.as_bytes()
    var n = len(bytes)
    var start = -1
    var end = -1
    for i in range(n):
        if bytes[i] == UInt8(91) and start < 0:  # '['
            start = i
        elif bytes[i] == UInt8(93) and start >= 0:  # ']'
            end = i
            break
    if start >= 0 and end > start:
        var out = String()
        for i in range(start + 1, end):
            out += chr(Int(bytes[i]))
        return out^
    var token = String()
    for i in range(n):
        var c = bytes[i]
        if c == UInt8(32) or c == UInt8(9) or c == UInt8(10):
            break
        token += chr(Int(c))
    return token^


def _contains_cpu[
    NG: Int
](cpus: Array[UInt32, NG], count: Int, value: UInt32) -> Bool:
    """Búsqueda lineal acotada de `value` en `cpus[0..count)`."""
    for i in range(count):
        if cpus[i] == value:
            return True
    return False


def cgroup_v2_available() -> Bool:
    """True si `/sys/fs/cgroup` es cgroup v2 unificado (`statfs` magic)."""
    comptime if not _IS_LINUX:
        return False
    var path = String(TUNE_CGROUP_ROOT)
    var buf = unsafe_stack_allocation[256, UInt8]()
    var rc = external_call["statfs", c_int, num_fixed_args=2](
        path.as_c_string_span(), UInt64(Int(buf))
    )
    if rc != 0:
        return False
    var f_type = buf.unsafe_bitcast[Int64]().unsafe_load(0)
    return (f_type & Int64(0xFFFFFFFF)) == _CGROUP2_SUPER_MAGIC


def cgroup_writable(root: String = "") -> Bool:
    """True si el proceso puede escribir en `/sys/fs/cgroup` (cgroup v2)."""
    if not cgroup_v2_available():
        return False
    comptime if not _IS_LINUX:
        return False
    var path = root + TUNE_CGROUP_ROOT + "/cgroup.controllers"
    var owned = String(path)
    var rc = external_call["access", c_int, num_fixed_args=2](
        owned.as_c_string_span(), c_int(2)
    )
    return rc == 0


def smt_siblings[
    NG: Int
](cpu: UInt32, mut out: Array[UInt32, NG], cap: Int, root: String = "",) -> Int:
    """Hermanos SMT de `cpu` (incluido él) según `thread_siblings_list`.

    Sin sysfs disponible devuelve `{cpu}`. Escritura acotada a `cap`, `NG` y
    `TUNE_MAX_CPUS`; devuelve el número escrito.
    """
    if cap <= 0:
        return 0
    var limit = cap
    if limit > TUNE_MAX_CPUS:
        limit = TUNE_MAX_CPUS
    if limit > NG:
        limit = NG
    if limit <= 0:
        return 0
    comptime if _IS_LINUX:
        var path = (
            root
            + "/sys/devices/system/cpu/cpu"
            + String(Int(cpu))
            + "/topology/thread_siblings_list"
        )
        var txt = read_text_or_empty(path)
        if txt.byte_length() > 0:
            var clist = parse_cpu_list(txt)
            var n = clist.count
            if n > limit:
                n = limit
            if n > 0:
                for i in range(n):
                    out[i] = clist.cpus[i]
                return n
    out[0] = cpu
    return 1


def irq_affinity_cpus[
    NG: Int
](mut out: Array[UInt32, NG], cap: Int, root: String = "") -> Int:
    """CPUs con afinidad de IRQ actual (`/proc/irq/*/smp_affinity`).

    Barrido acotado en Linux: primero prueba con los IRQ listados en
    `/proc/interrupts` (menos lecturas) y, si no hay lista, recorre
    `0..TUNE_IRQ_SCAN_LIMIT-1`. Devuelve el número de CPUs únicas escritas.
    """
    if cap <= 0:
        return 0
    var limit = cap
    if limit > TUNE_MAX_CPUS:
        limit = TUNE_MAX_CPUS
    if limit > NG:
        limit = NG
    if limit <= 0:
        return 0
    comptime if not _IS_LINUX:
        return 0
    var n = 0
    var candidates = Array[UInt32, _IRQ_MAX_CANDIDATES](fill=UInt32(0))
    var ncand = _parse_interrupt_irqs(candidates, _IRQ_MAX_CANDIDATES)
    var irq_root = root + TUNE_IRQ_ROOT
    var tmp = Array[UInt32, TUNE_MAX_CPUS](fill=UInt32(0))
    if ncand > 0:
        for ci in range(ncand):
            if n >= limit:
                break
            var irq = Int(candidates[ci])
            var path = irq_root + "/" + String(irq) + "/smp_affinity"
            var txt = read_text_or_empty(path)
            if txt.byte_length() == 0:
                continue
            var nc = parse_cpumask_hex(txt, tmp, TUNE_MAX_CPUS)
            for i in range(nc):
                if n >= limit:
                    break
                if not _contains_cpu(out, n, tmp[i]):
                    out[n] = tmp[i]
                    n += 1
        return n
    for irq in range(TUNE_IRQ_SCAN_LIMIT):
        if n >= limit:
            break
        var path = irq_root + "/" + String(irq) + "/smp_affinity"
        if not path_exists(path):
            continue
        var txt = read_text_or_empty(path)
        if txt.byte_length() == 0:
            continue
        var nc = parse_cpumask_hex(txt, tmp, TUNE_MAX_CPUS)
        for i in range(nc):
            if n >= limit:
                break
            if not _contains_cpu(out, n, tmp[i]):
                out[n] = tmp[i]
                n += 1
    return n


def cmdline_isolated_cpus[NG: Int](mut out: Array[UInt32, NG], cap: Int) -> Int:
    """CPUs aisladas por `isolcpus=` en `/proc/cmdline` (Linux).

    Devuelve 0 si no existe el parámetro o en macOS. Escritura acotada a
    `cap`, `NG` y `TUNE_MAX_CPUS`.
    """
    if cap <= 0:
        return 0
    var limit = cap
    if limit > TUNE_MAX_CPUS:
        limit = TUNE_MAX_CPUS
    if limit > NG:
        limit = NG
    if limit <= 0:
        return 0
    comptime if not _IS_LINUX:
        return 0
    var cmdline = read_text_or_empty("/proc/cmdline")
    if cmdline.byte_length() == 0:
        return 0
    for part in cmdline.split(" "):
        var token = String(part)
        if token.startswith("isolcpus="):
            var clist = parse_cpu_list(token)
            var n = clist.count
            if n > limit:
                n = limit
            for i in range(n):
                out[i] = clist.cpus[i]
            return n
    return 0


def _parse_interrupt_irqs(
    mut out: Array[UInt32, _IRQ_MAX_CANDIDATES], cap: Int
) -> Int:
    """Extrae los números de IRQ de la primera columna de `/proc/interrupts`."""
    if cap <= 0:
        return 0
    var text = read_text_or_empty("/proc/interrupts")
    if text.byte_length() == 0:
        return 0
    var n = 0
    for raw in text.split("\n"):
        var line = raw.strip()
        var b = line.as_bytes()
        if len(b) == 0:
            continue
        var i = 0
        var value = 0
        var digits = 0
        while i < len(b) and b[i] >= UInt8(48) and b[i] <= UInt8(57):
            value = value * 10 + Int(b[i] - UInt8(48))
            digits += 1
            i += 1
        if digits == 0:
            continue
        if i >= len(b) or b[i] != UInt8(58):  # ':'
            continue
        if n >= cap:
            break
        out[n] = UInt32(value)
        n += 1
    return n


def housekeeping_cpus[
    NG: Int
](mut out: Array[UInt32, NG], cap: Int, root: String = "") -> Int:
    """CPUs que el sistema usa para housekeeping (núcleo de CPU0 + IRQ).

    Incluye los hermanos SMT de CPU0 (siempre al menos CPU0) y las CPUs con
    afinidad de IRQ activa. Devuelve el número de CPUs únicas.
    """
    if cap <= 0:
        return 0
    var limit = cap
    if limit > TUNE_MAX_CPUS:
        limit = TUNE_MAX_CPUS
    if limit > NG:
        limit = NG
    if limit <= 0:
        return 0
    var n = smt_siblings(UInt32(0), out, limit, root)
    if n == 0:
        out[0] = UInt32(0)
        n = 1
    var irq = Array[UInt32, TUNE_MAX_CPUS](fill=UInt32(0))
    var ni = irq_affinity_cpus(irq, TUNE_MAX_CPUS, root)
    for i in range(ni):
        if n >= limit:
            break
        if not _contains_cpu(out, n, irq[i]):
            out[n] = irq[i]
            n += 1
    return n


struct TuningState(Copyable, Movable):
    """Estado previo de los mecanismos del kernel para revertirlos.

    Espeja los campos del estado del backend (cgroup, governor por CPU,
    `dma_fd`, THP, IRQ guardadas, throttling RT y workqueue) con tablas fijas.
    `root` permite apuntar a un árbol sysfs simulado en pruebas.
    """

    var root: String
    var cgroup_name: String
    var cgroup_created: Bool
    var cgroup_partitioned: Bool
    var cgroup_subtree_added: Bool
    var gov_saved: Bool
    var gov_prev: Array[String, TUNE_MAX_CPUS]
    var dma_fd: Int32
    var thp_saved: Bool
    var thp_prev: String
    var irq_saved: Int
    var irq_ids: Array[UInt32, TUNE_MAX_IRQS]
    var irq_prev: Array[String, TUNE_MAX_IRQS]
    var default_irq_saved: Bool
    var default_irq_prev: String
    var rt_throttling_saved: Bool
    var rt_throttling_prev: String
    var workqueue_saved: Bool
    var workqueue_prev: String

    def __init__(
        out self,
        root: String = "",
        cgroup_name: String = TUNE_DEFAULT_CGROUP,
    ):
        """Estado inactivo (`dma_fd = -1`, sin valores previos)."""
        self.root = String(root)
        self.cgroup_name = String(cgroup_name)
        self.cgroup_created = False
        self.cgroup_partitioned = False
        self.cgroup_subtree_added = False
        self.gov_saved = False
        self.gov_prev = Array[String, TUNE_MAX_CPUS](fill=String(""))
        self.dma_fd = Int32(-1)
        self.thp_saved = False
        self.thp_prev = String("")
        self.irq_saved = 0
        self.irq_ids = Array[UInt32, TUNE_MAX_IRQS](fill=UInt32(0))
        self.irq_prev = Array[String, TUNE_MAX_IRQS](fill=String(""))
        self.default_irq_saved = False
        self.default_irq_prev = String("")
        self.rt_throttling_saved = False
        self.rt_throttling_prev = String("")
        self.workqueue_saved = False
        self.workqueue_prev = String("")

    def _cgroup_path(self) -> String:
        """Ruta del cgroup dedicado del ajuste."""
        return self.root + TUNE_CGROUP_ROOT + "/" + self.cgroup_name

    def _destroy_cgroup(mut self):
        """Deshace el cgroup creado (mejor esfuerzo, idempotente)."""
        if self.cgroup_created:
            var cg = self._cgroup_path()
            _ = write_sysfs(cg + "/cpuset.cpus.partition", "member")
            _ = write_sysfs(cg + "/cpuset.cpus.exclusive", "\n")
            _ = write_sysfs(cg + "/cpuset.cpus", "\n")
            _ = _rmdir(cg)
            self.cgroup_created = False
            self.cgroup_partitioned = False
        if self.cgroup_subtree_added:
            var sub = self.root + TUNE_CGROUP_ROOT + "/cgroup.subtree_control"
            _ = write_sysfs(sub, "-cpuset")
            self.cgroup_subtree_added = False

    def apply_cpuset[
        NG: Int
    ](mut self, cpus: Array[UInt32, NG], count: Int) -> TuneOutcome:
        """Crea la partición `cpuset` aislada con `cpus` (idempotente)."""
        comptime if not _IS_LINUX:
            return TuneOutcome.unavailable
        if self.cgroup_created:
            return TuneOutcome.applied
        if count <= 0:
            return TuneOutcome.failed
        var base = self.root + TUNE_CGROUP_ROOT
        var controllers = read_text_or_empty(base + "/cgroup.controllers")
        if controllers.byte_length() == 0 or not ("cpuset" in controllers):
            return TuneOutcome.unavailable
        var sub_path = base + "/cgroup.subtree_control"
        var sub_txt = read_text_or_empty(sub_path)
        if not path_exists(sub_path) or not ("cpuset" in sub_txt):
            var err = write_sysfs(sub_path, "+cpuset")
            if err != 0:
                return TuneOutcome.failed
            self.cgroup_subtree_added = True
        var cg = self._cgroup_path()
        var mk = _mkdir(cg, 493)
        if mk != 0 and mk != _EEXIST:
            return TuneOutcome.failed
        self.cgroup_created = True
        var cpu_list = format_cpumask_list(cpus, count)
        var exclusive = cg + "/cpuset.cpus.exclusive"
        if path_exists(exclusive):
            var err_ex = write_sysfs(exclusive, cpu_list)
            if err_ex != 0:
                self._destroy_cgroup()
                return TuneOutcome.failed
        var cpus_path = cg + "/cpuset.cpus"
        if not path_exists(cpus_path):
            self._destroy_cgroup()
            return TuneOutcome.unavailable
        var err_cpus = write_sysfs(cpus_path, cpu_list)
        if err_cpus != 0:
            self._destroy_cgroup()
            return TuneOutcome.failed
        var part_path = cg + "/cpuset.cpus.partition"
        if not path_exists(part_path):
            self._destroy_cgroup()
            return TuneOutcome.unavailable
        if write_sysfs(part_path, "isolated") == 0:
            self.cgroup_partitioned = True
            return TuneOutcome.applied
        if write_sysfs(part_path, "root") == 0:
            self.cgroup_partitioned = True
            return TuneOutcome.applied
        self._destroy_cgroup()
        return TuneOutcome.failed

    def restore_cpuset(mut self) -> Bool:
        """Elimina la partición creada y restaura `cgroup.subtree_control`."""
        comptime if not _IS_LINUX:
            return True
        if not self.cgroup_created and not self.cgroup_subtree_added:
            return True
        var ok = True
        if self.cgroup_created:
            var cg = self._cgroup_path()
            _ = write_sysfs(cg + "/cpuset.cpus.partition", "member")
            _ = write_sysfs(cg + "/cpuset.cpus.exclusive", "\n")
            _ = write_sysfs(cg + "/cpuset.cpus", "\n")
            _ = _rmdir(cg)
            self.cgroup_created = False
            self.cgroup_partitioned = False
        if self.cgroup_subtree_added:
            var sub = self.root + TUNE_CGROUP_ROOT + "/cgroup.subtree_control"
            if write_sysfs(sub, "-cpuset") != 0:
                ok = False
            self.cgroup_subtree_added = False
        return ok

    def apply_irq_affinity[
        ND: Int, NH: Int
    ](
        mut self,
        dedicated: Array[UInt32, ND],
        n_dedicated: Int,
        housekeeping: Array[UInt32, NH],
        n_housekeeping: Int,
    ) -> TuneOutcome:
        """Mueve IRQs fuera de las CPUs dedicadas y fija el default.

        Guarda `smp_affinity` previo de cada IRQ modificada y de
        `/proc/irq/default_smp_affinity`. Las IRQs no movibles (p. ej. por
        CPU) se omiten; un fallo de permisos (`EACCES`/`EROFS`/`EBUSY`) se
        reporta como `failed`.
        """
        comptime if not _IS_LINUX:
            return TuneOutcome.unavailable
        if n_dedicated <= 0 or n_housekeeping <= 0:
            return TuneOutcome.unavailable
        if self.irq_saved > 0 or self.default_irq_saved:
            return TuneOutcome.applied
        var hk_hex = format_cpumask_hex(housekeeping, n_housekeeping)
        var perm_fail = False
        var found_any = False
        var irq_root = self.root + TUNE_IRQ_ROOT
        for irq in range(TUNE_IRQ_SCAN_LIMIT):
            if self.irq_saved >= TUNE_MAX_IRQS:
                break
            var path = irq_root + "/" + String(irq) + "/smp_affinity"
            if not path_exists(path):
                continue
            var txt = read_text_or_empty(path)
            if txt.byte_length() == 0:
                continue
            found_any = True
            var irq_cpus = Array[UInt32, TUNE_MAX_CPUS](fill=UInt32(0))
            var nc = parse_cpumask_hex(txt, irq_cpus, TUNE_MAX_CPUS)
            var overlaps = False
            for a in range(nc):
                var cpu = irq_cpus[a]
                for b in range(n_dedicated):
                    if dedicated[b] == cpu:
                        overlaps = True
                        break
                if overlaps:
                    break
            if not overlaps:
                continue
            var err = write_sysfs(path, hk_hex)
            if err == 0:
                self.irq_ids[self.irq_saved] = UInt32(irq)
                self.irq_prev[self.irq_saved] = String(txt.strip())
                self.irq_saved += 1
            elif err == _EACCES or err == _EROFS or err == _EBUSY:
                perm_fail = True
        var def_path = irq_root + "/default_smp_affinity"
        if path_exists(def_path):
            var def_txt = read_text_or_empty(def_path)
            if def_txt.byte_length() > 0:
                found_any = True
                var err_def = write_sysfs(def_path, hk_hex)
                if err_def == 0:
                    self.default_irq_prev = String(def_txt.strip())
                    self.default_irq_saved = True
                elif (
                    err_def == _EACCES or err_def == _EROFS or err_def == _EBUSY
                ):
                    perm_fail = True
        if perm_fail:
            return TuneOutcome.failed
        if not found_any:
            return TuneOutcome.unavailable
        return TuneOutcome.applied

    def restore_irq_affinity(mut self) -> Bool:
        """Restaura las máscaras de IRQ guardadas (idempotente)."""
        comptime if not _IS_LINUX:
            return True
        if self.irq_saved == 0 and not self.default_irq_saved:
            return True
        var ok = True
        var irq_root = self.root + TUNE_IRQ_ROOT
        var i = self.irq_saved - 1
        while i >= 0:
            var irq = Int(self.irq_ids[i])
            var path = irq_root + "/" + String(irq) + "/smp_affinity"
            if write_sysfs(path, self.irq_prev[i]) != 0:
                ok = False
            i -= 1
        if self.default_irq_saved:
            var def_path = irq_root + "/default_smp_affinity"
            if write_sysfs(def_path, self.default_irq_prev) != 0:
                ok = False
            self.default_irq_saved = False
        self.irq_saved = 0
        return ok

    def apply_governor[
        NG: Int
    ](mut self, cpus: Array[UInt32, NG], count: Int) -> TuneOutcome:
        """Fija el governor `performance` en las CPUs indicadas con cpufreq."""
        comptime if not _IS_LINUX:
            return TuneOutcome.unavailable
        if self.gov_saved:
            return TuneOutcome.applied
        var limit = count
        if limit <= 0:
            return TuneOutcome.unavailable
        if limit > NG:
            limit = NG
        var found = False
        var perm_fail = False
        var applied = 0
        for idx in range(limit):
            var cpu = Int(cpus[idx])
            if cpu < 0 or cpu >= TUNE_MAX_CPUS:
                continue
            var path = (
                self.root
                + "/sys/devices/system/cpu/cpu"
                + String(cpu)
                + "/cpufreq/scaling_governor"
            )
            if not path_exists(path):
                continue
            found = True
            var prev = String(read_text_or_empty(path).strip())
            if prev.byte_length() == 0:
                continue
            var err = write_sysfs(path, "performance")
            if err == 0:
                self.gov_prev[cpu] = prev
                applied += 1
            elif err == _EACCES or err == _EROFS or err == _EPERM:
                perm_fail = True
        if not found:
            return TuneOutcome.unavailable
        self.gov_saved = applied > 0
        if perm_fail:
            return TuneOutcome.failed
        if applied == 0:
            return TuneOutcome.unavailable
        return TuneOutcome.applied

    def restore_governor(mut self) -> Bool:
        """Restaura el governor previo de cada CPU (idempotente)."""
        comptime if not _IS_LINUX:
            return True
        if not self.gov_saved:
            return True
        var ok = True
        for cpu in range(TUNE_MAX_CPUS):
            if self.gov_prev[cpu].byte_length() == 0:
                continue
            var path = (
                self.root
                + "/sys/devices/system/cpu/cpu"
                + String(cpu)
                + "/cpufreq/scaling_governor"
            )
            if write_sysfs(path, self.gov_prev[cpu]) != 0:
                ok = False
            self.gov_prev[cpu] = String("")
        self.gov_saved = False
        return ok

    def apply_cstates(mut self) -> TuneOutcome:
        """Bloquea C-states manteniendo abierto `/dev/cpu_dma_latency`."""
        comptime if not _IS_LINUX:
            return TuneOutcome.unavailable
        if self.dma_fd >= 0:
            return TuneOutcome.applied
        var path = self.root + TUNE_DMA_LATENCY_PATH
        if not path_exists(path):
            return TuneOutcome.unavailable
        var owned = String(path)
        var fd = external_call["open", c_int, num_fixed_args=2](
            owned.as_c_string_span(), c_int(_O_WRONLY)
        )

        if fd < 0:
            if _errno_value() == _ENOENT:
                return TuneOutcome.unavailable
            return TuneOutcome.failed
        var value = Array[UInt8, 4](fill=UInt8(0))
        var rc = external_call["write", Int64](
            c_int(fd), value.unsafe_ptr(), c_size_t(4)
        )
        if rc != Int64(4):
            _ = external_call["close", c_int](c_int(fd))
            return TuneOutcome.failed
        self.dma_fd = Int32(fd)
        return TuneOutcome.applied

    def restore_cstates(mut self) -> Bool:
        """Libera el fd de `cpu_dma_latency` (rehabilita C-states)."""
        if self.dma_fd >= 0:
            _ = external_call["close", c_int](c_int(self.dma_fd))
            self.dma_fd = Int32(-1)
        return True

    def apply_thp(mut self) -> TuneOutcome:
        """Pone Transparent Huge Pages en `madvise` y guarda la política."""
        comptime if not _IS_LINUX:
            return TuneOutcome.unavailable
        if self.thp_saved:
            return TuneOutcome.applied
        var path = self.root + TUNE_THP_PATH
        if not path_exists(path):
            return TuneOutcome.unavailable
        var txt = read_text_or_empty(path)
        if txt.byte_length() == 0:
            return TuneOutcome.unavailable
        var prev = parse_thp_policy(txt)
        var err = write_sysfs(path, "madvise")
        if err != 0:
            if err == _EPERM:
                return TuneOutcome.failed
            return TuneOutcome.failed
        self.thp_prev = prev
        self.thp_saved = True
        return TuneOutcome.applied

    def restore_thp(mut self) -> Bool:
        """Restaura la política THP previa (idempotente)."""
        comptime if not _IS_LINUX:
            return True
        if not self.thp_saved:
            return True
        var ok = True
        if self.thp_prev.byte_length() > 0:
            if write_sysfs(self.root + TUNE_THP_PATH, self.thp_prev) != 0:
                ok = False
        self.thp_prev = String("")
        self.thp_saved = False
        return ok

    def apply_rt_throttling(mut self) -> TuneOutcome:
        """Desactiva el *throttling* de hilos RT (`sched_rt_runtime_us=-1`)."""
        comptime if not _IS_LINUX:
            return TuneOutcome.unavailable
        if self.rt_throttling_saved:
            return TuneOutcome.applied
        var path = self.root + TUNE_RT_RUNTIME_PATH
        if not path_exists(path):
            return TuneOutcome.unavailable
        var prev = String(read_text_or_empty(path).strip())
        if prev.byte_length() == 0:
            return TuneOutcome.unavailable
        if write_sysfs(path, "-1") != 0:
            return TuneOutcome.failed
        self.rt_throttling_prev = prev
        self.rt_throttling_saved = True
        return TuneOutcome.applied

    def restore_rt_throttling(mut self) -> Bool:
        """Restaura el valor previo de `sched_rt_runtime_us`."""
        comptime if not _IS_LINUX:
            return True
        if not self.rt_throttling_saved:
            return True
        var ok = True
        if self.rt_throttling_prev.byte_length() > 0:
            if (
                write_sysfs(
                    self.root + TUNE_RT_RUNTIME_PATH, self.rt_throttling_prev
                )
                != 0
            ):
                ok = False
        self.rt_throttling_prev = String("")
        self.rt_throttling_saved = False
        return ok

    def apply_workqueue_cpumask[
        NH: Int
    ](
        mut self, housekeeping: Array[UInt32, NH], n_housekeeping: Int
    ) -> TuneOutcome:
        """Restringe las workqueues no ligadas a las CPUs de housekeeping."""
        comptime if not _IS_LINUX:
            return TuneOutcome.unavailable
        if self.workqueue_saved:
            return TuneOutcome.applied
        if n_housekeeping <= 0:
            return TuneOutcome.unavailable
        var path = self.root + TUNE_WORKQUEUE_CPUMASK_PATH
        if not path_exists(path):
            return TuneOutcome.unavailable
        var prev = String(read_text_or_empty(path).strip())
        if prev.byte_length() == 0:
            return TuneOutcome.unavailable
        var mask = format_cpumask_hex(housekeeping, n_housekeeping)
        if write_sysfs(path, mask) != 0:
            return TuneOutcome.failed
        self.workqueue_prev = prev
        self.workqueue_saved = True
        return TuneOutcome.applied

    def restore_workqueue_cpumask(mut self) -> Bool:
        """Restaura la máscara previa de `workqueue/cpumask`."""
        comptime if not _IS_LINUX:
            return True
        if not self.workqueue_saved:
            return True
        var ok = True
        if self.workqueue_prev.byte_length() > 0:
            if (
                write_sysfs(
                    self.root + TUNE_WORKQUEUE_CPUMASK_PATH, self.workqueue_prev
                )
                != 0
            ):
                ok = False
        self.workqueue_prev = String("")
        self.workqueue_saved = False
        return ok

    def restore_all(mut self) -> Bool:
        """Revierte todos los mecanismos aplicados.

        El cgroup se deshace primero para que las CPUs dedicadas vuelvan al
        conjunto en línea antes de restaurar máscaras de IRQ y workqueues (el
        kernel acota esas máscaras a las CPUs no aisladas por cpuset).
        """
        var ok = True
        if not self.restore_cpuset():
            ok = False
        if not self.restore_irq_affinity():
            ok = False
        if not self.restore_governor():
            ok = False
        if not self.restore_cstates():
            ok = False
        if not self.restore_thp():
            ok = False
        if not self.restore_rt_throttling():
            ok = False
        if not self.restore_workqueue_cpumask():
            ok = False
        return ok
