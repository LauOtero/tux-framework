"""Política y enlace de tiempo real duro y blando portable (`tux_framework.rt`).

Separa la *política* (qué kernel hay, qué núcleos reservar y qué prioridad
asignar a cada clase funcional) del *mecanismo* (aplicar `SCHED_FIFO`, afinidad,
`mlockall` en Linux o QoS en macOS) reutilizando las primitivas del framework:
`sched`, `fastclock`, `sys/power` y `sys/fs`.

Modos:
- **Duro (`RtMode.hard`)**: solo en Linux con kernel RT (`PREEMPT_RT` o nivel
  pleno) y plan con núcleos RT; exige aplicar prioridad, afinidad y bloqueo de
  memoria, y degrada a blando si alguno falla (p. ej. sin privilegios).
- **Blando (`RtMode.soft`)**: Linux estándar o macOS; aplica de forma
  best-effort `SCHED_FIFO` (Linux), afinidad (Linux), QoS de usuario (macOS) y
  admite el monitorizado con `TscClock`, `LatencyHistogram` y `Watchdog`.
- **Ninguno (`RtMode.none`)**: kernel no soportado o petición explícita.

Sin asignación dinámica en la ruta de política y con degradación segura: ninguna
llamada a este módulo lanza excepciones.
"""

from std.format import Writable, Writer
from std.ffi import c_int, external_call
from std.sys.info import CompilationTarget

from contracts.domain import OS
from tux_framework.rt.fastclock import mlock_all, pin_to_cpu
from tux_framework.rt.sched import (
    CpuList,
    isolated_cpus,
    online_cpus,
    parse_cpu_list,
    set_fifo_current,
)
from tux_framework.sys.fs import read_text_or_empty
from tux_framework.sys.power import KERNEL_MIN_MAJOR, parse_kernel_version

comptime _IS_MACOS = CompilationTarget.is_macos()
comptime _IS_LINUX = CompilationTarget.is_linux()

# --- Tiempo real -------------------------------------------------------------

comptime KERNEL_PREFERRED_MAJOR: Int = 7
comptime PREEMPT_RT_TAG: String = "PREEMPT_RT"

# --- Plan de núcleos ---------------------------------------------------------

comptime MIN_CORES_FOR_RT: Int = 3
"""Núcleos mínimos para reservar uno de tiempo real."""
comptime MIN_CORES_FOR_CONTROL: Int = 5
"""Núcleos mínimos para dedicar un núcleo exclusivo al ciclo de control."""
comptime NO_CPU: Int32 = -1
"""Centinela de «sin núcleo asignado»."""

# --- Prioridades POSIX (SCHED_FIFO 1..99, mayor valor = más prioritario) ----

comptime RT_PRIO_MIN: Int32 = 1
comptime RT_PRIO_MAX: Int32 = 99

comptime _QOS_CLASS_USER_INTERACTIVE: Int32 = 0x21


enum RtSupport(Equatable, ImplicitlyCopyable, Writable):
    """Nivel de soporte de tiempo real del sistema."""

    case none
    case basic
    case realtime
    case full

    def code(self) -> UInt8:
        """Código numérico estable (0=ninguno, 3=pleno)."""
        match self:
            case .none:
                return UInt8(0)
            case .basic:
                return UInt8(1)
            case .realtime:
                return UInt8(2)
            case .full:
                return UInt8(3)


enum RtMode(Equatable, ImplicitlyCopyable, Writable):
    """Modo efectivo o solicitado de tiempo real."""

    case none
    case soft
    case hard


enum RtClass(Equatable, ImplicitlyCopyable, Writable):
    """Clase funcional de un hilo de tiempo real."""

    case safety
    case control_cycle
    case clock_sync
    case profile_gen
    case motion
    case io
    case sensor
    case thermal


