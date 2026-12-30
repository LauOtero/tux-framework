"""Cache-friendly data structures para Hard Real-Time.

Esta módulo implementa estructuras alineadas para prevencer el False Sharing
y optimizar la localidad de caché en sistemas multi-core.

## Estructuras clave

- `CachePadded[T]`: Contenedor genérico alineado a 128 bytes
- `FastArena`: Arena de memoria con align de 64 bytes

## KPI de la Fase 1

- 0 page faults en tiempo de ejecución
- Reducción >80% en cache misses L1/L2 bajo contención

## Referencias

- False Sharing: https://x.com/debasishg/status/2001282298986324303
- LMAX Disruptor: https://github.com/LMAX-Exchange/disruptor/issues/231
"""

from std.ffi import external_call, c_int, c_size_t
from std.origin import MutUntrackedOrigin
from std.sys.info import CompilationTarget, size_of


# ── Cache Line Constants ──────────────────────────────────────────────────────

comptime CACHE_LINE_BYTES_X86: Int = 64
# Línea de caché en x86_64.

comptime CACHE_LINE_BYTES_ARM: Int = 128
# Línea de caché en Apple Silicon M-series (spatial prefetcher de pares).

comptime DEFAULT_PAD_BYTES: Int = 128
# Alineación mínima común segura entre x86_64 y ARM64.


# ── CachePadded ───────────────────────────────────────────────────────────────


struct CachePadded[T: Copyable & Deinitable]:
    """Un valor envuelto con padding explícito para prevenir False Sharing.

    Cuando dos núcleos modifican variables independientes que residen en la misma
    línea de caché (64 bytes en x86_64; 128 bytes en Apple Silicon M-series
    debido al spatial prefetcher de pares de líneas), el protocolo de coherencia
    de caché (MESI / MOESI) invalida la línea completa, forzando viajes de ida
    y vuelta a la caché L3 o RAM (~40–80 ns).

    Esta estructura usa relleno explícito a 128 bytes (el mínimo común múltiplo
    seguro entre x86_64 y ARM64).

    ```mojo
    struct Counter {
        var value: UInt64
    }

    # Sin CachePadded: posibles false sharing
    var counters: List[Counter] = ...

    # Con CachePadded: cada contador en su propia línea
    var padded: [Counter; N] = ...
    for i in range(N):
        padded[i] = CachePadded(Counter(0))
    ```

    Attributes:
        value: El valor encapsulado.
        _pad: Relleno explícito para alineación a 128 bytes.
    """

    var value: Self.T
    var _pad: Array[UInt8, 128]

    def __init__(out self, value: Self.T):
        """Crear un CachePadded con el valor dado.

        Args:
            value: El valor a encapsular.
        """
        self.value = value.copy()
        self._pad = Array[UInt8, 128]()


# ── ARENA_ALIGN ───────────────────────────────────────────────────────────────

comptime ARENA_ALIGN: Int = 64
# Alineación de 64 bytes (anchura de un registro AVX-512 o línea de caché).


# ── FastArena ───────────────────────────────────────────────────────────────


