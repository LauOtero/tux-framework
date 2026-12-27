---
name: mojo-tux-framework-memory
description: Memoria heterogenea de tux-framework con Buffer type-state, ArenaAllocator, BufferPool, politicas de colocacion y zero-copy. Usala al gestionar buffers, alineacion de 64 B o evitar asignacion dinamica.
---

# Memoria heterogénea, arenas, pools y zero-copy

Reparto por componente:

- `src/tux_framework_common/memory/` (`-I src/tux_framework_common`): `Buffer` type-state y
  `ArenaAllocator` (agnósticos de runtime).
- `src/tux_framework/memory/` (`-I src`): `BufferPool` (reutilización determinista) y
  `zerocopy.mojo` (DMA-BUF Linux / Unified Apple macOS).

## Espacios de memoria

`MemorySpace` y `MemorySpaceMask` viven en
`src/tux_framework_common/contracts/domain.mojo`:

```mojo
from contracts.domain import MemorySpace, MemorySpaceMask
```

`MemorySpace`: `host`, `device`, `managed`, `pinned`, `dmabuf`,
`shared_virtual`. `MemorySpaceMask` (`HOST`, `DEVICE`, `MANAGED`, `PINNED`,
`DMABUF`, `SHARED_VIRTUAL`) tiene `has`, `join`, `without`.

`PlacementPolicy` vive en `src/tux_framework_common/contracts/placement.mojo`:
`auto`, `managed`, `zerocopy`, `staging`, `device_resident`.

```mojo
from contracts.domain import MemorySpaceMask
from contracts.placement import PlacementPolicy, choose_policy

var mask = MemorySpaceMask.HOST | MemorySpaceMask.MANAGED | MemorySpaceMask.DMABUF
print(choose_policy(mask, false) == PlacementPolicy.managed)   # True
print(choose_policy(mask, true) == PlacementPolicy.staging)    # True (realtime)
```

Prioridad sin realtime: `managed` → `zerocopy` (DMA-BUF) → `staging`;
con `realtime = True` siempre `staging` (determinismo).

## Buffer type-state

`src/tux_framework_common/memory/buffer.mojo`: `Buffer[dtype: DType, space: MemorySpace](Movable)`.

```mojo
from contracts.domain import MemorySpace
from memory.arena import ArenaAllocator

def ejemplo() raises:
    var arena = ArenaAllocator(capacity=4096, alignment=64)
    var buf = arena.allocate_buffer[DType.float32, MemorySpace.host](len=16)
    buf.fill(1.0)
    buf.unsafe_ptr().unsafe_store(0, Float32(2.5))
    print(buf.len(), buf.memory_space(), buf.version())   # 16 MemorySpace.host 0
    buf.bump_version()
    print(buf.version())                                   # 1
    print(arena.used_bytes())                              # 64
```

Métodos: `unsafe_ptr() -> MutPointer[Scalar[Self.dtype], MutUntrackedOrigin]`,
`len()`, `memory_space()`, `version()`, `bump_version()`,
`copy_from(src: ImmPointer[...])` y `fill(value)` (ambos con `vectorize`,
`unroll_factor=4`, cola escalar y retorno temprano si `len == 0`).

Reglas:

- El espacio de memoria es parámetro de compilación (`type-state`): no se puede
  confundir un buffer host con uno device.
- `Buffer` es una vista **no propietaria**; el dueño es la arena, el pool o el
  backend.
- Un `MutPointer` se convierte implícitamente en `ImmPointer` al pasarlo a
  `copy_from`; no inventes casts de origin.
- `Buffer` es `Movable`, no lo pases por valor copiándolo.

## ArenaAllocator

`src/tux_framework_common/memory/arena.mojo`: arena *bump* sobre
`Allocation[UInt8, alignment=64 B]`; la base y cada asignación tienen
alineación mínima de 64 B (`_align = max(alignment, 64)`).

```mojo
var arena = ArenaAllocator(capacity=4096, alignment=64)
var raw = arena.allocate(bytes=100, align=64)   # raises HalError
print(arena.used_bytes())                        # 100
print(arena.capacity_bytes())                    # 4096
```

- `allocate(bytes, align)` rechaza `bytes < 0` con `invalid_argument`, redondea
  con `align_up` y lanza `HalErrorKind.out_of_memory` si
  `next + bytes > capacity`.
- `deallocate(ptr)` es no-op; la liberación es colectiva en
  `__deinit__(deinit self)` con `dealloc(self._storage^)`.
- `allocate_buffer[dtype, space](len)` crea un `Buffer` con versión 0 y el
  offset queda alineado a `self._align`.
- `trait Allocator` requiere `allocate(mut self, bytes, align) raises HalError`
  y `deallocate(self, ptr)`.

