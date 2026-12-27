"""Configuración opcional de ejecución de la fachada Tier 0."""

from contracts.domain import BackendId
from contracts.placement import PlacementPolicy


struct Config(Copyable, Movable, ImplicitlyCopyable):
    """Configuración opcional; `Config.auto()` es el valor por defecto."""

    var policy: PlacementPolicy
    var prefer: BackendId
    var budget_ns: UInt32
    var realtime: Bool

    def __init__(out self):
        self.policy = PlacementPolicy.auto
        self.prefer = BackendId.unknown
        self.budget_ns = 0
        self.realtime = False

    @staticmethod
    def auto() -> Config:
        return Config()

    def with_policy(self, policy: PlacementPolicy) -> Config:
        var cfg = self.copy()
        cfg.policy = policy
        return cfg

    def with_prefer(self, backend: BackendId) -> Config:
        var cfg = self.copy()
        cfg.prefer = backend
        return cfg

    def with_budget_ns(self, budget_ns: UInt32) -> Config:
        var cfg = self.copy()
        cfg.budget_ns = budget_ns
        return cfg

    def as_realtime(self) -> Config:
        var cfg = self.copy()
        cfg.realtime = True
        cfg.policy = PlacementPolicy.staging
        return cfg
