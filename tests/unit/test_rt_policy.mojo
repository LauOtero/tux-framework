"""Pruebas de política y enlace de tiempo real duro/blando (`tux_framework.rt`)."""

from std.sys.info import CompilationTarget
from std.testing import TestSuite, assert_equal, assert_false, assert_true

from contracts.domain import OS
from tux_framework.rt.policy import (
    KernelRtInfo,
    MIN_CORES_FOR_CONTROL,
    MIN_CORES_FOR_RT,
    NO_CPU,
    RtClass,
    RtMode,
    RtSupport,
    bind_current,
    bind_rt,
    detect_kernel_rt,
    effective_mode,
    parse_kernel_rt,
    plan_cores,
    requires_dedicated_core,
    rt_priority,
    select_cpu,
)
from tux_framework.rt.sched import MAX_CPU_IDS, parse_cpu_list


def test_parse_cpu_list_fixed() raises:
    var l = parse_cpu_list("0-3,5,7-9")
    assert_equal(l.count, 8)
    assert_true(l.contains(0))
    assert_true(l.contains(3))
    assert_true(l.contains(5))
    assert_true(l.contains(9))
    assert_false(l.contains(4))
    assert_false(l.contains(-1))
    assert_equal(Int(l.at(0)), 0)
    assert_equal(Int(l.at(7)), 9)

    var with_tokens = parse_cpu_list("domain,managed_irq,2-3")
    assert_equal(with_tokens.count, 2)
    assert_equal(Int(with_tokens.at(0)), 2)
    assert_equal(Int(with_tokens.at(1)), 3)

    var empty = parse_cpu_list("")
    assert_equal(empty.count, 0)
    var dup = parse_cpu_list("1,1,2")
    assert_equal(dup.count, 2)
    assert_true(MAX_CPU_IDS >= 64)


def test_parse_kernel_rt_linux_levels() raises:
    var hard = parse_kernel_rt(
        "Linux version 6.8.0-rt (PREEMPT_RT)",
        "isolcpus=2-3 nohz_full=2-3 rcu_nocbs=2-3",
        "2-3",
        8,
        OS.linux,
    )
    assert_true(hard.linux)
    assert_equal(hard.platform, OS.linux)
    assert_equal(hard.major, 6)
    assert_equal(hard.minor, 8)
    assert_equal(hard.patch, 0)
    assert_true(hard.preempt_rt)
    assert_true(hard.isolcpus)
    assert_true(hard.nohz_full)
    assert_true(hard.rcu_nocbs)
    assert_equal(hard.isolated_cpu_count(), 2)
    assert_equal(hard.support_level, RtSupport.realtime)
    assert_equal(hard.support_level.code(), UInt8(2))
    assert_true(hard.is_rt_capable())
    assert_true(hard.is_supported())
    assert_true(hard.supports_hard())
    assert_equal(hard.mode(), RtMode.hard)

    var basic = parse_kernel_rt(
        "Linux version 6.8.0-generic", "", "", 8, OS.linux
    )
    assert_false(basic.preempt_rt)
    assert_equal(basic.support_level, RtSupport.basic)
    assert_equal(basic.support_level.code(), UInt8(1))
    assert_false(basic.supports_hard())
    assert_equal(basic.mode(), RtMode.soft)

    var old = parse_kernel_rt(
        "Linux version 4.19.0", "", "", 4, OS.linux
    )
    assert_equal(old.support_level, RtSupport.none)
    assert_equal(old.support_level.code(), UInt8(0))
    assert_false(old.is_supported())
    assert_equal(old.mode(), RtMode.none)

    var full = parse_kernel_rt(
        "Linux version 7.0.0", "", "", 8, OS.linux
    )
    assert_equal(full.support_level, RtSupport.full)
    assert_equal(full.support_level.code(), UInt8(3))
    assert_true(full.supports_hard())
    assert_equal(full.mode(), RtMode.hard)


def test_parse_kernel_rt_macos_and_other() raises:
    var mac = parse_kernel_rt("", "", "", 8, OS.macos)
    assert_false(mac.linux)
    assert_equal(mac.platform, OS.macos)
    assert_equal(mac.support_level, RtSupport.basic)
    assert_equal(mac.isolated_cpu_count(), 0)
    assert_false(mac.supports_hard())
    assert_equal(mac.mode(), RtMode.soft)
    assert_equal(mac.num_cpus, 8)

    var other = parse_kernel_rt("", "", "", 0, OS.other)
    assert_equal(other.support_level, RtSupport.none)
    assert_equal(other.mode(), RtMode.none)
    assert_equal(other.num_cpus, 1)


