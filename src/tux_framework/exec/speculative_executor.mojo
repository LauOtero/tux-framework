# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
"""SpeculativeExecutor - Ejecutor especulativo con confirmación/cancelación.

Ejecución especulativa de tareas con mecanismo de confirmación/cancelación usando
AtomicFlag para tracking. Watchdog WCET para tareas especulativas.
"""

from std.atomic import AtomicFlag, Acquire, Release
from std.math import Int
from tux_framework.exec.executor import HalExecutor
from tux_framework.rt.fastclock import TscClock, LatencyHistogram
from tux_framework.common.errors import HalError

# Estado de una tarea especulativa
enum class SpeculativeState
    Pending   #< Tarea pendiente de ejecución
    Speculating #< Taya en ejecución especulativa
    Confirmed #< Tarea confirmada (resultado válido)
    Cancelled #< Tarea cancelada
    Failed    #< Tarea fallida

struct SpeculativeTask
    """Tarea individual de ejecución especulativa."""
    task_id: Int
    state: SpeculativeState
    wcet_ns: Int  # WCET estimado en nanosegundos
    result: Pointer[Void]  # Puntero al resultado (opcional)
    confirmed: Atomic[Bool]  # Bandera de confirmación
    cancelled: Atomic[Bool]  # Bandera de cancelación

struct SpeculativeExecutor
    """Ejecutor especulativo con confirmación/cancelación."""
    
    var executor: HalExecutor
    var clock: TscClock
    var histogram: LatencyHistogram
    var tasks: Array[SpeculativeTask, Int]
    var next_task_id: Atomic[Int]
    var speculating: Atomic[Bool]  # Hay tarea especulativa en curso
    var watchdog_threshold: Int  # WCET máximo aceptado [ns]

    def init(executor: HalExecutor, watchdog_threshold_ns: Int = 1000000) -> SpeculativeExecutor
        var se = SpeculativeExecutor()
        se.executor = executor
        se.clock = TscClock()
        se.histogram = LatencyHistogram()
        se.tasks = Array[SpeculativeTask, Int](64)  # Máximo 64 tareas concurrentes
        se.next_task_id = Atomic[Int](0)
        se.speculating = Atomic[Bool](False)
        se.watchdog_threshold = watchdog_threshold_ns
        
        # Inicializar tareas
        for i in range(0, 64) {
            se.tasks[i] = SpeculativeTask(
                task_id=i,
                state=SpeculativeState.Pending,
                wcet_ns=0,
                result=None,
                confirmed=Atomic[Bool](False),
                cancelled=Atomic[Bool](False)
            )
        }
        return se
    
    # Submite una tarea para ejecución especulativa
    def submit(self, task: SpeculativeTask) -> Int
        var idx = self.next_task_id.acquire()
        var task_id = idx
        self.next_task_id.release(idx + 1)
        
        # Marcar tarea como pending
        task.state = SpeculativeState.Pending
        task.task_id = task_id
        task.confirmed = Atomic[Bool](False)
        task.cancelled = Atomic[Bool](False)
        
        # Colocar en array de tareas
        if task_id < 64 {
            self.tasks[task_id] = task
        }
        
        # Marcar que hay especulación en curso
        if !self.speculating.acquire() {
            self.speculating.release(True)
        }
        
        return task_id
    
    # Confirma una tarea completada con éxito
    def confirm(self, task_id: Int) -> Bool
        if task_id < 64 && self.tasks[task_id].state == SpeculativeState.Speculating {
            self.tasks[task_id].confirmed = Atomic[Bool](True)
            self.speculating = Atomic[Bool](False)
            return True
        }
        return False
    
    # Cancela una tarea en ejecución
    def cancel(self, task_id: Int) -> Bool
        if task_id < 64 {
            self.tasks[task_id].cancelled = Atomic[Bool](True)
            self.speculating = Atomic[Bool](False)
            return True
        }
        return False
    
    # Obtiene el estado de una tarea
    def state(self, task_id: Int) -> SpeculativeState
        if task_id < 64 {
            return self.tasks[task_id].state
        }
        return SpeculativeState.Pending
    
    # Obtiene el resultado de una tarea confirmada
    def result(self, task_id: Int) -> Pointer[Void]
        if task_id < 64 && self.tasks[task_id].confirmed {
            return self.tasks[task_id].result
        }
        return None
    
    # Verifica si hay tarea especulativa en curso
    def is_speculating(self) -> Bool
        return self.speculating.load()
    
    # Verifica WCET de una tarea
    def wcet(self, task_id: Int) -> Int
        if task_id < 64 {
            return self.tasks[task_id].wcet_ns
        }
        return 0
    
    # Ejecutar tarea con watchdog WCET
    def execute(self, task_id: Int) -> Bool
        if task_id >= 64 { return False }
        
        var task = self.tasks[task_id]
        var start = self.clock.now_ns()
        
        # Ejecutar través del HalExecutor
        var result = self.executor.execute(task_id)
        
        var elapsed = self.clock.now_ns() - start
        self.histogram.record(elapsed)
        
        # Verificar WCET
        if elapsed > self.watchdog_threshold {
            # Timeout: cancelar tarea
            self.cancel(task_id)
            return False
        }
        
        # Confirmar éxito
        self.confirm(task_id)
        return True