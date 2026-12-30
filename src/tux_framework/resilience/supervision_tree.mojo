# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
"""SupervisionTree - Árbol de supervisión con políticas de reinicio.

Supervisión de hilos/tareas con políticas de reinicio (none, always, backoff).
Integración con Watchdog para degradación segura.
"""

from std.math import Int
from std.atomic import Atomic, Acquire, Release
from tux_framework.resilience.circuit_breaker import CircuitBreaker, CircuitState
from tux_framework.rt.watchdog import Watchdog
from tux_framework.common.errors import HalError

# Políticas de reinicio para supervisor
enum class RestartPolicy
    NoRestart     #< No reiniciar nunca la tarea
    AlwaysRestart #< Siempre reiniciar tras fallo
    BackoffRestart #< Reinicio con backoff exponencial

# Nóud del árbol de supervisión
struct SupervisorNode
    """Nodo en el árbol de supervisión."""
    node_id: Int
    name: String
    task_id: Int
    policy: RestartPolicy
    max_restarts: Int
    restart_count: Atomic[Int]
    failure_count: Atomic[Int]
    state: CircuitState
    watchdog: Watchdog

    def init(node_id: Int, name: String, task_id: Int, policy: RestartPolicy = RestartPolicy.AlwaysRestart, max_restarts: Int = 3) -> SupervisorNode
        var node = SupervisorNode()
        node.node_id = node_id
        node.name = name
        node.task_id = task_id
        node.policy = policy
        node.max_restarts = max_restarts
        node.restart_count = Atomic[Int](0)
        node.failure_count = Atomic[Int](0)
        node.state = CircuitState.Closed
        node.watchdog = Watchdog(timeout_ns=1000000000)  # 1s default
        return node
    
    # Registrar un fallo y evaluar reinicio
    def report_failure(self) -> Bool
        var count = self.failure_count.acquire() + 1
        self.failure_count.release(count)
        
        # Verificar si debemos reiniciar según política
        var should_restart = False
        
        match (self.policy) {
            case (RestartPolicy.AlwaysRestart) => {
                should_restart = True
            }
            case (RestartPolicy.BackoffRestart) => {
                if count >= self.max_restarts {
                    should_restart = True
                }
            }
            case (RestartPolicy.NoRestart) => {
                should_restart = False
            }
        }
        
        if should_restart {
            self.restart_count.acquire() + 1
            self.restart_count.release(self.restart_count.load() + 1)
            self.state = CircuitState.Open  # Abrir circuit breaker temporalmente
            return self._perform_restart()
        }
        return False
    
    # Perform the actual restart
    def _perform_restart(self) -> Bool
        # Lógica de reinicio: detener tarea, resetear estado, re-inicializar
        self.state = CircuitState.Closed
        self.failure_count = Atomic[Int](0)
        self.restart_count = Atomic[Int](0)
        return True
    
    # Obtiene el estado actual del nodo
    def state(self) -> CircuitState
        return self.state
    
    # Obtiene el número de reinicios
    def restart_count(self) -> Int
        return self.restart_count.load()
    
    # Obtiene el número de fallos
    def failure_count(self) -> Int
        return self.failure_count.load()