def _linux_info(cpus: Int, cmdline: String = "", isolated: String = "") -> KernelRtInfo:
    return parse_kernel_rt(
        "Linux version 6.8.0", cmdline, isolated, cpus, OS.linux
    )


def test_plan_cores_rules() raises:
    assert_true(MIN_CORES_FOR_RT == 3)
    assert_true(MIN_CORES_FOR_CONTROL == 5)

    var p2 = plan_cores(_linux_info(2))
    assert_false(p2.has_rt())
    assert_equal(p2.num_rt_cores(), 0)
    assert_equal(p2.control_cpu, NO_CPU)
    assert_false(p2.control_dedicated)
    assert_equal(p2.housekeeping_cpus.count, 2)
    assert_true(p2.housekeeping_cpus.contains(0))
    assert_true(p2.housekeeping_cpus.contains(1))
    assert_false(p2.isolated_from_kernel)

    var p3 = plan_cores(_linux_info(3))
    assert_true(p3.has_rt())
    assert_equal(p3.num_rt_cores(), 1)
    assert_equal(Int(p3.rt_cpus.at(0)), 2)
    assert_equal(p3.control_cpu, 2)
    assert_false(p3.control_dedicated)
    assert_equal(p3.housekeeping_cpus.count, 2)
    assert_false(p3.housekeeping_cpus.contains(2))

    var p5 = plan_cores(_linux_info(5))
    assert_equal(p5.num_rt_cores(), 2)
    assert_equal(Int(p5.rt_cpus.at(0)), 4)
    assert_equal(Int(p5.rt_cpus.at(1)), 3)
    assert_equal(p5.control_cpu, 3)
    assert_true(p5.control_dedicated)
    assert_equal(p5.housekeeping_cpus.count, 3)
    assert_true(p5.housekeeping_cpus.contains(0))

    var iso = _linux_info(8, "isolcpus=0,2,4", "0,2,4")
    var piso = plan_cores(iso)
    assert_true(piso.isolated_from_kernel)
    assert_equal(piso.num_rt_cores(), 2)
    assert_equal(Int(piso.rt_cpus.at(0)), 2)
    assert_equal(Int(piso.rt_cpus.at(1)), 4)
    assert_equal(piso.control_cpu, 4)
    assert_true(piso.control_dedicated)
    assert_true(piso.housekeeping_cpus.contains(0))
    assert_false(piso.housekeeping_cpus.contains(2))
    assert_false(piso.housekeeping_cpus.contains(4))


def test_priorities_and_dedicated() raises:
    assert_equal(rt_priority(RtClass.safety), 90)
    assert_equal(rt_priority(RtClass.control_cycle), 85)
    assert_equal(rt_priority(RtClass.clock_sync), 70)
    assert_equal(rt_priority(RtClass.profile_gen), 60)
    assert_equal(rt_priority(RtClass.motion), 55)
    assert_equal(rt_priority(RtClass.io), 50)
    assert_equal(rt_priority(RtClass.sensor), 45)
    assert_equal(rt_priority(RtClass.thermal), 20)
    assert_true(rt_priority(RtClass.safety) > rt_priority(RtClass.control_cycle))
    assert_true(rt_priority(RtClass.control_cycle) > rt_priority(RtClass.clock_sync))
    assert_true(rt_priority(RtClass.motion) > rt_priority(RtClass.io))
    assert_true(rt_priority(RtClass.io) > rt_priority(RtClass.sensor))
    assert_true(rt_priority(RtClass.sensor) > rt_priority(RtClass.thermal))
    assert_true(requires_dedicated_core(RtClass.control_cycle))
    assert_false(requires_dedicated_core(RtClass.safety))
    assert_false(requires_dedicated_core(RtClass.motion))
    assert_false(requires_dedicated_core(RtClass.thermal))

    var p5 = plan_cores(_linux_info(5))
    assert_equal(select_cpu(p5, RtClass.control_cycle), 3)
    assert_equal(select_cpu(p5, RtClass.safety), 4)
    assert_equal(select_cpu(p5, RtClass.motion), 4)
    var p2 = plan_cores(_linux_info(2))
    assert_equal(select_cpu(p2, RtClass.motion), NO_CPU)


