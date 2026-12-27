"""Tabla de dispatch congelada en `discover()` y resolución determinista."""

from std.collections import Array
from std.os import abort

from contracts.config import Config
from contracts.domain import BackendId

comptime MAX_SLOTS = 16


enum OpId(Equatable, ImplicitlyCopyable):
    case map_f32
    case reduce_f32
    case crc32c
    case crc
    case infer
    case generic


enum Tier(Equatable, ImplicitlyCopyable):
    case software
    case cpu_simd
    case accelerator


@fieldwise_init
struct DispatchSlot(Copyable, Movable, ImplicitlyCopyable):
    var op: OpId
    var tier: Tier
    var backend: BackendId
    var threshold: Int
    var wcet_ns: UInt32
    var enabled: Bool


def _empty_slot() -> DispatchSlot:
    return DispatchSlot(
        OpId.generic, Tier.software, BackendId.software, 0, 0, False
    )


def _tier_rank(tier: Tier) -> Int:
    match tier:
        case .software:
            return 0
        case .cpu_simd:
            return 1
        case .accelerator:
            return 2


struct DispatchTable(Copyable, Movable):
    """Tabla fija congelada tras el descubrimiento; sin asignación al resolver."""

    var _slots: Array[DispatchSlot, MAX_SLOTS]
    var _count: Int
    var _frozen: Bool

    def __init__(out self):
        self._slots = Array[DispatchSlot, MAX_SLOTS](fill=_empty_slot())
        self._count = 0
        self._frozen = False

    def add(mut self, slot: DispatchSlot):
        guard self._count < MAX_SLOTS else:
            return
        self._slots[self._count] = slot
        self._count += 1

    def freeze(mut self):
        self._frozen = True

    def is_frozen(self) -> Bool:
        return self._frozen

    def len(self) -> Int:
        return self._count

    @inline(.always)
    def resolve(self, op: OpId, elems: Int) -> DispatchSlot:
        guard self._frozen else:
            abort("DispatchTable no congelada: llame a Runtime.discover()")

        # 1) Mejor tier cuyo umbral se cumple.
        var best = _empty_slot()
        var have_best = False
        var best_rank = -1
        for i in range(self._count):
            var slot = self._slots[i]
            if slot.enabled and slot.op == op and elems >= slot.threshold:
                var rank = _tier_rank(slot.tier)
                if (not have_best) or rank > best_rank:
                    best = slot
                    best_rank = rank
                    have_best = True
        if have_best:
            return best

        # 2) Fallback: menor tier habilitado para la operación.
        var fallback = _empty_slot()
        var have_fb = False
        var fb_rank = 100
        for i in range(self._count):
            var slot = self._slots[i]
            if slot.enabled and slot.op == op:
                if slot.tier == Tier.accelerator:
                    continue
                var rank = _tier_rank(slot.tier)
                if (not have_fb) or rank < fb_rank:
                    fallback = slot
                    fb_rank = rank
                    have_fb = True
        if have_fb:
            return fallback

        # 3) Fallback software universal.
        return DispatchSlot(op, Tier.software, BackendId.software, 0, 0, True)

    @inline(.always)
    def resolve_with_config(
        self, op: OpId, elems: Int, cfg: Config
    ) -> DispatchSlot:
        """Resuelve aplicando preferencia de backend y modo tiempo real.

        - `cfg.prefer`: si el backend solicitado está habilitado y cumple el
          umbral, se elige; si no, se degrada a la resolución normal.
        - `cfg.realtime`: excluye el tier acelerador (offload no determinista).
        - La cuarentena de un dispositivo desactiva sus slots (`enabled=False`),
          por lo que nunca se seleccionan aquí.
        """
        guard self._frozen else:
            abort("DispatchTable no congelada: llame a Runtime.discover()")

        # 1) Preferencia explícita de backend.
        if cfg.prefer != BackendId.unknown:
            for i in range(self._count):
                var slot = self._slots[i]
                if (
                    slot.enabled
                    and slot.op == op
                    and slot.backend == cfg.prefer
                    and elems >= slot.threshold
                ):
                    if cfg.realtime and slot.tier == Tier.accelerator:
                        continue
                    return slot

        # 2) Mejor tier cuyo umbral se cumple.
        var best = _empty_slot()
        var have_best = False
        var best_rank = -1
        for i in range(self._count):
            var slot = self._slots[i]
            if slot.enabled and slot.op == op and elems >= slot.threshold:
                if cfg.realtime and slot.tier == Tier.accelerator:
                    continue
                var rank = _tier_rank(slot.tier)
                if (not have_best) or rank > best_rank:
                    best = slot
                    best_rank = rank
                    have_best = True
        if have_best:
            return best

        # 3) Fallback: menor tier habilitado para la operación.
        var fallback = _empty_slot()
        var have_fb = False
        var fb_rank = 100
        for i in range(self._count):
            var slot = self._slots[i]
            if slot.enabled and slot.op == op:
                if slot.tier == Tier.accelerator:
                    continue
                var rank = _tier_rank(slot.tier)
                if (not have_fb) or rank < fb_rank:
                    fallback = slot
                    fb_rank = rank
                    have_fb = True
        if have_fb:
            return fallback

        # 4) Fallback software universal.
        return DispatchSlot(op, Tier.software, BackendId.software, 0, 0, True)

    def quarantine_backend(mut self, backend: BackendId) -> Int:
        """Desactiva los slots de un backend; devuelve cuántos desactivó."""
        var disabled = 0
        for i in range(self._count):
            if self._slots[i].backend == backend and self._slots[i].enabled:
                self._slots[i].enabled = False
                disabled += 1
        return disabled

    def quarantine_tier(mut self, tier: Tier) -> Int:
        """Desactiva los slots de un tier (p. ej. accelerator) en runtime."""
        var disabled = 0
        for i in range(self._count):
            if self._slots[i].tier == tier and self._slots[i].enabled:
                self._slots[i].enabled = False
                disabled += 1
        return disabled

    def enabled_count(self, op: OpId) -> Int:
        var count = 0
        for i in range(self._count):
            if self._slots[i].op == op and self._slots[i].enabled:
                count += 1
        return count
