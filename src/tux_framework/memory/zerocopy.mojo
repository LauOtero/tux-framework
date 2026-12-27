"""Detección y asignadores de memoria compartida sin copia (Fase IV-A).

- Linux: `DmaBufAllocator` usa `/dev/dma_heap/system` con `open` +
  `ioctl(DMA_HEAP_IOCTL_ALLOC)` para obtener un fd DMA-BUF compartible y lo
  mapea con `mmap`; la coherencia se sincroniza con `DMA_BUF_IOCTL_SYNC`. Si el
  heap no es accesible (permisos, kernel sin dma-heap), degrada a un mapeo
  anónimo de página alineada (`is_dma_buf() == False`).
- macOS / Apple Silicon: `UnifiedAppleAllocator` asigna memoria alineada a
  16 KiB (tamaño de página de Apple Silicon) apta para compartirse entre CPU y
  GPU Metal a través de `DeviceContext.wrap_host_memory` sin copia.
"""

from std.ffi import c_int, c_size_t, external_call
from std.math import align_up
from std.memory import MutPointer, unsafe_stack_allocation
from std.origin import MutUntrackedOrigin
from std.sys.info import CompilationTarget, size_of

from contracts.domain import MemorySpace
from contracts.errors import HalError, HalErrorKind
from memory.buffer import Buffer
from tux_framework.sys.fs import path_exists

comptime _PAGE_LINUX = 4096
comptime _PAGE_APPLE = 16384

# Linux asm-generic ioctl encoding (x86_64, aarch64, riscv64, loongarch64).
# _IOWR('H', 0, struct dma_heap_allocation_data) con struct de 24 bytes.
comptime _DMA_HEAP_IOCTL_ALLOC: UInt64 = 0xC0184800
# _IOW('d', 0, struct dma_buf_sync) con struct de 8 bytes (__u64 flags).
comptime _DMA_BUF_IOCTL_SYNC: UInt64 = 0x40086400
comptime _DMA_BUF_SYNC_READ: UInt64 = 1 << 0
comptime _DMA_BUF_SYNC_WRITE: UInt64 = 1 << 1
comptime _DMA_BUF_SYNC_END: UInt64 = 1 << 2
comptime _PROT_READ_WRITE = 3
comptime _MAP_SHARED = 1
comptime _MAP_PRIVATE = 2
comptime _DMA_HEAP_PATH = "/dev/dma_heap/system"


enum ZeroCopyKind(Equatable, ImplicitlyCopyable, Writable):
    """Mecanismo zero-copy seleccionado en tiempo de ejecución."""

    case none
    case dmabuf
    case unified


def _mmap_anon(bytes: Int) -> UInt64:
    var flags: c_int
    comptime if CompilationTarget.is_macos():
        flags = c_int(_MAP_PRIVATE | 0x1000)  # MAP_ANON
    else:
        flags = c_int(_MAP_PRIVATE | 0x20)  # MAP_ANONYMOUS
    var res = external_call["mmap", Int64](
        UInt64(0),
        c_size_t(bytes),
        c_int(_PROT_READ_WRITE),
        flags,
        c_int(-1),
        Int64(0),
    )
    if res < 0:
        return UInt64(0)
    return UInt64(res)


def _munmap(ptr: MutPointer[UInt8, MutUntrackedOrigin], bytes: Int):
    if Int(ptr) != 0 and bytes > 0:
        _ = external_call["munmap", c_int](ptr, c_size_t(bytes))


def _dma_heap_accessible() -> Bool:
    """Comprueba que `/dev/dma_heap/system` existe y se puede abrir."""
    comptime if CompilationTarget.is_linux():
        if not path_exists(_DMA_HEAP_PATH):
            return False
        var path = String(_DMA_HEAP_PATH)
        var fd = external_call["open", c_int, num_fixed_args=2](
            path.as_c_string_span(), c_int(2 | 0x80000)
        )
        if fd < 0:
            return False
        _ = external_call["close", c_int](fd)
        return True
    return False


@fieldwise_init
struct ZeroCopyInfo(Copyable, Movable, ImplicitlyCopyable):
    var dma_buf_available: Bool
    var unified_available: Bool

    @staticmethod
    def probe() -> ZeroCopyInfo:
        var dma = _dma_heap_accessible()
        comptime if CompilationTarget.is_macos():
            return ZeroCopyInfo(dma, True)
        return ZeroCopyInfo(dma, False)

    @inline(.always)
    def kind(self) -> ZeroCopyKind:
        """Mejor mecanismo zero-copy disponible según la sonda."""
        if self.dma_buf_available:
            return ZeroCopyKind.dmabuf
        if self.unified_available:
            return ZeroCopyKind.unified
        return ZeroCopyKind.none