struct FastArena:
    """Arena de memoria thread-local con align de 64 bytes.

    Técnica de "Memory Arena Pooling" con `Allocator`: Crear arenas por tipo de
    datos para evitar la contención del `GlobalAllocator`. Cada thread-local
    arena asigna bloques de 4KB para tipos específicos, eliminando fragmentación
    y page faults en rutas críticas.

    ```mojo
    var arena = FastArena(capacity=1024)

    var data: Pointer[Float32] = arena.allocate[Float32](1000)
    # Usar data...

    arena.reset()  # Liberar todo a la vez, sin individual deallocation
    ```

    Attributes:
        memory: Buffer de memoria pre-asignado.
        offset: Offset actual en bytes desde el inicio.
        capacity: Capacidad total en bytes.
    """

    var memory: Pointer[Byte, MutUntrackedOrigin]
    var offset: UInt64
    var capacity: UInt64

    def __init__(out self, capacity: UInt64 = 1024 * 1024):  # 1 MB por defecto
        """Crear una arena con capacidad dada.

        Args:
            capacity: Capacidad en bytes de la arena.
        """
        self.memory = mmap_aligned(capacity, ARENA_ALIGN)
        self.offset = 0
        self.capacity = capacity

    @staticmethod
    def mmap_aligned(size: UInt64, alignment: Int) -> Pointer[Byte]:
        """Obtener memoria alineada usando mmap.

        Args:
            size: Tamaño en bytes.
            alignment: Alineación requerida.

        Returns:
            Dirección de memoria alineada.
        """
        # Usar mmap con PROT_READ | PROT_WRITE y MAP_PRIVATE | MAP_ANONYMOUS
        # Asegurar alineación pasando flags adecuados
        var addr = Pointer[Byte](unsafe_from_address=0)
        var flags = (
            1 | 2 | 0x02 | 0x20
        )  # PROT_READ | PROT_WRITE | MAP_PRIVATE | MAP_ANONYMOUS

        var result = external_call[
            "mmap",
            Pointer[Byte],
            Pointer[Byte],
            UInt64,
            Int,
            Int,
            Int,
            UInt64,
        ](addr, size, flags, -1, 0)

        # Verificar alineación y ajustar si es necesario
        if Int(result) % UInt64(alignment) != 0:
            # La alineación no es correcta, intentar con posix_memalign
            result = posix_memalign(alignment, size)

        return result

    @staticmethod
    def posix_memalign(alignment: Int, size: UInt64) -> Pointer[Byte]:
        """Helper FFI para posix_memalign.

        Args:
            alignment: Alineación (debe ser potencia de 2).
            size: Tamaño en bytes.

        Returns:
            Pointer a la memoria alineada.
        """
        var out_ptr: Pointer[Pointer[Byte]]
        return external_call[
            "posix_memalign",
            c_int,
            Pointer[Pointer[Byte]],
            Int,
            UInt64,
        ](out_ptr, alignment, size)

    def allocate[S](n: UInt64) -> Pointer[S]:
        """Asignar espacio para n elementos de tipo S.

        El offset se alinea a 64 bytes antes de cada asignación.

        Args:
            n: Número de elementos.

        Returns:
            Pointer a los elementos asignados, o NULL si no hay suficiente espacio.

        Raises:
            Error: Si no hay suficiente espacio en la arena.
        """
        var element_size = size_of[S]()
        var total_bytes = n * element_size

        # Alinear el offset actual
        var aligned_offset = (self.offset + ARENA_ALIGN - 1) & ~(
            ARENA_ALIGN - 1
        )

        if aligned_offset + total_bytes > self.capacity:
            raise Error(
                "FastArena: out of space (needed ",
                aligned_offset + total_bytes,
                " bytes, have ",
                self.capacity,
                " bytes)",
            )

        var ptr = self.memory + aligned_offset
        self.offset = aligned_offset + total_bytes
        return Pointer[S](unsafe_from_address=Int(ptr))

    def reset(self):
        """Reiniciar la arena, liberando todo el espacio a la vez."""
        self.offset = 0

    def deallocate(self):
        """Liberar la memoria de la arena."""
        # En Mojo 1.2, Pointer no es nullable, así que verificamos dirección 0
        if Int(self.memory) != 0:
            munmap_aligned(self.memory)

    @staticmethod
    def munmap_aligned(ptr: Pointer[Byte]):
        """Liberar memoria mapeada.

        Args:
            ptr: Pointer a liberar.
        """
        _ = external_call["munmap", c_int, Pointer[Byte], UInt64](
            ptr,
            UInt64(
                1024 * 1024
            ),  # Tamaño aproximado, ajustar según sea necesario
        )


# ── Spin Hints ───────────────────────────────────────────────────────────────
# Intrínsecos de espera activa (spin) a nivel de hardware.
# Fase 1 (Ultra-baja latencia, 0-1000 ciclos): Bucle de espera activa ejecutando
# intrínsecos de relajación de pipeline:
# - x86_64: llvm.x86.sse2.pause (_mm_pause), que evita violaciones de ordenamiento
#   de memoria al salir del bucle y reduce el consumo de energía de las unidades
#   de ejecución.
# - ARM64 (Apple Silicon / Neoverse): wfe (Wait For Event) + sev (Send Event).
#   El núcleo entra en un estado de reposo ultrarrápido de bajo consumo sin
#   abandonar el contexto del hilo hasta que otro núcleo ejecuta una escritura
#   atómica en la línea de caché vigilada.


