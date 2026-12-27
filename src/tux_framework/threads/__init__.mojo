"""Capa canónica de concurrencia OS de tux-framework (``tux_framework.threads``).

Crea y une hilos del sistema operativo, comparte estado mediante atómicos y
mutex, y reparte bucles entre núcleos con ``parallel_for``. No depende de nada
fuera de la biblioteca estándar de Mojo y de los símbolos pthread que libc
exporta; ``num_cpus`` y ``pin_current_to_cpu`` delegan en ``tux_framework.rt``.

```mojo
from tux_framework.threads import parallel_for, num_cpus, AtomicCounter
```

Empieza por ``tux_framework.threads.parallel`` para el contrato de
``parallel_for``, ``tux_framework.threads.pool`` para workers de vida larga,
``tux_framework.threads.thread`` para reglas de creación y envío, y
``tux_framework.threads.atomic`` para las vistas atómicas.
"""

from .atomic import (
    AtomicCounter,
    AtomicFlag,
    atomic_fence_acquire,
    atomic_fence_release,
    atomic_fetch_add,
    atomic_load_acquire,
    atomic_load_relaxed,
    atomic_store_relaxed,
    atomic_store_release,
)
from .ffi import I64Ptr, NULL, OpaquePtr, i64_ptr, opaque_ptr
from .mutex import (
    COND_BYTES,
    CondVar,
    CondVarRef,
    MUTEX_BYTES,
    Mutex,
    MutexRef,
)
from .parallel import (
    TaskFn,
    ThreadGroup,
    WorkFn,
    join_all,
    parallel_for,
    spawn_n,
)
from .pool import (
    PoolTaskFn,
    TypedPool,
    WorkerFn,
    WorkerPool,
)
from .thread import (
    StartFn,
    ThreadHandle,
    current_thread_id,
    num_cpus,
    pin_current_to_cpu,
    yield_now,
)
