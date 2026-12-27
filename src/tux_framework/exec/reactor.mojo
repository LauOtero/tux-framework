"""Reactor nativo-kernel y reloj de alta precisión para el planificador (`tux_framework.exec`).

Portable Linux/macOS y multi-arquitectura (x86_64, ARM64, RISC-V 64,
LoongArch64):

- **Reloj hardware:** `read_hw_cycles()` usa `llvm.readcyclecounter`
  (RDTSC/RDTSCP en x86, CNTVCT_EL0 en ARM64, RDCYCLE en RISC-V, RDTIME en
  LoongArch). La conversión a nanosegundos se delega en `TscClock` (Q32.32).
- **Relajación de pipeline:** `cpu_relax()` emite PAUSE (x86), YIELD
  (`llvm.aarch64.hint(1)`) o PAUSE/Zihintpause (RISC-V) en compilación; en el
  resto usa una lectura de contador sin efecto útil.
- **Reactores:** Linux usa `io_uring` (SQPOLL si el kernel lo permite, con
  `io_uring_enter` de wakeup solo cuando el anillo lo pide) y degrada a
  `epoll`/`eventfd`; macOS usa `kqueue` con despertador de usuario
  (`EVFILT_USER`/`NOTE_TRIGGER`) y timeout en nanosegundos (`kevent`). Si no hay
  reactor del sistema queda el modo `busy` con pausa portable (`usleep`/spin).

Sin asignación dinámica en el camino caliente y con degradación segura: el
constructor estático `Reactor.create()` nunca lanza.
"""

from std.atomic import Atomic, Ordering
from std.ffi import c_int, c_size_t, external_call
from std.memory import MutPointer
from std.origin import MutUnsafeUntrackedOrigin
from std.sys.info import CompilationTarget
from std.sys.intrinsics import llvm_intrinsic
from std.time import perf_counter_ns

from contracts.capabilities import CapabilitySet
from tux_framework.rt.fastclock import TscClock

comptime _IS_MACOS = CompilationTarget.is_macos()
comptime _IS_LINUX = CompilationTarget.is_linux()
comptime _IS_X86 = CompilationTarget.is_x86()
comptime _IS_ARM = CompilationTarget.is_arm()
comptime _IS_RISCV = CompilationTarget.is_riscv()

comptime SPIN_BUDGET_CYCLES: UInt64 = 4000
"""Presupuesto de micro-spin (~1.3-2 µs según frecuencia del contador)."""
comptime PARK_SLICE_NS: UInt64 = 50_000
"""Rebanada máxima de aparcamiento en el reactor (50 µs)."""

# --- FFI de Linux ------------------------------------------------------------
comptime _EPOLL_CREATE_CLOEXEC: Int32 = 0x80000
comptime _EPOLL_CTL_ADD: Int32 = 1
comptime _EPOLL_CTL_DEL: Int32 = 2
comptime _EPOLLIN: UInt32 = 1
comptime _EFD_CLOEXEC: Int32 = 0x80000
comptime _EFD_NONBLOCK: Int32 = 0x800
comptime _PROT_READ_WRITE: Int32 = 3
comptime _MAP_SHARED: Int32 = 1

comptime _SYS_IO_URING_SETUP: Int64 = 425
comptime _SYS_IO_URING_ENTER: Int64 = 426
comptime _IORING_SETUP_SQPOLL: UInt32 = 2
comptime _IORING_ENTER_SQ_WAKEUP: UInt64 = 2
comptime _IORING_OFF_CQ_RING: Int = 0x8000000
comptime _IORING_OFF_SQES: Int = 0x10000000
comptime _IORING_OP_POLL_ADD: UInt8 = 6
comptime _IORING_OP_POLL_REMOVE: UInt8 = 7
comptime _POLLIN: UInt32 = 1

# --- FFI de macOS (kqueue) ---------------------------------------------------
comptime _EV_ADD: UInt16 = 0x0001
comptime _EV_ENABLE: UInt16 = 0x0004
comptime _EV_CLEAR: UInt16 = 0x0020
comptime _EVFILT_USER: Int16 = -10
comptime _NOTE_TRIGGER: UInt32 = 0x01000000
comptime _KEVENT_BYTES: Int = 32
comptime _TIMESPEC_BYTES: Int = 16


enum ReactorKind(Equatable, ImplicitlyCopyable, Writable):
    """Reactor activo seleccionado en tiempo de ejecución."""

    case busy
    case epoll
    case io_uring
    case kqueue