def test_effective_mode_and_degradation() raises:
    var hard_info = parse_kernel_rt(
        "Linux version 6.8.0 (PREEMPT_RT)", "", "", 5, OS.linux
    )
    var p5 = plan_cores(hard_info)
    assert_equal(effective_mode(hard_info, p5, RtMode.hard), RtMode.hard)
    assert_equal(effective_mode(hard_info, p5, RtMode.soft), RtMode.soft)
    assert_equal(effective_mode(hard_info, p5, RtMode.none), RtMode.none)

    # Kernel duro pero sin núcleos RT planificados (N < 3) -> degrada a blando.
    var p2 = plan_cores(_linux_info(2))
    assert_equal(
        effective_mode(hard_info, p2, RtMode.hard), RtMode.soft
    )

    # Kernel estándar (blando) y petición dura -> blando.
    var soft_info = _linux_info(5)
    assert_equal(
        effective_mode(soft_info, p5, RtMode.hard), RtMode.soft
    )

    # Kernel no soportado -> ninguno.
    var old_info = parse_kernel_rt(
        "Linux version 4.19.0", "", "", 5, OS.linux
    )
    assert_equal(effective_mode(old_info, p5, RtMode.hard), RtMode.none)
    assert_equal(effective_mode(old_info, p5, RtMode.soft), RtMode.none)

    var mac_info = parse_kernel_rt("", "", "", 8, OS.macos)
    var mac_plan = plan_cores(mac_info)
    assert_equal(effective_mode(mac_info, mac_plan, RtMode.hard), RtMode.soft)
    assert_equal(effective_mode(mac_info, mac_plan, RtMode.soft), RtMode.soft)


def test_bind_current_degrades_without_side_effects() raises:
    var old_info = parse_kernel_rt(
        "Linux version 4.19.0", "", "", 5, OS.linux
    )
    var p5 = plan_cores(old_info)
    var b_none = bind_current(old_info, p5, RtClass.thermal, RtMode.hard, False)
    assert_equal(b_none.mode, RtMode.none)
    assert_true(b_none.degraded)
    assert_false(b_none.priority_applied)
    assert_false(b_none.affinity_applied)
    assert_false(b_none.memory_locked)
    assert_equal(b_none.cpu, NO_CPU)
    assert_false(b_none.is_hard())

    var soft_info = _linux_info(5)
    var p5s = plan_cores(soft_info)
    var b_off = bind_current(soft_info, p5s, RtClass.motion, RtMode.none, False)
    assert_equal(b_off.mode, RtMode.none)
    assert_false(b_off.degraded)
    assert_equal(b_off.cpu, NO_CPU)

    # Petición dura sin kernel duro: degrada a blando (sin bloquear memoria).
    var b_soft = bind_current(
        soft_info, p5s, RtClass.thermal, RtMode.hard, False
    )
    assert_equal(b_soft.mode, RtMode.soft)
    assert_true(b_soft.degraded)
    assert_equal(b_soft.priority, rt_priority(RtClass.thermal))
    assert_false(b_soft.is_hard())


def test_host_probe_and_plan_invariants() raises:
    var info = detect_kernel_rt()
    assert_true(info.num_cpus >= 1)
    assert_true(info.isolated_cpu_count() >= 0)
    assert_true(info.support_level.code() <= RtSupport.full.code())
    if CompilationTarget.is_macos():
        assert_equal(info.platform, OS.macos)
        assert_equal(info.support_level, RtSupport.basic)
        assert_equal(info.mode(), RtMode.soft)
    elif CompilationTarget.is_linux():
        assert_equal(info.platform, OS.linux)
    var plan = plan_cores(info)
    assert_true(plan.total_cpus >= 1)
    assert_true(plan.housekeeping_cpus.contains(0))
    assert_false(plan.rt_cpus.contains(0))
    if not plan.isolated_from_kernel and plan.total_cpus >= MIN_CORES_FOR_RT:
        assert_true(plan.has_rt())
    if plan.control_dedicated:
        assert_true(plan.control_cpu >= 0)
        assert_true(plan.rt_cpus.contains(Int(plan.control_cpu)))

    # bind_rt con modo none no aplica mecanismos ni altera el hilo.
    var b = bind_rt(RtClass.thermal, RtMode.none)
    assert_equal(b.mode, RtMode.none)
    assert_false(b.degraded)
    assert_equal(b.cpu, NO_CPU)
    assert_false(b.priority_applied)
    assert_false(b.affinity_applied)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