@fieldwise_init
struct KernelRtInfo(Copyable, Movable, Writable):
    """Capacidad de tiempo real del kernel y del sistema actual."""

    var major: Int
    var minor: Int
    var patch: Int
    var platform: OS
    var linux: Bool
    var preempt_rt: Bool
    var isolcpus: Bool
    var nohz_full: Bool
    var rcu_nocbs: Bool
    var isolated_cpus: CpuList
    var num_cpus: Int
    var support_level: RtSupport

    def isolated_cpu_count(self) -> Int:
        """Número de CPUs aisladas detectadas."""
        return self.isolated_cpus.count

    def is_rt_capable(self) -> Bool:
        """True si el kernel declara `PREEMPT_RT`."""
        return self.preempt_rt

    def is_supported(self) -> Bool:
        """True si el kernel tiene al menos soporte básico de tiempo real."""
        return self.support_level != RtSupport.none

    def supports_hard(self) -> Bool:
        """True si el kernel puede ofrecer tiempo real duro."""
        return (
            self.support_level == RtSupport.realtime
            or self.support_level == RtSupport.full
        )

    def mode(self) -> RtMode:
        """Modo máximo recomendado para este kernel."""
        match self.support_level:
            case .realtime:
                return RtMode.hard
            case .full:
                return RtMode.hard
            case .basic:
                return RtMode.soft
            case .none:
                return RtMode.none

    def write_to(self, mut writer: Some[Writer]):
        writer.write(
            t"kernel {self.major}.{self.minor}.{self.patch}"
            t" platform={self.platform} preempt_rt={self.preempt_rt}"
            t" support_level={self.support_level} cpus={self.num_cpus}"
            t" isolated_cpus={self.isolated_cpus.count}"
        )


@fieldwise_init
struct CorePlan(Copyable, Movable, Writable):
    """Reparto determinista de CPUs entre housekeeping y tiempo real."""

    var total_cpus: Int
    var housekeeping_cpus: CpuList
    var rt_cpus: CpuList
    var control_cpu: Int32
    var control_dedicated: Bool
    var isolated_from_kernel: Bool

    def num_rt_cores(self) -> Int:
        """Número de núcleos reservados para tiempo real."""
        return self.rt_cpus.count

    def has_rt(self) -> Bool:
        """True si el plan reserva al menos un núcleo RT."""
        return self.rt_cpus.count > 0

    def write_to(self, mut writer: Some[Writer]):
        writer.write(
            t"coreplan cpus={self.total_cpus}"
            t" housekeeping={self.housekeeping_cpus.count}"
            t" rt={self.rt_cpus.count} control_cpu={self.control_cpu}"
            t" control_dedicated={self.control_dedicated}"
            t" isolated_from_kernel={self.isolated_from_kernel}"
        )


@fieldwise_init
struct RtBinding(Copyable, Movable, ImplicitlyCopyable, Writable):
    """Resultado de aplicar la política RT al hilo actual."""

    var requested_mode: RtMode
    var mode: RtMode
    var degraded: Bool
    var cls: RtClass
    var priority: Int32
    var cpu: Int32
    var priority_applied: Bool
    var affinity_applied: Bool
    var memory_locked: Bool
    var dedicated: Bool

    def is_hard(self) -> Bool:
        """True si el enlace efectivo es de tiempo real duro."""
        return self.mode == RtMode.hard

    def write_to(self, mut writer: Some[Writer]):
        writer.write(
            t"rt req={self.requested_mode} mode={self.mode}"
            t" degraded={self.degraded} class={self.cls}"
            t" prio={self.priority} cpu={self.cpu}"
            t" prio_ok={self.priority_applied}"
            t" aff_ok={self.affinity_applied}"
            t" memlock={self.memory_locked} dedicated={self.dedicated}"
        )


def _cmdline_option(cmdline: String, key: String) -> String:
    """Valor de una opción `key=` en `/proc/cmdline` (vacío si no está)."""
    guard case .some(idx) = cmdline.find(key) else:
        return String("")
    var start = idx + key.byte_length()
    var n = cmdline.byte_length()
    var bytes = cmdline.as_bytes()
    var i = start
    while i < n:
        var c = bytes[i]
        if c == UInt8(32) or c == UInt8(10) or c == UInt8(9):
            break
        i += 1
    return String(cmdline[byte=start:i])