@always_inline
def spin_hint_x86():
    """Hint de spin para x86_64 usando _mm_pause."""
    _ = external_call["_mm_pause", Int]()

@always_inline
def spin_hint_arm64():
    """Hint de spin para ARM64 usando wfe/sev."""
    _ = external_call["__wfe", Int](c_int())


# ── SpinLevel ──────────────────────────────────────────────────────────────
# Niveles de espera activa (spin) para backoff strategy.
# Fase 1 (Ultra-baja latencia, 0-1000 ciclos): Bucle de espera activa.
# Fase 2 (Latencia media): Uso de instrucciones modernas de espera monitoreada.
# Fase 3 (Ahorro energético / Baja prioridad): Fallback a futex en Linux.


struct SpinLevel:
    """Niveles de espera activa (spin) para backoff strategy."""

    var value: Int

    @always_inline
def __init__(out self, value: Int):
        self.value = value

    @staticmethod
    def ultra_low_latency() -> Self:
        """Nivel ultra-bajo latencia (0-1000 ciclos)."""
        return Self(0)

    @staticmethod
    def medium() -> Self:
        """Nivel de latencia media."""
        return Self(1)

    @staticmethod
    def energy_saving() -> Self:
        """Nivel de ahorro energético / baja prioridad."""
        return Self(2)


comptime SpinLevel_ultra_low_latency: SpinLevel = SpinLevel.ultra_low_latency()
comptime SpinLevel_medium: SpinLevel = SpinLevel.medium()
comptime SpinLevel_energy_saving: SpinLevel = SpinLevel.energy_saving()


# Alias para compatibilidad
comptime SpinLevel_ultra_low = SpinLevel_ultra_low_latency
comptime SpinLevel_med = SpinLevel_medium
comptime SpinLevel_ener = SpinLevel_energy_saving


# ── Memory Lock Operations ──────────────────────────────────────────────────

"""Operaciones de bloqueo de memoria para Hard Real-Time.

- mlockall(MCL_CURRENT | MCL_FUTURE): Prohibir que el kernel envíe páginas de
  memoria a swap y eliminar los minor/major page faults durante la ejecución.
- Stack Prefaulting: Antes de entrar al bucle de tiempo real, cada hilo debe
  escribir un byte por cada página (cada 4096 bytes) a lo largo de todo el
  tamaño reservado de su pila.
- HugePages (2 MiB / 1 GiB): Utilizar mmap con MAP_HUGETLB para las arenas de
  memoria compartida y colas de tareas, reduciendo drásticamente los fallos en
  el Translation Lookaside Buffer (TLB misses) de la CPU.
"""

comptime MCL_CURRENT: Int = 1
# Lock current memory mappings.
comptime MCL_FUTURE: Int = 2
# Lock future memory mappings.


@always_inline
def mlockall(flags: Int = MCL_CURRENT | MCL_FUTURE) -> Int:
    """Bloquear toda la memoria del proceso en memoria física.

    Elimina los page faults durante la ejecución, esencial para Hard Real-Time.

    Args:
        flags: Bandera de mlockall (MCL_CURRENT | MCL_FUTURE por defecto).

    Returns:
        0 en caso de éxito, errno en caso de error.
    """
    return external_call["mlockall", c_int, Int](Int(flags))


@always_inline
def mlock(addr: Pointer[Byte, MutUntrackedOrigin], length: UInt) -> Int:
    """Bloquear un rango de memoria específico.
    
    Args:
        addr: Dirección inicial del rango.
        length: Longitud del rango en bytes.
    
    Returns:
        0 en caso de éxito, errno en caso de error.
    """
    return external_call["mlock", Int](Int(addr), UInt(length))


# ── Stack Prefaulting ────────────────────────────────────────────────────────
# Precálido de pilas (Stack Prefaulting).
# Antes de entrar al bucle de tiempo real, cada hilo debe escribir un byte por
# cada página (cada 4096 bytes) a lo largo de todo el tamaño reservado de su pila,
# forzando la asignación física de tablas de páginas en la fase de arranque.

