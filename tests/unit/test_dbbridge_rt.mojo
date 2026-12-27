"""Pruebas unitarias del perfil de tiempo real determinista de DBBridge (T-212)."""

from std.testing import TestSuite, assert_equal, assert_true

from tux_framework.rt.policy import RtClass, RtMode
from tux_framework_db import DbRtProfile


def test_default_soft_profile_degradation() raises:
    var profile = DbRtProfile.apply(RtClass.io, RtMode.soft, False)
    assert_equal(profile.binding.requested_mode, RtMode.soft)
    assert_true(profile.binding.mode == RtMode.soft or profile.binding.mode == RtMode.none)
    if profile.binding.mode != profile.binding.requested_mode:
        assert_true(profile.degraded())
    assert_true(profile.restore())


def test_hard_degrades_without_preempt_rt() raises:
    var profile = DbRtProfile.apply(RtClass.io, RtMode.hard, False)
    assert_equal(profile.binding.requested_mode, RtMode.hard)
    if profile.binding.mode == RtMode.hard:
        assert_true(not profile.degraded())
    else:
        assert_true(profile.degraded())
        assert_true(not profile.is_hard())


def test_none_mode_is_noop() raises:
    var profile = DbRtProfile.apply(RtClass.io, RtMode.none, False)
    assert_equal(profile.binding.mode, RtMode.none)
    assert_true(not profile.degraded())
    assert_true(not profile.is_hard())
    assert_true(profile.restore())


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
