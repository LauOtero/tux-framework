"""Perfil de tiempo real determinista para el plano de control de DBBridge.

Envuelve la política y el mecanismo de ``tux_framework.rt`` (``detect_kernel_rt``,
``plan_cores``, ``bind_current``) y, opcionalmente, el ajuste de kernel de
``tux_framework.sys.tuning``. Todo aplica con degradación segura: en Linux sin
``PREEMPT_RT`` o sin privilegios el modo efectivo baja a ``soft`` con
``binding.degraded == True``; en macOS usa QoS ``USER_INTERACTIVE`` sin afinidad
ni ``mlockall``.
"""

from tux_framework.rt.policy import (
    RtBinding,
    RtClass,
    RtMode,
    bind_current,
    detect_kernel_rt,
    plan_cores,
)
from tux_framework.sys.tuning import TuneOutcome, TuningState


@fieldwise_init
struct DbRtProfile(Copyable, Movable):
    """Enlace RT efectivo y estado de ajuste del kernel de un worker DB."""

    var binding: RtBinding
    var tuning: TuningState
    var tuned: Bool

    @staticmethod
    def apply(
        cls: RtClass = RtClass.io,
        requested: RtMode = RtMode.soft,
        tune: Bool = False,
    ) -> Self:
        """Detecta kernel/plan, enlaza el hilo actual y opcionalmente ajusta.

        Args:
            cls: Clase RT a solicitar (``io`` por defecto, workers DB).
            requested: Modo RT solicitado; ``hard`` degrada si faltan apoyos.
            tune: Aplica C-states, THP y throttling RT vía ``TuningState``.

        Returns:
            Perfil con el ``RtBinding`` efectivo y si se aplicó ajuste.
        """
        var info = detect_kernel_rt()
        var plan = plan_cores(info)
        var binding = bind_current(info, plan, cls, requested, True)
        var tuning = TuningState()
        var tuned = False
        if tune:
            var cstates = tuning.apply_cstates()
            var thp = tuning.apply_thp()
            var rt_thr = tuning.apply_rt_throttling()
            tuned = (
                cstates == TuneOutcome.applied
                or thp == TuneOutcome.applied
                or rt_thr == TuneOutcome.applied
            )
        return DbRtProfile(binding.copy(), tuning^, tuned)

    def restore(mut self) -> Bool:
        """Revierte el ajuste de kernel aplicado (idempotente)."""
        if not self.tuned:
            return True
        var ok = self.tuning.restore_all()
        self.tuned = False
        return ok

    def is_hard(self) -> Bool:
        """Indica si el enlace efectivo es tiempo real duro."""
        return self.binding.is_hard()

    def degraded(self) -> Bool:
        """Indica si la política RT degradó respecto a lo solicitado."""
        return self.binding.degraded
