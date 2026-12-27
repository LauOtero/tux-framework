"""Registro de metadatos de kernels (capacidades requeridas y WCET)."""

from std.collections import Array
from std.math import max

from contracts.capabilities import CapabilitySet
from contracts.domain import BackendId
from tux_framework.dispatch.table import OpId, Tier

comptime MAX_KERNELS = 8


struct KernelSpec(Copyable, Movable, ImplicitlyCopyable):
    """Metadatos de un kernel: capacidades mínimas, WCET y destino."""

    var op: OpId
    var required_caps: CapabilitySet
    var wcet_ns: UInt32
    var backend: BackendId
    var tier: Tier

    def __init__(
        out self,
        op: OpId,
        required_caps: CapabilitySet,
        wcet_ns: UInt32,
        backend: BackendId = BackendId.unknown,
        tier: Tier = Tier.cpu_simd,
    ):
        self.op = op
        self.required_caps = required_caps
        self.wcet_ns = wcet_ns
        self.backend = backend
        self.tier = tier

    def wcet_ns_for(
        self,
        elems: Int,
        bytes_per_elem: Int = 4,
        dispatch_ns: UInt32 = 0,
        sync_ns: UInt32 = 0,
        min_bw_mb_s: UInt32 = 1000,
    ) -> UInt32:
        """Cota WCET por construcción: L_dispatch + ceil(n·bpe/B_min) + L_sync.

        `min_bw_mb_s` es el ancho de banda mínimo garantizado en MB/s (10⁶ B/s).
        """
        var n = max(elems, 0)
        var bpe = max(bytes_per_elem, 1)
        var bw = max(Int(min_bw_mb_s), 1) * 1_000_000
        var bytes_total = n * bpe
        var transfer_ns = (bytes_total * 1_000_000_000 + bw - 1) // bw
        var total = (
            Int(dispatch_ns) + transfer_ns + Int(sync_ns)
        )
        if total > Int(UInt32.max):
            return UInt32.max
        return UInt32(total)


def _empty_spec() -> KernelSpec:
    return KernelSpec(OpId.generic, CapabilitySet(0), 0)


struct KernelRegistry(Copyable, Movable):
    var _specs: Array[KernelSpec, MAX_KERNELS]
    var _count: Int

    def __init__(out self):
        self._specs = Array[KernelSpec, MAX_KERNELS](fill=_empty_spec())
        self._count = 0

    def register(mut self, spec: KernelSpec):
        guard self._count < MAX_KERNELS else:
            return
        self._specs[self._count] = spec
        self._count += 1

    def len(self) -> Int:
        return self._count

    def get(self, i: Int) -> KernelSpec:
        guard i >= 0 and i < self._count else:
            return _empty_spec()
        return self._specs[i]

    def find(self, op: OpId) -> KernelSpec:
        for i in range(self._count):
            var spec = self._specs[i]
            if spec.op == op:
                return spec
        return _empty_spec()

    def find_for(self, op: OpId, backend: BackendId) -> KernelSpec:
        """Busca un KernelSpec por operación y backend concretos."""
        for i in range(self._count):
            var spec = self._specs[i]
            if spec.op == op and spec.backend == backend:
                return spec
        return _empty_spec()

    def supports(self, spec: KernelSpec, caps: CapabilitySet) -> Bool:
        """True si el dispositivo posee todas las capacidades requeridas."""
        if spec.required_caps.bits == 0:
            return True
        return (caps.bits & spec.required_caps.bits) == spec.required_caps.bits

    def is_available(self, op: OpId, caps: CapabilitySet) -> Bool:
        """True si existe un KernelSpec para `op` compatible con `caps`."""
        for i in range(self._count):
            var spec = self._specs[i]
            if spec.op == op and self.supports(spec, caps):
                return True
        return False

    def wcet_ns(self, op: OpId, default: UInt32 = 0) -> UInt32:
        """Cota WCET registrada para `op` (o `default` si no existe)."""
        for i in range(self._count):
            var spec = self._specs[i]
            if spec.op == op:
                return spec.wcet_ns
        return default