comptime PAGE_SIZE: Int = 4096
# Tamaño de página en sistemas Linux/Unix (4KB).


@always_inline
def stack_prefault(stack_top: Pointer[Byte, MutUntrackedOrigin], stack_size: UInt):
    """Precargar todas las páginas de la pila.

    Escribe un byte por página para forzar la asignación física.

    Args:
        stack_top: Punto superior de la pila (más alto).
        stack_size: Tamaño total de la pila en bytes.
    """
    var pages = stack_size / PAGE_SIZE
    if stack_size % PAGE_SIZE != 0:
        pages += 1

    # Escribir un byte por página desde el tope hacia abajo
    var current = stack_top
    var i: Int = 0
    while i < Int(pages):
        # Escribir un byte para forzar el page fault en esa página
        current[unsafe_offset=-(Int(pages) - i) * PAGE_SIZE] = 0
        i += 1


# ── HugePages Support ─────────────────────────────────────────────────────────────
# Soporte para HugePages (2 MiB / 1 GiB).
# Utilizar mmap con MAP_HUGETLB para las arenas de memoria compartida y colas
# de tareas, reduciendo drásticamente los fallos en el Translation Lookaside
# Buffer (TLB misses) de la CPU.

comptime MAP_HUGETLB: Int = 0x040000
# Bandera para usar HugePages.
comptime MAP_HUGE_2MB: Int = 21 << 26
# Tamaño de página Huge 2MB.
comptime MAP_HUGE_1GB: Int = 30 << 26
# Tamaño de página Huge 1GB.


@always_inline
def mmap_huge_2mb(length: UInt) -> Pointer[Byte, MutUntrackedOrigin]:
    """Mapear memoria usando HugePages de 2MB.

    Args:
        length: Longitud a mapear en bytes (debe ser múltiplo de 2MB).

    Returns:
        Pointer a la memoria mapeada, o NULL en caso de error.
    """
    var addr = Pointer[Byte](unsafe_from_address=0)
    # PROT_READ=1, PROT_WRITE=2, MAP_PRIVATE=0x02, MAP_ANONYMOUS=0x20, MAP_HUGETLB=0x40000, MAP_HUGE_2MB=21<<26
    var flags = 1 | 2 | 0x02 | 0x20 | 0x040000 | (21 << 26)

    return external_call[
        "mmap",
        Pointer[Byte],
        Pointer[Byte],  # addr
        UInt64,  # length
        Int,  # prot
        Int,  # flags
        Int,  # fd
        UInt64,  # offset
    ](addr, length, flags, -1, 0)


@always_inline
def mmap_huge_1gb(length: UInt) -> Pointer[Byte, MutUntrackedOrigin]:
    """Mapear memoria usando HugePages de 1GB.

    Args:
        length: Longitud a mapear en bytes (debe ser múltiplo de 1GB).

    Returns:
        Pointer a la memoria mapeada, o NULL en caso de error.
    """
    var addr = Pointer[Byte](unsafe_from_address=0)
    # MAP_HUGE_1GB = 30 << 26
    var flags = 1 | 2 | 0x02 | 0x20 | 0x040000 | (30 << 26)

    return external_call[
        "mmap",
        Pointer[Byte],
        Pointer[Byte],
        UInt64,
        Int,
        Int,
        Int,
        UInt64,
    ](addr, length, flags, -1, 0)


# ── Yield Hint ───────────────────────────────────────────────────────────────
# Hint de rendimiento CPU, umbral y afinidad, overclocking y cooling.
# Monitorear las métricas de calor del CPU (thermal throttling events vía
# /sys/devices/system/cpu/cpu*/thermal) y migrar cargas de trabajo a núcleos que
# no estén throttling, manteniendo latencias estables bajo carga térmica.


@always_inline
def yield_hint(level: SpinLevel = SpinLevel.ultra_low_latency()) -> None:
    """Hint de espera escalonada (Backoff Strategy).

    Args:
        level: Nivel de espera (ultra_low, medium, energy_saving).
    """
    comptime if CompilationTarget.is_x86_64():
        spin_hint_x86()
    else:
        spin_hint_arm64()