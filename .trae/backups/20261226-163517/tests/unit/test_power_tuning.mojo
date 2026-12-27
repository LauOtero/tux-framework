"""Pruebas de ajuste dinámico del kernel (`tux_framework.sys.tuning`).

Valida el parseo/formateo de máscaras CPU, la política THP y el ciclo
completo `apply`/`restore` de todos los mecanismos (cgroup cpuset, IRQ,
governor, C-states, THP, throttling RT y workqueue) contra un árbol sysfs
simulado bajo `/tmp` (sin privilegios). En macOS comprueba la degradación
segura (`unavailable`).
"""

from std.ffi import c_int, external_call
from std.pathlib import Path
from std.sys.info import CompilationTarget
from std.testing import TestSuite, assert_equal, assert_false, assert_true

from tux_framework.sys.tuning import (
    TuneOutcome,
    TuningState,
    cgroup_v2_available,
    cgroup_writable,
    format_cpumask_hex,
    format_cpumask_list,
    housekeeping_cpus,
    parse_cpumask_hex,
    parse_thp_policy,
    smt_siblings,
)

comptime FIXTURE: String = "/tmp/tux_framework_tuning_fixture"


def _mkdir(path: String):
    """Crea un directorio con `mkdir(2)` (ignora errores)."""
    var owned = String(path)
    _ = external_call["mkdir", c_int](owned.as_c_string_span(), Int(493))


def _unlink(path: String):
    """Elimina un fichero (ignora errores)."""
    var owned = String(path)
    _ = external_call["unlink", c_int](owned.as_c_string_span())


def _rmdir(path: String):
    """Elimina un directorio vacío (ignora errores)."""
    var owned = String(path)
    _ = external_call["rmdir", c_int](owned.as_c_string_span())


def _write(path: String, content: String) raises:
    """Escribe `content` creando el fichero si hace falta."""
    Path(path).write_text(content)


def _read(path: String) raises -> String:
    """Lee el contenido completo de `path`."""
    return Path(path).read_text()


def _governor_path(cpu: Int) -> String:
    """Ruta del governor de `cpu` en el árbol simulado."""
    return (
        FIXTURE
        + "/sys/devices/system/cpu/cpu"
        + String(cpu)
        + "/cpufreq/scaling_governor"
    )


def _prepare_fixture() raises:
    """Crea directorios y ficheros iniciales del árbol sysfs simulado."""
    _mkdir(FIXTURE)
    _mkdir(FIXTURE + "/sys")
    _mkdir(FIXTURE + "/sys/fs")
    _mkdir(FIXTURE + "/sys/fs/cgroup")
    _mkdir(FIXTURE + "/sys/fs/cgroup/tuxcorertd_rt")
    _mkdir(FIXTURE + "/proc")
    _mkdir(FIXTURE + "/proc/irq")
    _mkdir(FIXTURE + "/proc/irq/0")
    _mkdir(FIXTURE + "/proc/irq/1")
    _mkdir(FIXTURE + "/proc/sys")
    _mkdir(FIXTURE + "/proc/sys/kernel")
    _mkdir(FIXTURE + "/sys/devices")
    _mkdir(FIXTURE + "/sys/devices/system")
    _mkdir(FIXTURE + "/sys/devices/system/cpu")
    for c in range(4):
        _mkdir(FIXTURE + "/sys/devices/system/cpu/cpu" + String(c))
        _mkdir(FIXTURE + "/sys/devices/system/cpu/cpu" + String(c) + "/cpufreq")
    _mkdir(FIXTURE + "/sys/kernel")
    _mkdir(FIXTURE + "/sys/kernel/mm")
    _mkdir(FIXTURE + "/sys/kernel/mm/transparent_hugepage")
    _mkdir(FIXTURE + "/sys/devices/virtual")
    _mkdir(FIXTURE + "/sys/devices/virtual/workqueue")
    _mkdir(FIXTURE + "/dev")

    _write(
        FIXTURE + "/sys/fs/cgroup/cgroup.controllers",
        "cpuset cpu io memory\n",
    )
    _write(FIXTURE + "/sys/fs/cgroup/cgroup.subtree_control", "cpu\n")
    var cg = FIXTURE + "/sys/fs/cgroup/tuxcorertd_rt"
    _write(cg + "/cpuset.cpus", "")
    _write(cg + "/cpuset.cpus.exclusive", "")
    _write(cg + "/cpuset.cpus.partition", "member")
    _write(cg + "/cgroup.procs", "")
    _write(FIXTURE + "/proc/irq/0/smp_affinity", "ffff\n")
    _write(FIXTURE + "/proc/irq/1/smp_affinity", "ff0f\n")
    _write(FIXTURE + "/proc/irq/default_smp_affinity", "ffff\n")
    for c in range(4):
        _write(_governor_path(c), "powersave\n")
    _write(
        FIXTURE + "/sys/kernel/mm/transparent_hugepage/enabled",
        "[always] madvise never\n",
    )
    _write(FIXTURE + "/proc/sys/kernel/sched_rt_runtime_us", "1000000\n")
    _write(FIXTURE + "/sys/devices/virtual/workqueue/cpumask", "ffff\n")
    _write(FIXTURE + "/dev/cpu_dma_latency", "")