@inline(.always)
def read_hw_cycles() -> UInt64:
    """Contador de ciclos hardware de la ISA actual (1-3 ciclos, sin syscall)."""
    return llvm_intrinsic[
        "llvm.readcyclecounter", UInt64, has_side_effect=True
    ]()


@inline(.always)
def cpu_relax() -> None:
    """Relajación de pipeline específica de ISA (PAUSE / YIELD / Zihintpause)."""
    comptime if _IS_X86:
        llvm_intrinsic["llvm.x86.sse2.pause", NoneType, has_side_effect=True]()
    elif _IS_ARM:
        llvm_intrinsic["llvm.aarch64.hint", NoneType, Int32, has_side_effect=True](
            Int32(1)
        )
    elif _IS_RISCV:
        llvm_intrinsic["llvm.riscv.pause", NoneType, has_side_effect=True]()
    else:
        _ = llvm_intrinsic[
            "llvm.readcyclecounter", UInt64, has_side_effect=False
        ]()


@inline(.always)
def _flag_is_set(flag_addr: Int) -> Bool:
    """Lectura atómica acquire de un flag `UInt32` en memoria compartida."""
    if flag_addr == 0:
        return False
    var p = MutPointer[UInt32, MutUnsafeUntrackedOrigin](
        unsafe_from_address=flag_addr
    )
    return Atomic.load[ordering=Ordering.acquire](p.as_imm()) != UInt32(0)


def _syscall6(
    number: Int64,
    a1: UInt64,
    a2: UInt64,
    a3: UInt64,
    a4: UInt64,
    a5: UInt64,
    a6: UInt64,
) -> Int64:
    """Invocación `syscall(2)` con seis argumentos (misma firma en el módulo)."""
    return external_call["syscall", Int64, num_fixed_args=7](
        number, a1, a2, a3, a4, a5, a6
    )


def _close_fd(fd: Int32):
    if fd >= 0:
        _ = external_call["close", c_int](c_int(fd))


def _mmap_fd(fd: Int32, length: Int, offset: Int) -> Int64:
    return external_call["mmap", Int64](
        UInt64(0),
        c_size_t(length),
        c_int(_PROT_READ_WRITE),
        c_int(_MAP_SHARED),
        c_int(fd),
        Int64(offset),
    )


def _munmap_addr(addr: Int, length: Int):
    if addr != 0 and length > 0:
        _ = external_call["munmap", c_int](
            UInt64(addr), c_size_t(length)
        )


def _kevent(
    kq: Int32,
    changes_addr: UInt64,
    nchanges: Int,
    events_addr: UInt64,
    nevents: Int,
    timeout_addr: UInt64,
) -> Int32:
    """Wrapper consistente de `kevent(2)` (solo se emite en macOS)."""
    comptime if _IS_MACOS:
        return Int32(
            external_call["kevent", c_int, num_fixed_args=6](
                c_int(kq),
                changes_addr,
                c_int(nchanges),
                events_addr,
                c_int(nevents),
                timeout_addr,
            )
        )
    else:
        return Int32(-1)


@align(64)
struct _IoUringParams(Movable):
    """`struct io_uring_params` (120 B) alineado a 64 B (requisito del kernel)."""

    var words: Array[UInt32, 32]

    def __init__(out self):
        self.words = Array[UInt32, 32](fill=UInt32(0))