def parse_kernel_rt(
    version_text: String,
    cmdline: String,
    isolated_spec: String,
    total_cpus: Int,
    platform: OS,
) -> KernelRtInfo:
    """Construye `KernelRtInfo` a partir de textos ya leídos (determinista).

    Útil para pruebas con fixtures sin depender del host. Reutiliza
    `parse_kernel_version` y `parse_cpu_list` del framework.
    """
    var linux = platform == OS.linux
    var macos = platform == OS.macos
    var v = parse_kernel_version(version_text)
    var major = v[0]
    var minor = v[1]
    var patch = v[2]
    var preempt_rt = PREEMPT_RT_TAG in version_text
    var isolcpus = "isolcpus=" in cmdline
    var nohz_full = "nohz_full=" in cmdline
    var rcu_nocbs = "rcu_nocbs=" in cmdline
    var cpus = total_cpus
    if cpus <= 0:
        cpus = 1
    var isolated = parse_cpu_list(isolated_spec)
    var level = RtSupport.none
    if linux:
        if major < KERNEL_MIN_MAJOR:
            level = RtSupport.none
        elif major >= KERNEL_PREFERRED_MAJOR:
            level = RtSupport.full
        elif preempt_rt:
            level = RtSupport.realtime
        else:
            level = RtSupport.basic
    elif macos:
        # macOS no ofrece PREEMPT_RT ni aislamiento: soporte blando.
        level = RtSupport.basic
    return KernelRtInfo(
        major=major,
        minor=minor,
        patch=patch,
        platform=platform,
        linux=linux,
        preempt_rt=preempt_rt,
        isolcpus=isolcpus,
        nohz_full=nohz_full,
        rcu_nocbs=rcu_nocbs,
        isolated_cpus=isolated^,
        num_cpus=cpus,
        support_level=level,
    )


def detect_kernel_rt() -> KernelRtInfo:
    """Sondea el kernel actual y clasifica su capacidad de tiempo real.

    Lee `/proc/version`, `/proc/cmdline` y `/sys/devices/system/cpu/isolated`
    (con `/proc/cmdline` como respaldo) y usa `online_cpus()` para el total.
    Nunca lanza; en macOS devuelve soporte blando.
    """
    var platform = OS.other
    comptime if _IS_MACOS:
        platform = OS.macos
    else:
        comptime if _IS_LINUX:
            platform = OS.linux
    var version_text = read_text_or_empty("/proc/version")
    var cmdline = read_text_or_empty("/proc/cmdline")
    var isolated_spec = isolated_cpus()
    if isolated_spec.byte_length() == 0:
        isolated_spec = _cmdline_option(cmdline, "isolcpus=")
    return parse_kernel_rt(
        version_text, cmdline, isolated_spec, online_cpus(), platform
    )


def plan_cores(info: KernelRtInfo) -> CorePlan:
    """Calcula el reparto de núcleos housekeeping/RT a partir del kernel.

    - Con `isolcpus=`/núcleos aislados por el kernel: se respetan (excepto CPU0).
    - N >= 3: se reserva el último núcleo para RT.
    - N >= 5: se reserva además el penúltimo como núcleo dedicado al ciclo de
      control (`control_cpu`, `control_dedicated=True`).
    - CPU 0 nunca se asigna a tiempo real.
    """
    var total = info.num_cpus
    if total <= 0:
        total = 1
    var rt = CpuList()
    var from_kernel = False
    if info.isolated_cpu_count() > 0:
        from_kernel = True
        for i in range(info.isolated_cpu_count()):
            var cpu = Int(info.isolated_cpus.at(i))
            if cpu != 0 and cpu < total:
                rt.add(UInt32(cpu))
    elif total >= MIN_CORES_FOR_RT:
        rt.add(UInt32(total - 1))
        if total >= MIN_CORES_FOR_CONTROL:
            rt.add(UInt32(total - 2))
    var housekeeping = CpuList()
    for cpu in range(total):
        if not rt.contains(cpu):
            housekeeping.add(UInt32(cpu))
    var control: Int32 = NO_CPU
    var dedicated = False
    if rt.count >= 2:
        control = Int32(rt.at(1))
        dedicated = True
    elif rt.count == 1:
        control = Int32(rt.at(0))
    return CorePlan(
        total_cpus=total,
        housekeeping_cpus=housekeeping^,
        rt_cpus=rt^,
        control_cpu=control,
        control_dedicated=dedicated,
        isolated_from_kernel=from_kernel,
    )


def rt_priority(cls: RtClass) -> Int32:
    """Prioridad `SCHED_FIFO` (1..99) para la clase funcional `cls`."""
    match cls:
        case .safety:
            return 90
        case .control_cycle:
            return 85
        case .clock_sync:
            return 70
        case .profile_gen:
            return 60
        case .motion:
            return 55
        case .io:
            return 50
        case .sensor:
            return 45
        case .thermal:
            return 20


def requires_dedicated_core(cls: RtClass) -> Bool:
    """True si `cls` exige el núcleo RT dedicado (ciclo de control estricto)."""
    return cls == RtClass.control_cycle


