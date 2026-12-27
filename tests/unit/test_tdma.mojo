"""Pruebas unitarias de `tux_framework.rt.tdma` (TokenBucket y TdmaCycle)."""

from std.collections import Array
from std.testing import TestSuite, assert_equal, assert_false, assert_true

from tux_framework.rt.tdma import MAX_TDMA_WINDOWS, TdmaCycle, TokenBucket


def test_token_bucket_consume_and_refill() raises:
    var b = TokenBucket.create_by_rate(UInt64(1_000_000), UInt64(1000), UInt64(0))
    assert_equal(b.available(), UInt64(1000))
    assert_true(b.try_consume(UInt64(600), UInt64(0)))
    assert_equal(b.available(), UInt64(400))
    assert_false(b.try_consume(UInt64(500), UInt64(0)))
    # 1 ms a 1 MB/s = 1000 fichas; satura en burst=1000.
    b.refill(UInt64(1_000_000))
    assert_equal(b.available(), UInt64(1000))
    assert_equal(b.occupancy_percent(), UInt64(0))


def test_token_bucket_occupancy() raises:
    var b = TokenBucket.create_by_rate(UInt64(1000), UInt64(200), UInt64(0))
    assert_true(b.try_consume(UInt64(100), UInt64(0)))
    assert_equal(b.available(), UInt64(100))
    assert_equal(b.occupancy_percent(), UInt64(50))
    assert_true(b.try_consume(UInt64(100), UInt64(0)))
    assert_equal(b.occupancy_percent(), UInt64(100))
    b.reset(UInt64(5))
    assert_equal(b.available(), UInt64(200))
    assert_equal(b.last_refill_ns, UInt64(5))


def test_tdma_phase_and_windows() raises:
    var cycle = TdmaCycle(UInt64(1_000))
    var wins = Array[UInt64, MAX_TDMA_WINDOWS](fill=UInt64(0))
    wins[0] = UInt64(100)
    wins[1] = UInt64(200)
    wins[2] = UInt64(300)
    wins[3] = UInt64(400)
    cycle.set_windows(wins.unsafe_ptr(), 4)
    assert_equal(cycle.window_count, 4)
    assert_equal(cycle.phase_ns(UInt64(0)), UInt64(0))
    assert_equal(cycle.window_at(UInt64(0)), 0)
    assert_equal(cycle.window_at(UInt64(99)), 0)
    assert_equal(cycle.window_at(UInt64(100)), 1)
    assert_equal(cycle.window_at(UInt64(299)), 1)
    assert_equal(cycle.window_at(UInt64(300)), 2)
    assert_equal(cycle.window_at(UInt64(600)), 3)
    assert_equal(cycle.window_at(UInt64(999)), 3)
    assert_equal(cycle.phase_ns(UInt64(1_234)), UInt64(234))
    assert_equal(cycle.window_remaining_ns(UInt64(150)), UInt64(150))


def test_tdma_invalid_windows() raises:
    var cycle = TdmaCycle(UInt64(1_000))
    var wins = Array[UInt64, MAX_TDMA_WINDOWS](fill=UInt64(0))
    wins[0] = UInt64(500)
    var failed = False
    try:
        cycle.set_windows(wins.unsafe_ptr(), 1)
    except:
        failed = True
    assert_true(failed)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