def _cleanup_fixture():
    """Elimina ficheros y directorios del árbol simulado."""
    var cg = FIXTURE + "/sys/fs/cgroup/tuxcorertd_rt"
    _unlink(cg + "/cpuset.cpus")
    _unlink(cg + "/cpuset.cpus.exclusive")
    _unlink(cg + "/cpuset.cpus.partition")
    _unlink(cg + "/cgroup.procs")
    _rmdir(cg)
    _unlink(FIXTURE + "/sys/fs/cgroup/cgroup.controllers")
    _unlink(FIXTURE + "/sys/fs/cgroup/cgroup.subtree_control")
    _rmdir(FIXTURE + "/sys/fs/cgroup")
    _unlink(FIXTURE + "/proc/irq/0/smp_affinity")
    _unlink(FIXTURE + "/proc/irq/1/smp_affinity")
    _unlink(FIXTURE + "/proc/irq/default_smp_affinity")
    _rmdir(FIXTURE + "/proc/irq/0")
    _rmdir(FIXTURE + "/proc/irq/1")
    _rmdir(FIXTURE + "/proc/irq")
    _unlink(FIXTURE + "/proc/sys/kernel/sched_rt_runtime_us")
    _rmdir(FIXTURE + "/proc/sys/kernel")
    _rmdir(FIXTURE + "/proc/sys")
    _rmdir(FIXTURE + "/proc")
    for c in range(4):
        _unlink(_governor_path(c))
        _rmdir(FIXTURE + "/sys/devices/system/cpu/cpu" + String(c) + "/cpufreq")
        _rmdir(FIXTURE + "/sys/devices/system/cpu/cpu" + String(c))
    _rmdir(FIXTURE + "/sys/devices/system/cpu")
    _unlink(FIXTURE + "/sys/devices/virtual/workqueue/cpumask")
    _rmdir(FIXTURE + "/sys/devices/virtual/workqueue")
    _rmdir(FIXTURE + "/sys/devices/virtual")
    _rmdir(FIXTURE + "/sys/devices/system")
    _rmdir(FIXTURE + "/sys/devices")
    _unlink(FIXTURE + "/sys/kernel/mm/transparent_hugepage/enabled")
    _rmdir(FIXTURE + "/sys/kernel/mm/transparent_hugepage")
    _rmdir(FIXTURE + "/sys/kernel/mm")
    _rmdir(FIXTURE + "/sys/kernel")
    _unlink(FIXTURE + "/dev/cpu_dma_latency")
    _rmdir(FIXTURE + "/dev")
    _rmdir(FIXTURE + "/sys/fs")
    _rmdir(FIXTURE + "/sys")
    _rmdir(FIXTURE)