struct DmaBufAllocator(Movable):
    """Asignador DMA-BUF en Linux con degradación a mapeo anónimo alineado."""

    var _fd: Int32
    var _ptr: MutPointer[UInt8, MutUntrackedOrigin]
    var _len: Int
    var _capacity: Int
    var _is_dma: Bool

    def __init__(out self, bytes: Int) raises HalError:
        guard bytes > 0 else:
            raise HalError(
                kind=HalErrorKind.invalid_argument,
                detail="tamaño de asignación zero-copy inválido",
                device=-1,
            )
        var capacity = align_up(bytes, _PAGE_LINUX)
        var fd: Int32 = Int32(-1)
        var addr: UInt64 = 0
        var is_dma = False
        comptime if CompilationTarget.is_linux():
            var path = String(_DMA_HEAP_PATH)
            var heap_fd = external_call["open", c_int, num_fixed_args=2](
                path.as_c_string_span(), c_int(2 | 0x80000)
            )
            if heap_fd >= 0:
                # struct dma_heap_allocation_data { __u64 len; __u32 fd;
                # __u32 fd_flags; __u64 heap_flags; } (24 bytes)
                var args = unsafe_stack_allocation[3, UInt64]()
                args.unsafe_store(0, UInt64(capacity))
                args.unsafe_store(1, UInt64(0))
                args.unsafe_store(2, UInt64(0))
                var rc = external_call["ioctl", c_int, num_fixed_args=3](
                    c_int(heap_fd),
                    UInt64(_DMA_HEAP_IOCTL_ALLOC),
                    UInt64(Int(args)),
                )
                _ = external_call["close", c_int](heap_fd)
                if rc == 0:
                    var fd_raw = Int32(args.unsafe_load(1))
                    if fd_raw >= 0:
                        var map_res = external_call["mmap", Int64](
                            UInt64(0),
                            c_size_t(capacity),
                            c_int(_PROT_READ_WRITE),
                            c_int(_MAP_SHARED),
                            c_int(fd_raw),
                            Int64(0),
                        )
                        if map_res >= 0:
                            fd = fd_raw
                            addr = UInt64(map_res)
                            is_dma = True
                        else:
                            _ = external_call["close", c_int](c_int(fd_raw))
        if addr == 0:
            addr = _mmap_anon(capacity)
            guard addr != 0 else:
                raise HalError(
                    kind=HalErrorKind.out_of_memory,
                    detail="no se pudo asignar memoria zero-copy de respaldo",
                    device=-1,
                )
            fd = Int32(-1)
            is_dma = False
        self._len = bytes
        self._capacity = capacity
        self._fd = fd
        self._is_dma = is_dma
        self._ptr = MutPointer[UInt8, MutUntrackedOrigin](
            unsafe_from_address=Int(addr)
        )

    @staticmethod
    def available() -> Bool:
        """Indica si `/dev/dma_heap/system` es accesible en este sistema."""
        return _dma_heap_accessible()

    def __deinit__(deinit self):
        _munmap(self._ptr, self._capacity)
        if self._fd >= 0:
            _ = external_call["close", c_int](c_int(self._fd))

    def _sync(self, flags: UInt64) raises HalError:
        if not self._is_dma:
            return
        var arg = unsafe_stack_allocation[1, UInt64]()
        arg.unsafe_store(0, flags)
        var rc = external_call["ioctl", c_int, num_fixed_args=3](
            c_int(self._fd),
            UInt64(_DMA_BUF_IOCTL_SYNC),
            UInt64(Int(arg)),
        )
        guard rc == 0 else:
            raise HalError(
                kind=HalErrorKind.device_fault,
                detail="DMA_BUF_IOCTL_SYNC falló",
                device=-1,
            )

    def begin_cpu_access(mut self) raises HalError:
        """Inicio de acceso CPU al buffer DMA-BUF (sync READ|WRITE)."""
        self._sync(_DMA_BUF_SYNC_READ | _DMA_BUF_SYNC_WRITE)

    def end_cpu_access(mut self) raises HalError:
        """Fin de acceso CPU al buffer DMA-BUF (sync END|READ|WRITE)."""
        self._sync(
            _DMA_BUF_SYNC_END | _DMA_BUF_SYNC_READ | _DMA_BUF_SYNC_WRITE
        )

    @inline(.always)
    def is_dma_buf(self) -> Bool:
        return self._is_dma

    @inline(.always)
    def kind(self) -> ZeroCopyKind:
        return ZeroCopyKind.dmabuf if self._is_dma else ZeroCopyKind.none

    @inline(.always)
    def fd(self) -> Int32:
        """Descriptor DMA-BUF compartible (`-1` si se usó el respaldo)."""
        return self._fd

    @inline(.always)
    def ptr(mut self) -> MutPointer[UInt8, origin_of(self)]:
        return self._ptr.unsafe_origin_cast[origin_of(self)]()

    @inline(.always)
    def len(self) -> Int:
        return self._len

    @inline(.always)
    def capacity_bytes(self) -> Int:
        return self._capacity

    def to_buffer[dtype: DType, space: MemorySpace](
        self, len: Int
    ) raises HalError -> Buffer[dtype, space]:
        """Vista `Buffer` sobre la asignación (sin copia)."""
        guard len >= 0 and len * size_of[dtype]() <= self._len else:
            raise HalError(
                kind=HalErrorKind.invalid_argument,
                detail="la vista supera la asignación zero-copy",
                device=-1,
            )
        var typed = self._ptr.unsafe_bitcast[Scalar[dtype]]()
        return Buffer[dtype, space](typed, len, 0)


