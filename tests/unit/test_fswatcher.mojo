
"""Tests funcionales de fswatcher (Linux/macOS). Requiere /tmp escribible."""

from std.ffi import c_int, c_uint, external_call
from std.collections import Array
from std.collections.span import Span
from std.memory import MaybeUninit
from std.sys.info import platform_map
from std.testing import assert_true

from memory.arena import ArenaAllocator
from tux_framework.core.telemetry import Telemetry
from tux_framework.exec.reactor import Reactor
from tux_framework.sys.fswatcher import NativeFsWatcher, FsEvent, RING_SLOTS

comptime _O_CREATE_WRONLY_TRUNC = platform_map(
    "O_CREAT|O_WRONLY|O_TRUNC", linux=0x241, macos=0x601)
comptime _DIR = "/tmp/tux_fswatcher_test"


def _mkdir(var p: String):
    _ = external_call["mkdir", c_int](p.as_c_string_span(), c_uint(0o755))


def _touch(var p: String):
    var fd = external_call["open", c_int, num_fixed_args=3](
        p.as_c_string_span(), c_int(_O_CREATE_WRONLY_TRUNC), c_uint(0o644))
    if fd >= 0:
        _ = external_call["close", c_int](fd)


def _unlink(var p: String):
    _ = external_call["unlink", c_int](p.as_c_string_span())


def _rename(var a: String, var b: String):
    _ = external_call["rename", c_int](a.as_c_string_span(), b.as_c_string_span())


def _drain(
    mut w: NativeFsWatcher, mut r: Reactor, mut tel: Telemetry,
    mut storage: Array[MaybeUninit[FsEvent], RING_SLOTS],
) -> Int:
    return w.poll_wait(Span(storage), tel, r, timeout_ns=100_000_000)


def _has_kind(
    storage: Array[MaybeUninit[FsEvent], RING_SLOTS], n: Int, kind: Int
) -> Bool:
    var events = Span(storage)[:n].unsafe_assume_init()
    for i in range(n):
        match events[i]:
            case .created(_):
                if kind == 0: return True
            case .modified(_):
                if kind == 1: return True
            case .deleted(_):
                if kind == 2: return True
            case .renamed(_, _):
                if kind == 3: return True
            case .overflow():
                if kind == 4: return True
    return False


def main() raises:
    _mkdir(String(_DIR))
    var arena = ArenaAllocator(128 * 1024)
    var w = NativeFsWatcher(arena, String(_DIR))
    var r = Reactor.create()
    var tel = Telemetry()
    var storage = Array[MaybeUninit[FsEvent], RING_SLOTS]()

    # Crear
    _touch(String(_DIR) + "/a.txt")
    var n = _drain(w, r, tel, storage)
    assert_true(_has_kind(storage, n, 0), "debe detectar created")

    # Modificar
    _touch(String(_DIR) + "/a.txt")
    n = _drain(w, r, tel, storage)
    assert_true(_has_kind(storage, n, 1), "debe detectar modified")

    # Renombrar (mismo directorio → emparejamiento adyacente)
    _rename(String(_DIR) + "/a.txt", String(_DIR) + "/b.txt")
    n = _drain(w, r, tel, storage)
    assert_true(_has_kind(storage, n, 3), "debe detectar renamed")

    # Borrar
    _unlink(String(_DIR) + "/b.txt")
    n = _drain(w, r, tel, storage)
    assert_true(_has_kind(storage, n, 2), "debe detectar deleted")

    # Acotación: ráfaga > RING_SLOTS no desborda el anillo
    for i in range(RING_SLOTS + 64):
        _touch(String(_DIR) + "/f" + str(i))
    n = _drain(w, r, tel, storage)
    assert_true(n <= RING_SLOTS, "el anillo debe estar acotado")

    print("fswatcher: tests OK")