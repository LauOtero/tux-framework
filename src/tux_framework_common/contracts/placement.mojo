"""Política de colocación de memoria según capacidades y modo tiempo real."""

from contracts.domain import MemorySpaceMask


enum PlacementPolicy(Equatable, ImplicitlyCopyable):
    case auto
    case managed
    case zerocopy
    case staging
    case device_resident


def choose_policy(available: UInt32, realtime: Bool) -> PlacementPolicy:
    """Selecciona la política preferente para un dispositivo."""
    guard not realtime else:
        return PlacementPolicy.staging
    if (available & MemorySpaceMask.MANAGED) != 0:
        return PlacementPolicy.managed
    if (available & MemorySpaceMask.DMABUF) != 0:
        return PlacementPolicy.zerocopy
    return PlacementPolicy.staging