struct Reactor(Movable):
    """Reactor determinista Linux (`io_uring`/`epoll`) o macOS (`kqueue`)."""

    var kind: ReactorKind
    # Descriptor de epoll (Linux) o kqueue (macOS); -1 si no disponible.
    var _epfd: Int32
    # eventfd de despertador en Linux; -1 si no disponible.
    var _wakefd: Int32
    # Anillo io_uring (sólo si kind == io_uring).
    var _ring_fd: Int32
    var _sq_addr: Int
    var _cq_addr: Int
    var _sqes_addr: Int
    var _sq_map_len: Int
    var _cq_map_len: Int
    var _sqes_map_len: Int
    var _single_mmap: Bool
    var _sqpoll: Bool
    var _sq_entries: UInt32
    var _cq_entries: UInt32
    var _sq_head_off: Int
    var _sq_tail_off: Int
    var _sq_mask_off: Int
    var _sq_flags_off: Int
    var _sq_array_off: Int
    var _cq_head_off: Int
    var _cq_tail_off: Int
    var _cq_mask_off: Int
    var _cqes_off: Int

    def __init__(out self):
        self.kind = ReactorKind.busy
        self._epfd = Int32(-1)
        self._wakefd = Int32(-1)
        self._ring_fd = Int32(-1)
        self._sq_addr = 0
        self._cq_addr = 0
        self._sqes_addr = 0
        self._sq_map_len = 0
        self._cq_map_len = 0
        self._sqes_map_len = 0
        self._single_mmap = False
        self._sqpoll = False
        self._sq_entries = UInt32(0)
        self._cq_entries = UInt32(0)
        self._sq_head_off = 0
        self._sq_tail_off = 0
        self._sq_mask_off = 0
        self._sq_flags_off = 0
        self._sq_array_off = 0
        self._cq_head_off = 0
        self._cq_tail_off = 0
        self._cq_mask_off = 0
        self._cqes_off = 0

    def __deinit__(deinit self):
        if self.kind == ReactorKind.io_uring:
            if self._sqes_addr != 0:
                _munmap_addr(self._sqes_addr, self._sqes_map_len)
            if self._cq_addr != self._sq_addr and self._cq_addr != 0:
                _munmap_addr(self._cq_addr, self._cq_map_len)
            if self._sq_addr != 0:
                _munmap_addr(self._sq_addr, self._sq_map_len)
            _close_fd(self._ring_fd)
        _close_fd(self._wakefd)
        _close_fd(self._epfd)

    # ------------------------------------------------------------------
    # Construcción y negociación de capacidades
    # ------------------------------------------------------------------
    @staticmethod
    def create(
        caps: CapabilitySet = CapabilitySet(0), allow_io_uring: Bool = True
    ) -> Reactor:
        """Crea el mejor reactor disponible según SO, capabilities y permisos."""
        var r = Reactor()
        comptime if _IS_MACOS:
            var kq = external_call["kqueue", c_int]()
            if kq >= 0:
                r._epfd = Int32(kq)
                r.kind = ReactorKind.kqueue
                r._register_kqueue_user_event()
        elif _IS_LINUX:
            var ep = external_call["epoll_create1", c_int](
                c_int(_EPOLL_CREATE_CLOEXEC)
            )
            if ep >= 0:
                r._epfd = Int32(ep)
                var efd = external_call["eventfd", c_int, num_fixed_args=2](
                    c_int(0), c_int(_EFD_CLOEXEC | _EFD_NONBLOCK)
                )
                if efd >= 0:
                    r._wakefd = Int32(efd)
                r.kind = ReactorKind.epoll
                r._register_epoll_wake()
            var uring_allowed = allow_io_uring and (
                caps.bits == UInt64(0) or caps.has(CapabilitySet.IO_URING)
            )
            if uring_allowed:
                if r._try_setup_uring(_IORING_SETUP_SQPOLL):
                    r._sqpoll = True
                    r.kind = ReactorKind.io_uring
                elif r._try_setup_uring(UInt32(0)):
                    r._sqpoll = False
                    r.kind = ReactorKind.io_uring
        return r^

    def _register_epoll_wake(mut self):
        """Registra `_wakefd` en epoll para despertar `park_ns` desde `notify`."""
        if self._epfd < 0 or self._wakefd < 0:
            return
        var ev = Array[UInt64, 2](fill=UInt64(0))
        var p = MutPointer[UInt8, MutUnsafeUntrackedOrigin](
            unsafe_from_address=Int(ev.unsafe_ptr())
        )
        p.unsafe_offset(0).unsafe_bitcast[UInt32]().unsafe_store(
            0, _EPOLLIN
        )
        var data_off = 4 if _IS_X86 else 8
        p.unsafe_offset(data_off).unsafe_bitcast[UInt64]().unsafe_store(
            0, UInt64(1)
        )
        _ = external_call["epoll_ctl", c_int, num_fixed_args=4](
            c_int(self._epfd),
            c_int(_EPOLL_CTL_ADD),
            c_int(self._wakefd),
            UInt64(Int(p)),
        )

    def _register_kqueue_user_event(mut self):
        """Registra `EVFILT_USER` en kqueue para `notify`."""
        comptime if _IS_MACOS:
            if self._epfd < 0:
                return
            var ch = Array[UInt64, 4](fill=UInt64(0))
            _write_kevent(
                ch.unsafe_ptr(), 1, _EVFILT_USER,
                _EV_ADD | _EV_ENABLE | _EV_CLEAR, UInt32(0), 0,
            )
            _ = _kevent(
                self._epfd, UInt64(Int(ch.unsafe_ptr())), 1,
                UInt64(0), 0, UInt64(0),
            )

    def _try_setup_uring(mut self, flags: UInt32) -> Bool:
        """Intenta crear y mapear un anillo io_uring con las banderas dadas."""
        var params = _IoUringParams()
        var p32 = MutPointer[UInt32, MutUnsafeUntrackedOrigin](
            unsafe_from_address=Int(params.words.unsafe_ptr())
        )
        p32.unsafe_store(2, flags)
        var rc = _syscall6(
            _SYS_IO_URING_SETUP,
            UInt64(64),
            UInt64(Int(p32)),
            UInt64(0),
            UInt64(0),
            UInt64(0),
            UInt64(0),
        )
        if rc < 0:
            return False
        var fd = Int32(rc)
        var sq_entries = params.words[0]
        var cq_entries = params.words[1]
        var features = params.words[5]
        var sq_head_off = Int(params.words[10])
        var sq_tail_off = Int(params.words[11])
        var sq_mask_off = Int(params.words[12])
        var sq_flags_off = Int(params.words[14])
        var sq_array_off = Int(params.words[16])
        var cq_head_off = Int(params.words[20])
        var cq_tail_off = Int(params.words[21])
        var cq_mask_off = Int(params.words[22])
        var cqes_off = Int(params.words[25])
        var sq_size = sq_array_off + Int(sq_entries) * 4
        var cq_size = cqes_off + Int(cq_entries) * 16
        var single = (features & UInt32(1)) != UInt32(0)
        var sq_map = sq_size if sq_size >= cq_size else cq_size
        var sqa = _mmap_fd(fd, sq_map, 0)
        if sqa < 0:
            _close_fd(fd)
            return False
        var cqa = sqa
        var cq_map = 0
        if not single:
            cqa = _mmap_fd(fd, cq_size, _IORING_OFF_CQ_RING)
            if cqa < 0:
                _munmap_addr(Int(sqa), sq_map)
                _close_fd(fd)
                return False
            cq_map = cq_size
        var sqes_len = Int(sq_entries) * 64
        var es = _mmap_fd(fd, sqes_len, _IORING_OFF_SQES)
        if es < 0:
            _munmap_addr(Int(sqa), sq_map)
            _munmap_addr(Int(cqa), cq_map)
            _close_fd(fd)
            return False
        self._ring_fd = fd
        self._sq_addr = Int(sqa)
        self._cq_addr = Int(cqa)
        self._sqes_addr = Int(es)
        self._sq_map_len = sq_map
        self._cq_map_len = cq_map
        self._sqes_map_len = sqes_len
        self._single_mmap = single
        self._sq_entries = sq_entries
        self._cq_entries = cq_entries
        self._sq_head_off = sq_head_off
        self._sq_tail_off = sq_tail_off
        self._sq_mask_off = sq_mask_off
        self._sq_flags_off = sq_flags_off
        self._sq_array_off = sq_array_off
        self._cq_head_off = cq_head_off
        self._cq_tail_off = cq_tail_off
        self._cq_mask_off = cq_mask_off
        self._cqes_off = cqes_off
        return True

    # ------------------------------------------------------------------
    # io_uring: envío de POLL_ADD/POLL_REMOVE y cosecha de CQEs
    # ------------------------------------------------------------------
    def _uring_submit_poll(
        mut self, fd: Int32, events: UInt32, user_data: UInt64
    ):
        """Encola `IORING_OP_POLL_ADD` con `user_data` y despierta si procede."""
        comptime if not _IS_LINUX:
            return
        var sq_base = MutPointer[UInt8, MutUnsafeUntrackedOrigin](
            unsafe_from_address=self._sq_addr
        )
        var tail_ptr = sq_base.unsafe_offset(
            self._sq_tail_off
        ).unsafe_bitcast[UInt32]()
        var mask_ptr = sq_base.unsafe_offset(
            self._sq_mask_off
        ).unsafe_bitcast[UInt32]()
        var array_ptr = sq_base.unsafe_offset(
            self._sq_array_off
        ).unsafe_bitcast[UInt32]()
        var tail = tail_ptr.unsafe_load(0)
        var mask = mask_ptr.unsafe_load(0)
        var idx = tail & mask
        var sqe_idx = array_ptr.unsafe_load(Int(idx))
        var sqes = MutPointer[UInt8, MutUnsafeUntrackedOrigin](
            unsafe_from_address=self._sqes_addr
        )
        var sqe = sqes.unsafe_offset(Int(sqe_idx) * 64)
        for b in range(64):
            sqe.unsafe_store(b, UInt8(0))
        sqe.unsafe_store(0, _IORING_OP_POLL_ADD)
        sqe.unsafe_offset(4).unsafe_bitcast[UInt32]().unsafe_store(
            0, UInt32(fd)
        )
        sqe.unsafe_offset(28).unsafe_bitcast[UInt32]().unsafe_store(0, events)
        sqe.unsafe_offset(32).unsafe_bitcast[UInt64]().unsafe_store(
            0, user_data
        )
        Atomic.store[ordering=Ordering.release](tail_ptr, tail + UInt32(1))
        self._uring_enter_to_submit(1)

    def _uring_submit_remove(mut self, user_data: UInt64):
        """Encola `IORING_OP_POLL_REMOVE` para cancelar un poll pendiente."""
        comptime if not _IS_LINUX:
            return
        var sq_base = MutPointer[UInt8, MutUnsafeUntrackedOrigin](
            unsafe_from_address=self._sq_addr
        )
        var tail_ptr = sq_base.unsafe_offset(
            self._sq_tail_off
        ).unsafe_bitcast[UInt32]()
        var mask_ptr = sq_base.unsafe_offset(
            self._sq_mask_off
        ).unsafe_bitcast[UInt32]()
        var array_ptr = sq_base.unsafe_offset(
            self._sq_array_off
        ).unsafe_bitcast[UInt32]()
        var tail = tail_ptr.unsafe_load(0)
        var mask = mask_ptr.unsafe_load(0)
        var idx = tail & mask
        var sqe_idx = array_ptr.unsafe_load(Int(idx))
        var sqes = MutPointer[UInt8, MutUnsafeUntrackedOrigin](
            unsafe_from_address=self._sqes_addr
        )
        var sqe = sqes.unsafe_offset(Int(sqe_idx) * 64)
        for b in range(64):
            sqe.unsafe_store(b, UInt8(0))
        sqe.unsafe_store(0, _IORING_OP_POLL_REMOVE)
        sqe.unsafe_offset(16).unsafe_bitcast[UInt64]().unsafe_store(
            0, user_data
        )
        sqe.unsafe_offset(32).unsafe_bitcast[UInt64]().unsafe_store(
            0, user_data
        )
        Atomic.store[ordering=Ordering.release](tail_ptr, tail + UInt32(1))
        self._uring_enter_to_submit(1)

    def _uring_enter_to_submit(mut self, to_submit: Int):
        """`io_uring_enter`: envía en modo normal o despierta al SQPOLL."""
        comptime if not _IS_LINUX:
            return
        if self._sqpoll:
            var sq_base = MutPointer[UInt8, MutUnsafeUntrackedOrigin](
                unsafe_from_address=self._sq_addr
            )
            var flags_ptr = sq_base.unsafe_offset(
                self._sq_flags_off
            ).unsafe_bitcast[UInt32]()
            var flags = flags_ptr.unsafe_load(0)
            if (flags & UInt32(1)) != UInt32(0):
                _ = _syscall6(
                    _SYS_IO_URING_ENTER,
                    UInt64(self._ring_fd),
                    UInt64(0),
                    UInt64(0),
                    _IORING_ENTER_SQ_WAKEUP,
                    UInt64(0),
                    UInt64(0),
                )
        else:
            _ = _syscall6(
                _SYS_IO_URING_ENTER,
                UInt64(self._ring_fd),
                UInt64(to_submit),
                UInt64(0),
                UInt64(0),
                UInt64(0),
                UInt64(0),
            )

    def _uring_reap(
        mut self, want_user_data: UInt64
    ) -> Optional[Int32]:
        """Cosecha CQEs hasta encontrar `want_user_data` (o devuelve None)."""
        comptime if not _IS_LINUX:
            return None
        var cq_base = MutPointer[UInt8, MutUnsafeUntrackedOrigin](
            unsafe_from_address=self._cq_addr
        )
        var head_ptr = cq_base.unsafe_offset(
            self._cq_head_off
        ).unsafe_bitcast[UInt32]()
        var tail_ptr = cq_base.unsafe_offset(
            self._cq_tail_off
        ).unsafe_bitcast[UInt32]()
        var mask_ptr = cq_base.unsafe_offset(
            self._cq_mask_off
        ).unsafe_bitcast[UInt32]()
        var head = Atomic.load[ordering=Ordering.acquire](head_ptr.as_imm())
        var tail = Atomic.load[ordering=Ordering.relaxed](tail_ptr.as_imm())
        var mask = mask_ptr.unsafe_load(0)
        var result: Int32 = 0
        var found = False
        while head != tail:
            var cqe = cq_base.unsafe_offset(
                self._cqes_off + Int(head & mask) * 16
            )
            var ud = cqe.unsafe_bitcast[UInt64]().unsafe_load(0)
            var res = cqe.unsafe_offset(8).unsafe_bitcast[Int32]().unsafe_load(0)
            head = head + UInt32(1)
            if ud == want_user_data and not found:
                result = res
                found = True
        Atomic.store[ordering=Ordering.release](head_ptr, head)
        if found:
            return Optional[Int32](result)
        return None

    # ------------------------------------------------------------------
    # Espera y despertadores
    # ------------------------------------------------------------------
    def notify(mut self):
        """Despierta un `park_ns` en curso (eventfd en Linux, kqueue en macOS)."""
        comptime if _IS_LINUX:
            if self._wakefd >= 0:
                var one = Array[UInt64, 1](fill=UInt64(1))
                _ = external_call["write", Int64](
                    c_int(self._wakefd),
                    one.unsafe_ptr(),
                    c_size_t(8),
                )
        elif _IS_MACOS:
            if self._epfd >= 0:
                var ch = Array[UInt64, 4](fill=UInt64(0))
                _write_kevent(
                    ch.unsafe_ptr(), 1, _EVFILT_USER,
                    UInt16(0), _NOTE_TRIGGER, 0,
                )
                _ = _kevent(
                    self._epfd, UInt64(Int(ch.unsafe_ptr())), 1,
                    UInt64(0), 0, UInt64(0),
                )

    def _drain_wake(self):
        """Vacía el eventfd tras un despertar para no dejar el epoll listo."""
        comptime if _IS_LINUX:
            if self._wakefd >= 0:
                var tmp = Array[UInt64, 1](fill=UInt64(0))
                _ = external_call["read", Int64](
                    c_int(self._wakefd),
                    tmp.unsafe_ptr(),
                    c_size_t(8),
                )

    def park_ns(self, timeout_ns: UInt64):
        """Aparca el hilo hasta `timeout_ns` o hasta `notify()`."""
        if timeout_ns == 0:
            return
        comptime if _IS_MACOS:
            if self._epfd >= 0:
                var ts = Array[Int64, 2](fill=Int64(0))
                ts[0] = Int64(timeout_ns // UInt64(1_000_000_000))
                ts[1] = Int64(timeout_ns % UInt64(1_000_000_000))
                var ev = Array[UInt64, 4](fill=UInt64(0))
                _ = _kevent(
                    self._epfd,
                    UInt64(0),
                    0,
                    UInt64(Int(ev.unsafe_ptr())),
                    1,
                    UInt64(Int(ts.unsafe_ptr())),
                )
                return
        elif _IS_LINUX:
            if self._epfd >= 0:
                var ms = Int(timeout_ns // UInt64(1_000_000))
                if ms < 1:
                    ms = 1
                if ms > 2_147_483_647:
                    ms = 2_147_483_647
                var ev = Array[UInt64, 2](fill=UInt64(0))
                var rc = _epoll_wait(self._epfd, Int(ev.unsafe_ptr()), 1, ms)
                if rc > 0:
                    self._drain_wake()
                return
        # Modo busy: pausa portable.
        if timeout_ns >= 10_000:
            _ = external_call["usleep", c_int](
                c_int(Int32(timeout_ns // 1000))
            )
        else:
            for _ in range(32):
                cpu_relax()

    def poll_fd(
        mut self, fd: Int32, events: UInt32 = _POLLIN, timeout_ns: UInt64 = 0
    ) -> Bool:
        """Espera a que `fd` esté listo para `events` con presupuesto opcional."""
        if fd < 0:
            return False
        if self.kind == ReactorKind.io_uring:
            return self._uring_poll_fd(fd, events, timeout_ns)
        if self.kind == ReactorKind.epoll:
            return self._epoll_poll_fd(fd, events, timeout_ns)
        if self.kind == ReactorKind.kqueue:
            return self._kqueue_poll_fd(fd, events, timeout_ns)
        return self._poll_fd_libc(fd, events, timeout_ns)

    def _uring_poll_fd(
        mut self, fd: Int32, events: UInt32, timeout_ns: UInt64
    ) -> Bool:
        comptime if not _IS_LINUX:
            return False
        var token = UInt64(0x5A00) | UInt64(UInt32(fd) & UInt32(0xFF))
        self._uring_submit_poll(fd, events, token)
        var start = UInt64(Int(perf_counter_ns()))
        while True:
            var res = self._uring_reap(token)
            if case .some(code) = res:
                if code >= 0:
                    return True
                return False
            var now = UInt64(Int(perf_counter_ns()))
            if timeout_ns > 0 and now - start >= timeout_ns:
                self._uring_submit_remove(token)
                _ = self._uring_reap(token)
                return False
            for _ in range(64):
                cpu_relax()
            self.park_ns(PARK_SLICE_NS)

    def _epoll_poll_fd(
        mut self, fd: Int32, events: UInt32, timeout_ns: UInt64
    ) -> Bool:
        comptime if not _IS_LINUX:
            return False
        if self._epfd < 0:
            return self._poll_fd_libc(fd, events, timeout_ns)
        var ev = Array[UInt64, 2](fill=UInt64(0))
        var p = MutPointer[UInt8, MutUnsafeUntrackedOrigin](
            unsafe_from_address=Int(ev.unsafe_ptr())
        )
        p.unsafe_offset(0).unsafe_bitcast[UInt32]().unsafe_store(0, events)
        var data_off = 4 if _IS_X86 else 8
        p.unsafe_offset(data_off).unsafe_bitcast[UInt64]().unsafe_store(
            0, UInt64(2)
        )
        var added = external_call["epoll_ctl", c_int, num_fixed_args=4](
            c_int(self._epfd),
            c_int(_EPOLL_CTL_ADD),
            c_int(fd),
            UInt64(Int(p)),
        )
        if added != 0:
            return self._poll_fd_libc(fd, events, timeout_ns)
        var ms = Int(timeout_ns // UInt64(1_000_000))
        if timeout_ns > 0 and ms < 1:
            ms = 1
        if ms > 2_147_483_647:
            ms = 2_147_483_647
        var out = Array[UInt64, 2](fill=UInt64(0))
        var rc = _epoll_wait(
            self._epfd, Int(out.unsafe_ptr()), 1, ms
        )
        _ = external_call["epoll_ctl", c_int, num_fixed_args=4](
            c_int(self._epfd),
            c_int(_EPOLL_CTL_DEL),
            c_int(fd),
            UInt64(0),
        )
        if rc > 0:
            var op = MutPointer[UInt8, MutUnsafeUntrackedOrigin](
                unsafe_from_address=Int(out.unsafe_ptr())
            )
            var ready_events = op.unsafe_offset(0).unsafe_bitcast[
                UInt32
            ]().unsafe_load(0)
            if (ready_events & events) != UInt32(0):
                return True
        return False

    def _kqueue_poll_fd(
        mut self, fd: Int32, events: UInt32, timeout_ns: UInt64
    ) -> Bool:
        comptime if not _IS_MACOS:
            return False
        if self._epfd < 0:
            return self._poll_fd_libc(fd, events, timeout_ns)
        var ch = Array[UInt64, 4](fill=UInt64(0))
        # EVFILT_READ = -1; EV_ONESHOT = 0x0010 (limpia tras el evento).
        _write_kevent(
            ch.unsafe_ptr(), 1, Int16(-1),
            _EV_ADD | UInt16(0x0010), UInt32(0), Int64(fd),
        )
        var ignore = _kevent(
            self._epfd, UInt64(Int(ch.unsafe_ptr())), 1,
            UInt64(0), 0, UInt64(0),
        )
        if ignore < 0:
            return False
        var ts = Array[Int64, 2](fill=Int64(0))
        ts[0] = Int64(timeout_ns // UInt64(1_000_000_000))
        ts[1] = Int64(timeout_ns % UInt64(1_000_000_000))
        var ev = Array[UInt64, 4](fill=UInt64(0))
        var rc = _kevent(
            self._epfd,
            UInt64(0),
            0,
            UInt64(Int(ev.unsafe_ptr())),
            1,
            UInt64(Int(ts.unsafe_ptr())),
        )
        return rc > 0

    def _poll_fd_libc(
        mut self, fd: Int32, events: UInt32, timeout_ns: UInt64
    ) -> Bool:
        """Fallback portable con `poll(2)` (struct pollfd de 8 B)."""
        var pfd = Array[UInt32, 2](fill=UInt32(0))
        pfd[0] = UInt32(fd)
        var ev_bits: UInt16 = 0
        if (events & UInt32(1)) != UInt32(0):
            ev_bits |= UInt16(1)  # POLLIN
        if (events & UInt32(4)) != UInt32(0):
            ev_bits |= UInt16(4)  # POLLOUT
        pfd[1] = UInt32(ev_bits)
        var ms = Int(timeout_ns // UInt64(1_000_000))
        if ms > 2_147_483_647:
            ms = 2_147_483_647
        var rc = external_call["poll", c_int, num_fixed_args=3](
            UInt64(Int(pfd.unsafe_ptr())), c_size_t(1), c_int(ms)
        )
        if rc > 0:
            var revents = UInt16(pfd[1] >> 16)
            return (revents & ev_bits) != 0
        return False

    def wait_flag(
        self,
        flag_addr: Int,
        budget_cycles: UInt64,
        clock: TscClock,
        allow_park: Bool = True,
    ) -> Bool:
        """Espera un flag atómico con 3 etapas: instantánea, spin y park.

        Devuelve True si el flag se puso a 1 antes de agotar `budget_cycles`
        (0 = sin límite); False si se excedió el presupuesto. Si `allow_park` es
        False (rutas `constant_time`) se ejecuta sólo spin con `cpu_relax`.
        """
        if _flag_is_set(flag_addr):
            return True
        if flag_addr == 0:
            return False
        var start = read_hw_cycles()
        # Etapa 1: micro-spin con relajación ISA.
        while True:
            if _flag_is_set(flag_addr):
                return True
            var elapsed = read_hw_cycles() - start
            if budget_cycles != UInt64(0) and elapsed > budget_cycles:
                return False
            if elapsed >= SPIN_BUDGET_CYCLES:
                break
            cpu_relax()
        # Etapa 2: spin cooperativo o aparcamiento en el reactor.
        while True:
            if _flag_is_set(flag_addr):
                return True
            var elapsed = read_hw_cycles() - start
            if budget_cycles != UInt64(0) and elapsed > budget_cycles:
                return False
            if not allow_park:
                cpu_relax()
                continue
            var slice_ns = PARK_SLICE_NS
            if budget_cycles != UInt64(0):
                var remain_cycles = budget_cycles - elapsed
                var remain_ns = clock.cycles_to_ns(remain_cycles)
                if remain_ns < slice_ns:
                    slice_ns = remain_ns
            if slice_ns > 0:
                self.park_ns(slice_ns)
            else:
                cpu_relax()

    def describe(self) -> String:
        """Nombre legible del reactor activo."""
        match self.kind:
            case .busy:
                return "busy"
            case .epoll:
                return "epoll"
            case .io_uring:
                return "io_uring_sqpoll" if self._sqpoll else "io_uring"
            case .kqueue:
                return "kqueue"


@inline(.always)
def _epoll_wait(
    epfd: Int32, events_addr: Int, maxevents: Int, timeout_ms: Int
) -> Int32:
    """Wrapper consistente de `epoll_wait(2)`."""
    comptime if _IS_LINUX:
        return Int32(
            external_call["epoll_wait", c_int, num_fixed_args=4](
                c_int(epfd),
                UInt64(events_addr),
                c_int(maxevents),
                c_int(timeout_ms),
            )
        )
    else:
        return Int32(-1)


@inline(.always)
def _write_kevent(
    dst: MutPointer[UInt64, _],
    ident: Int,
    filter: Int16,
    flags: UInt16,
    fflags: UInt32,
    data: Int64,
):
    """Construye un `struct kevent` de macOS en `dst` (32 B)."""
    var p = MutPointer[UInt8, MutUnsafeUntrackedOrigin](
        unsafe_from_address=Int(dst)
    )
    for i in range(_KEVENT_BYTES):
        p.unsafe_store(i, UInt8(0))
    p.unsafe_bitcast[UInt64]().unsafe_store(0, UInt64(ident))
    p.unsafe_offset(8).unsafe_bitcast[Int16]().unsafe_store(0, filter)
    p.unsafe_offset(10).unsafe_bitcast[UInt16]().unsafe_store(0, flags)
    p.unsafe_offset(12).unsafe_bitcast[UInt32]().unsafe_store(0, fflags)
    p.unsafe_offset(16).unsafe_bitcast[Int64]().unsafe_store(0, data)