## BufferPool (`src/tux_framework/memory/pool.mojo`)

Pool de slots fijos con pila intrusiva de índices; `acquire`/`release` son
O(1) deterministas, sin llamadas al sistema ni fragmentación.

```mojo
from tux_framework.memory.pool import BufferPool, MAX_POOL_SLOTS, POOL_ALIGN

var pool = BufferPool(slot_bytes=4096)   # raises HalError si slot_bytes <= 0
pool.prefault()                          # toca páginas para evitar page faults
var slot = pool.acquire()                # MutPointer[UInt8]; out_of_memory si lleno
print(pool.available(), pool.in_use(), pool.alignment())  # 63 1 64|128
assert_true(pool.release(slot))
```

- Constantes: `MAX_POOL_SLOTS = 64`, `POOL_ALIGN = 128` en macOS / `64` en el
  resto. `slot_bytes`, `num_slots`, `available`, `in_use`, `alignment`,
  `capacity_bytes`, `try_acquire` (`Optional`), `acquire`, `release`,
  `acquire_buffer[dtype, space](len)`, `release_buffer`, `reset`, `prefault`.
- El bloque contiguo se reserva en construcción (`alloc` alineado a
  `POOL_ALIGN`) y se libera en `__deinit__`; `release` devuelve `False` si el
  puntero no pertenece al pool.
- Úsalo para buffers de E/S/cómputo de tamaño fijo en rutas de baja latencia
  (p. ej. junto a `exec/queue` o `ipc/shm_channel`).

## Zero-copy (`src/tux_framework/memory/zerocopy.mojo`)

- `ZeroCopyInfo.probe()` detecta `dma_buf_available` (`/dev/dma_heap`,
  `/sys/kernel/dmabuf`) y `unified_available` (solo macOS); `kind()` devuelve
  `ZeroCopyKind.none | dmabuf | unified`.
- `DmaBufAllocator(bytes)` (Linux, `available()`) reserva memoria DMA-BUF
  mapeada en CPU con `begin_cpu_access()`/`end_cpu_access()`, `fd()`, `ptr()`,
  `to_buffer[dtype, space]()` y RAII en `__deinit__`; si no disponible lanza
  `HalErrorKind.not_supported` (degradar a staging/arena).
- `UnifiedAppleAllocator(bytes)` (macOS Apple Silicon, `available()`,
  `is_unified()`, alineación de página Apple 16 KiB) expone la misma interfaz
  `to_buffer`.
- En `PLACEMENT`/realtime elige `staging`; zero-copy solo cuando el
  dispositivo lo soporta (`CapabilitySet.DMA_BUF`/`UNIFIED_MEM`) y se mide.

## Reglas de cero asignación dinámica

- Prohibido `malloc`/`free` y asignaciones implícitas en rutas de runtime;
  CI lo verifica con `tools/ci/check_no_malloc.py` (cubre `src/`, `plugins/` y
  `sdk/include/`).
- `alloc(Layout[UInt8, alignment=...](length=capacity))` solo se usa al
  construir `ArenaAllocator`/`BufferPool`; `dealloc` solo en su `__deinit__`.
- En código de producción usa `Array[T, N]` fijo, `ArenaAllocator` o
  `BufferPool`; `List[T]` queda para tests y ejemplos.
- **Buffers de sistema perezosos:** `net/raw_l2.mojo` declara `bpf_buf` como
  `List[UInt8]` vacía y solo la asigna (32 KiB) al abrir `/dev/bpf*` en macOS;
  en Linux `RawL2Socket` ocupa 64 B en vez de 32 KiB embebidos por socket.
  Evita campos grandes no usados en todas las plataformas y mantiene el RSS
  mínimo en SBC. `storage/resilience.mojo` y `rt/tdma.mojo` no reservan
  buffers dinámicos persistentes.
- No uses `dtype.sizeof()`: usa `size_of[dtype]()` de `std.sys.info`.
- Alineación objetivo 64 B (128 B Apple Silicon); verifícala con `size_of` y
  `alignment()` en tests.

## Añadir espacio o política

1. Añade el caso en `MemorySpace` (`contracts/domain.mojo`) y su bit en
   `MemorySpaceMask`.
2. Añade la política a `PlacementPolicy` (`contracts/placement.mojo`) y
   actualiza `choose_policy`.
3. Propaga la detección en `ZeroCopyInfo` o `Runtime.discover()`.
4. Actualiza `Buffer`/backend si necesita métodos nuevos.
5. Añade pruebas en `tests/unit/test_memory.mojo` y `tests/integration/test_zerocopy.mojo`
   y documenta en el manual y en `.trae/rules/arquitectura-tux-framework.md`.