def select_cpu(plan: CorePlan, cls: RtClass) -> Int32:
    """CPU del plan para `cls` (`NO_CPU` si el plan no reserva ninguna)."""
    if plan.rt_cpus.count == 0:
        return NO_CPU
    if requires_dedicated_core(cls) and plan.control_dedicated:
        return plan.control_cpu
    return Int32(plan.rt_cpus.at(0))


def effective_mode(
    info: KernelRtInfo, plan: CorePlan, requested: RtMode
) -> RtMode:
    """Modo efectivo alcanzable según kernel, plan y petición.

    `requested=hard` degrada a `soft` si el kernel no es duro o el plan no
    reserva núcleos RT; `soft` solo es posible con soporte básico o superior.
    """
    if requested == RtMode.none:
        return RtMode.none
    var supported = info.mode()
    if supported == RtMode.none:
        return RtMode.none
    if requested == RtMode.hard:
        if supported == RtMode.hard and plan.has_rt():
            return RtMode.hard
        return RtMode.soft
    return RtMode.soft


def _macos_set_qos() -> Bool:
    """Solicita QoS de usuario interactivo en el hilo actual (macOS)."""
    comptime if _IS_MACOS:
        var rc = external_call["pthread_set_qos_class_self_np", c_int](
            c_int(_QOS_CLASS_USER_INTERACTIVE), c_int(0)
        )
        return rc == 0
    else:
        return False


def _apply_priority(priority: Int32) -> Bool:
    """Aplica la prioridad RT al hilo actual (SCHED_FIFO o QoS macOS)."""
    comptime if _IS_MACOS:
        return _macos_set_qos()
    else:
        return set_fifo_current(Int(priority))


def bind_current(
    info: KernelRtInfo,
    plan: CorePlan,
    cls: RtClass,
    requested: RtMode = RtMode.soft,
    lock_memory: Bool = True,
) -> RtBinding:
    """Aplica la política RT al hilo actual con degradación segura.

    - En **Linux** intenta `SCHED_FIFO` con la prioridad de `cls`, fija afinidad
      al CPU seleccionado y bloquea memoria (`mlockall`) si `lock_memory`.
    - En **macOS** solicita QoS `USER_INTERACTIVE` (sin afinidad ni `mlockall`).
    - Si el modo efectivo es `hard` y falla la prioridad, la afinidad o el
      bloqueo de memoria solicitado, degrada a `soft` marcando `degraded=True`.

    Nunca lanza excepciones.
    """
    var priority = rt_priority(cls)
    var target = effective_mode(info, plan, requested)
    var degraded = requested != RtMode.none and target != requested
    if target == RtMode.none:
        return RtBinding(
            requested_mode=requested,
            mode=RtMode.none,
            degraded=degraded,
            cls=cls,
            priority=priority,
            cpu=NO_CPU,
            priority_applied=False,
            affinity_applied=False,
            memory_locked=False,
            dedicated=False,
        )
    var cpu = select_cpu(plan, cls)
    var priority_applied = _apply_priority(priority)
    var affinity_applied = False
    var memory_locked = False
    comptime if not _IS_MACOS:
        if cpu >= 0:
            try:
                pin_to_cpu(Int(cpu))
                affinity_applied = True
            except:
                affinity_applied = False
    if lock_memory:
        memory_locked = mlock_all() == 0
    if target == RtMode.hard:
        if (
            not priority_applied
            or not affinity_applied
            or (lock_memory and not memory_locked)
        ):
            target = RtMode.soft
            degraded = True
    var dedicated = (
        requires_dedicated_core(cls)
        and plan.control_dedicated
        and cpu == plan.control_cpu
        and cpu >= 0
    )
    return RtBinding(
        requested_mode=requested,
        mode=target,
        degraded=degraded,
        cls=cls,
        priority=priority,
        cpu=cpu,
        priority_applied=priority_applied,
        affinity_applied=affinity_applied,
        memory_locked=memory_locked,
        dedicated=dedicated,
    )


def bind_rt(
    cls: RtClass,
    requested: RtMode = RtMode.soft,
    lock_memory: Bool = True,
) -> RtBinding:
    """Conveniencia: sondea el kernel, planifica núcleos y enlaza el hilo."""
    var info = detect_kernel_rt()
    var plan = plan_cores(info)
    return bind_current(info, plan, cls, requested, lock_memory)
