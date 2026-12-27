"""Sesión de núcleo aislado con el broker TuxCoreRT v0.1 (`tux_framework.rt`).

`CorertSession` compone el cliente UDS de `tux_framework.ipc.corert` con la política
de tiempo real de tux-framework (`rt.policy`, `rt.sched`, `pin_to_cpus`) para que
cualquier consumidor pueda:

1. Adquirir un lease de núcleo aislado en el broker (`ACQUIRE`), bien de forma
   automática (el broker reserva el núcleo físico libre de mayor índice con sus
   hermanos SMT) o solicitando una CPU explícita (`ISOLATED_CORE`).
2. Consultar `COREINFO` cuando la CPU es explícita para obtener sus hermanos
   SMT y, si se permite usar todos los hilos reales, solicitar y fijar afinidad
   al núcleo físico completo con `pin_to_cpus`.
3. Aplicar el plan de tiempo real de tux-framework sobre las CPUs del lease
   (`bind_current` con `CorePlan` derivado), degradando al plan local si el
   broker no está disponible.
4. Liberar el lease (`RELEASE`) y cerrar la conexión al terminar.

Sin asignación dinámica en la ruta de configuración y con degradación segura:
`acquire` nunca lanza excepciones.
"""

from std.collections import Array

from tux_framework.ipc.corert import (
    CORERT_MAX_CPUS,
    CorertClient,
    CorertMsg,
    CorertProfile,
)
from tux_framework.rt.fastclock import pin_to_cpus
from tux_framework.rt.policy import (
    CorePlan,
    KernelRtInfo,
    RtBinding,
    RtClass,
    RtMode,
    bind_current,
)
from tux_framework.rt.sched import CpuList


def _broker_acquire(
    mut client: CorertClient,
    isolated_core: Int,
    use_all_threads: Bool,
    app_name: String,
) raises -> CorertMsg:
    """Adquiere el lease del núcleo aislado (explícito o automático).

    Con núcleo explícito consulta `COREINFO` para obtener los hermanos SMT y
    solicita todos los hilos reales del núcleo físico si `use_all_threads`.
    """
    if isolated_core >= 0:
        var topo = client.core_topology(UInt32(isolated_core))
        var requested = Array[UInt32, CORERT_MAX_CPUS](fill=UInt32(0))
        if not use_all_threads:
            requested[0] = UInt32(isolated_core)
            return client.acquire(
                CorertProfile.low_latency,
                app_name,
                requested.unsafe_ptr().as_imm(),
                1,
            )
        var nreq = Int(topo.n_siblings)
        if nreq > CORERT_MAX_CPUS:
            nreq = CORERT_MAX_CPUS
        for i in range(nreq):
            requested[i] = topo.siblings[i]
        return client.acquire(
            CorertProfile.low_latency,
            app_name,
            requested.unsafe_ptr().as_imm(),
            nreq,
        )
    var dummy = Array[UInt32, 1](fill=UInt32(0))
    return client.acquire(
        CorertProfile.low_latency,
        app_name,
        dummy.unsafe_ptr().as_imm(),
        0,
    )


struct CorertSession(Movable):
    """Sesión con el broker TuxCoreRT v0.1: lease aislado + afinidad RT."""

    var client: CorertClient
    var leased_cpus: Array[UInt32, CORERT_MAX_CPUS]
    var leased_count: Int
    var primary_cpu: Int
    var use_all_threads: Bool
    var attempted_broker: Bool

    def __init__(out self):
        self.client = CorertClient()
        self.leased_cpus = Array[UInt32, CORERT_MAX_CPUS](fill=UInt32(0))
        self.leased_count = 0
        self.primary_cpu = -1
        self.use_all_threads = True
        self.attempted_broker = False

    def attempted(self) -> Bool:
        """True si la configuración solicitó usar el broker TuxCoreRT."""
        return self.attempted_broker

    def active(self) -> Bool:
        """True si hay un lease de núcleo aislado activo."""
        return self.leased_count > 0

    def session(self) -> UInt32:
        """Identificador de lease asignado por el broker (0 si inactivo)."""
        return self.client.session

    def state(self) -> UInt32:
        """Estado agregado reportado por el broker (`CorertState`)."""
        return self.client.state

    def acquire(
        mut self,
        socket: String,
        isolated_core: Int,
        use_all_threads: Bool,
        auto_isolated: Bool,
        app_name: String = "",
    ):
        """Conecta al broker y adquiere el lease del núcleo aislado.

        `socket` vacío o la ruta primaria inexistente activa el descubrimiento
        (`/run`, `/var/run`, `/tmp`). `isolated_core < 0` solicita reserva
        automática; un índice explícito consulta `COREINFO` y pide el núcleo
        físico completo (o solo la CPU indicada) según `use_all_threads`.
        `app_name` identifica al consumidor ante el broker (vacío = genérico).
        Si el broker no está disponible o rechaza la petición, la sesión queda
        inactiva sin lanzar excepciones.
        """
        self.attempted_broker = auto_isolated or isolated_core >= 0
        self.use_all_threads = use_all_threads
        if not self.attempted_broker:
            return
        try:
            self.client.connect(socket)
            var resp = _broker_acquire(
                self.client, isolated_core, use_all_threads, app_name
            )
            var n = Int(resp.n_cpus)
            if n > CORERT_MAX_CPUS:
                n = CORERT_MAX_CPUS
            for i in range(n):
                self.leased_cpus[i] = resp.cpus[i]
            self.leased_count = n
            if n > 0:
                self.primary_cpu = Int(self.leased_cpus[0])
        except:
            self.leased_count = 0
            self.primary_cpu = -1

    def bind_rt(
        mut self, kinfo: KernelRtInfo, plan: CorePlan
    ) -> RtBinding:
        """Aplica la política RT de tux-framework sobre el lease o el plan local.

        Con lease activo construye un `CorePlan` con las CPUs asignadas, aplica
        prioridad/afinidad con `bind_current` y, si `use_all_threads` y hay
        varios hilos reales, amplía la afinidad a todos los hermanos SMT con
        `pin_to_cpus`. Sin lease degrada al `plan` local de tux_framework.
        """
        if self.leased_count > 0:
            var rt_cpus = CpuList()
            for i in range(self.leased_count):
                rt_cpus.add(self.leased_cpus[i])
            var lease_plan = CorePlan(
                total_cpus=kinfo.num_cpus,
                housekeeping_cpus=CpuList(),
                rt_cpus=rt_cpus^,
                control_cpu=Int32(self.primary_cpu),
                control_dedicated=True,
                isolated_from_kernel=True,
            )
            var b = bind_current(
                kinfo, lease_plan, RtClass.control_cycle, RtMode.hard, False
            )
            if self.use_all_threads and self.leased_count > 1:
                try:
                    pin_to_cpus(
                        self.leased_cpus.unsafe_ptr().as_imm(),
                        self.leased_count,
                    )
                except:
                    b.affinity_applied = False
            return b
        return bind_current(
            kinfo, plan, RtClass.control_cycle, RtMode.hard, False
        )

    def close(mut self):
        """Libera el lease (RELEASE) y cierra la conexión con el broker."""
        self.client.disconnect()
        self.leased_count = 0
        self.primary_cpu = -1