def test_cpumask_and_thp_helpers() raises:
    # parse_cpumask_hex: mascara de 16 bits con CPUs 0-3 y 8-15.
    var out = Array[UInt32, 32](fill=UInt32(0))
    var n = parse_cpumask_hex("ff0f", out, 32)
    assert_equal(n, 12)
    assert_equal(out[0], UInt32(0))
    assert_equal(out[3], UInt32(3))
    assert_equal(out[4], UInt32(8))
    assert_equal(out[11], UInt32(15))
    # Grupos de 32 bits: el grupo alto primero.
    var n2 = parse_cpumask_hex("00000008,0000000f", out, 32)
    assert_equal(n2, 5)
    assert_equal(out[4], UInt32(35))
    assert_equal(parse_cpumask_hex("", out, 32), 0)
    assert_equal(parse_cpumask_hex("0", out, 32), 0)

    # Lista de CPUs en formato cpuset (rangos).
    var cpus = Array[UInt32, 16](fill=UInt32(0))
    cpus[0] = 4
    cpus[1] = 5
    cpus[2] = 6
    cpus[3] = 7
    assert_equal(format_cpumask_list(cpus, 4), "4-7")
    assert_equal(format_cpumask_list(cpus, 0), "")
    var mixed = Array[UInt32, 16](fill=UInt32(0))
    mixed[0] = 0
    mixed[1] = 1
    mixed[2] = 2
    mixed[3] = 3
    mixed[4] = 8
    mixed[5] = 9
    assert_equal(format_cpumask_list(mixed, 6), "0-3,8-9")

    # Máscara hexadecimal: grupo alto sin ceros y bajos con 8 dígitos.
    assert_equal(format_cpumask_hex(cpus, 4), "f0")
    var wide = Array[UInt32, 16](fill=UInt32(0))
    wide[0] = 0
    wide[1] = 1
    wide[2] = 2
    wide[3] = 3
    wide[4] = 35
    assert_equal(format_cpumask_hex(wide, 5), "8,0000000f")
    var rt = Array[UInt32, 32](fill=UInt32(0))
    assert_equal(parse_cpumask_hex(format_cpumask_hex(wide, 5), rt, 32), 5)
    assert_equal(rt[4], UInt32(35))

    # Política activa de Transparent Huge Pages.
    assert_equal(
        parse_thp_policy("always [madvise] never\n"), String("madvise")
    )
    assert_equal(parse_thp_policy("[always] madvise never\n"), String("always"))
    assert_equal(parse_thp_policy("never\n"), String("never"))


def test_tuning_topology_probes() raises:
    comptime if not CompilationTarget.is_linux():
        assert_false(cgroup_v2_available())
        assert_false(cgroup_writable())
        return
    var sib = Array[UInt32, 8](fill=UInt32(0))
    var ns = smt_siblings(UInt32(0), sib, 8)
    assert_true(ns >= 1)
    var has0 = False
    for i in range(ns):
        if sib[i] == UInt32(0):
            has0 = True
    assert_true(has0)
    var hk = Array[UInt32, 64](fill=UInt32(0))
    var nhk = housekeeping_cpus(hk, 64)
    assert_true(nhk >= 1)
    has0 = False
    for i in range(nhk):
        if hk[i] == UInt32(0):
            has0 = True
    assert_true(has0)
    # cgroup v2: si se puede escribir, debe existir el controlador.
    if cgroup_writable():
        assert_true(cgroup_v2_available())


def test_tuning_missing_root_degrades() raises:
    comptime if not CompilationTarget.is_linux():
        var st0 = TuningState()
        var cpus0 = Array[UInt32, 4](fill=UInt32(0))
        assert_true(st0.apply_cpuset(cpus0, 1) == TuneOutcome.unavailable)
        assert_true(st0.restore_all())
        return
    var absent = String("/tmp/tux_framework_tuning_fixture_absent")
    var st = TuningState(String(absent), String("g"))
    var dedicated = Array[UInt32, 4](fill=UInt32(0))
    dedicated[0] = 4
    dedicated[1] = 5
    dedicated[2] = 6
    dedicated[3] = 7
    var hk = Array[UInt32, 4](fill=UInt32(0))
    hk[0] = 0
    hk[1] = 1
    hk[2] = 2
    hk[3] = 3
    assert_true(st.apply_cpuset(dedicated, 4) == TuneOutcome.unavailable)
    assert_true(
        st.apply_irq_affinity(dedicated, 4, hk, 4) == TuneOutcome.unavailable
    )
    assert_true(st.apply_governor(hk, 4) == TuneOutcome.unavailable)
    assert_true(st.apply_cstates() == TuneOutcome.unavailable)
    assert_true(st.apply_thp() == TuneOutcome.unavailable)
    assert_true(st.apply_rt_throttling() == TuneOutcome.unavailable)
    assert_true(st.apply_workqueue_cpumask(hk, 4) == TuneOutcome.unavailable)
    assert_true(st.restore_all())