struct UnifiedAppleAllocator(Movable):
    """Asignador de memoria unificada alineada a página de Apple Silicon."""

    var _raw_ptr: MutPointer[UInt8, MutUntrackedOrigin]
    var _raw_len: Int
    var _ptr: MutPointer[UInt8, MutUntrackedOrigin]
    var _len: Int
    var _capacity: Int

    def __init__(out self, bytes: Int) raises HalError:
        guard bytes > 0 else:
            raise HalError(
                kind=HalErrorKind.invalid_argument,
                detail="tamaño de asignación unificada inválido",
                device=-1,
            )
        var capacity = align_up(bytes, _PAGE_APPLE)
        var raw_len = capacity + _PAGE_APPLE
        var base = _mmap_anon(raw_len)
        guard base != 0 else:
            raise HalError(
                kind=HalErrorKind.out_of_memory,
                detail="no se pudo asignar memoria unificada",
                device=-1,
            )
        var aligned = align_up(Int(base), _PAGE_APPLE)
        self._len = bytes
        self._capacity = capacity
        self._raw_len = raw_len
        self._raw_ptr = MutPointer[UInt8, MutUntrackedOrigin](
            unsafe_from_address=Int(base)
        )
        self._ptr = MutPointer[UInt8, MutUntrackedOrigin](
            unsafe_from_address=aligned
        )

    @staticmethod
    def available() -> Bool:
        comptime if CompilationTarget.is_macos():
            return True
        return False

    def __deinit__(deinit self):
        _munmap(self._raw_ptr, self._raw_len)

    @inline(.always)
    def is_unified(self) -> Bool:
        return Self.available()

    @inline(.always)
    def kind(self) -> ZeroCopyKind:
        return ZeroCopyKind.unified

    @inline(.always)
    def alignment(self) -> Int:
        return _PAGE_APPLE

    @inline(.always)
    def ptr(mut self) -> MutPointer[UInt8, origin_of(self)]:
        return self._ptr.unsafe_origin_cast[origin_of(self)]()

    @inline(.always)
    def len(self) -> Int:
        return self._len

    @inline(.always)
    def capacity_bytes(self) -> Int:
        return self._capacity

    def begin_cpu_access(mut self) raises HalError:
        # La memoria unificada es coherente entre CPU y GPU Metal.
        pass

    def end_cpu_access(mut self) raises HalError:
        pass

    def to_buffer[dtype: DType, space: MemorySpace](
        self, len: Int
    ) raises HalError -> Buffer[dtype, space]:
        guard len >= 0 and len * size_of[dtype]() <= self._len else:
            raise HalError(
                kind=HalErrorKind.invalid_argument,
                detail="la vista supera la asignación unificada",
                device=-1,
            )
        var typed = self._ptr.unsafe_bitcast[Scalar[dtype]]()
        return Buffer[dtype, space](typed, len, 0)