def test_tuning_apply_restore_fixture() raises:
    comptime if not CompilationTarget.is_linux():
        return
    _cleanup_fixture()
    _prepare_fixture()
    var dedicated = Array[UInt32, 4](fill=UInt32(0))
    dedicated[0] = 4
    dedicated[1] = 5
    dedicated[2] = 6
    dedicated[3] = 7
    var hk = Array[UInt32, 16](fill=UInt32(0))
    hk[0] = 0
    hk[1] = 1
    hk[2] = 2
    hk[3] = 3
    for i in range(8):
        hk[4 + i] = UInt32(8 + i)
    var gov_cpus = Array[UInt32, 4](fill=UInt32(0))
    gov_cpus[0] = 0
    gov_cpus[1] = 1
    gov_cpus[2] = 2
    gov_cpus[3] = 3

    var st = TuningState(String(FIXTURE), String("tuxcorertd_rt"))
    var cg = FIXTURE + "/sys/fs/cgroup/tuxcorertd_rt"
    var irq0 = FIXTURE + "/proc/irq/0/smp_affinity"
    var irq1 = FIXTURE + "/proc/irq/1/smp_affinity"
    var irq_def = FIXTURE + "/proc/irq/default_smp_affinity"
    var thp = FIXTURE + "/sys/kernel/mm/transparent_hugepage/enabled"
    var rt = FIXTURE + "/proc/sys/kernel/sched_rt_runtime_us"
    var wq = FIXTURE + "/sys/devices/virtual/workqueue/cpumask"

    # 1) cgroup v2 cpuset con partición aislada.
    assert_true(st.apply_cpuset(dedicated, 4) == TuneOutcome.applied)
    assert_true(st.cgroup_created)
    assert_true(st.cgroup_partitioned)
    assert_equal(_read(cg + "/cpuset.cpus.exclusive"), "4-7")
    assert_equal(_read(cg + "/cpuset.cpus"), "4-7")
    assert_equal(_read(cg + "/cpuset.cpus.partition"), "isolated")
    assert_true(
        "cpuset" in _read(FIXTURE + "/sys/fs/cgroup/cgroup.subtree_control")
    )
    # Idempotente.
    assert_true(st.apply_cpuset(dedicated, 4) == TuneOutcome.applied)

    # 2) IRQ fuera de las CPUs dedicadas y máscara por defecto.
    assert_true(
        st.apply_irq_affinity(dedicated, 4, hk, 12) == TuneOutcome.applied
    )
    assert_equal(st.irq_saved, 1)
    assert_true(st.default_irq_saved)
    assert_equal(_read(irq0), "ff0f")
    assert_equal(_read(irq1).strip(), "ff0f")
    assert_equal(_read(irq_def), "ff0f")

    # 3) Governor performance por CPU.
    assert_true(st.apply_governor(gov_cpus, 4) == TuneOutcome.applied)
    assert_true(st.gov_saved)
    for c in range(4):
        assert_equal(_read(_governor_path(c)), "performance")

    # 4) C-states bloqueados.
    assert_true(st.apply_cstates() == TuneOutcome.applied)
    assert_true(st.dma_fd >= 0)

    # 5) THP a madvise.
    assert_true(st.apply_thp() == TuneOutcome.applied)
    assert_true(st.thp_saved)
    assert_equal(_read(thp), "madvise")

    # 6) Throttling RT desactivado.
    assert_true(st.apply_rt_throttling() == TuneOutcome.applied)
    assert_true(st.rt_throttling_saved)
    assert_equal(_read(rt), "-1")

    # 7) Workqueues sin ligar restringidas a housekeeping.
    assert_true(st.apply_workqueue_cpumask(hk, 12) == TuneOutcome.applied)
    assert_true(st.workqueue_saved)
    assert_equal(_read(wq), "ff0f")

    # Restauración exacta de todos los mecanismos.
    assert_true(st.restore_all())
    assert_false(st.cgroup_created)
    assert_false(st.cgroup_partitioned)
    assert_false(st.gov_saved)
    assert_false(st.thp_saved)
    assert_false(st.rt_throttling_saved)
    assert_false(st.workqueue_saved)
    assert_false(st.default_irq_saved)
    assert_equal(st.irq_saved, 0)
    assert_equal(st.dma_fd, Int32(-1))
    assert_equal(_read(cg + "/cpuset.cpus.partition"), "member")
    assert_equal(_read(cg + "/cpuset.cpus"), "\n")
    assert_equal(_read(irq0), "ffff")
    assert_equal(_read(irq1).strip(), "ff0f")
    assert_equal(_read(irq_def), "ffff")
    for c in range(4):
        assert_equal(_read(_governor_path(c)), "powersave")
    assert_equal(_read(thp), "always")
    assert_equal(_read(rt), "1000000")
    assert_equal(_read(wq), "ffff")
    # Segunda restauración: idempotente.
    assert_true(st.restore_all())
    _cleanup_fixture()


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
