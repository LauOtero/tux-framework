# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
"""CircuitBreaker - Circuit Breaker con estados closed/open/half-open.

Monitor de fallos con umbral configurable, timeout de recuperación y estados
transicionables para degradación segura (fallo cerrado → abierto).
"""

from std.math import Int
from std.atomic import Atomic, Acquire, Release
from tux_framework.common.errors import HalError

# Estados del Circuit Breaker
enum class CircuitState
    Closed    #< Estado normal: operaciones permitidas
    Open      #< Estado abierto: bloqueo de operaciones
    HalfOpen  #< Estado medio: prueba de recuperación

# Umbral de fallos para abrir el circuit breaker
struct FailureThreshold
    # Número de fallos consecutivos para abrir
    fail_count: Int
    # Timeout de recuperación en nanosegundos
    recovery_timeout_ns: Int
    # Contador atómico de fallos
    _fail_counter: Atomic[Int]
    # Marca de tiempo del primer fallo
    _first_failure_time: Int64
    # Estado actual
    _state: CircuitState

    def init(fail_count: Int = 5, recovery_timeout_ns: Int = 3000000000) -> FailureThreshold
        var threshold = FailureThreshold()
        threshold.fail_count = fail_count
        threshold.recovery_timeout_ns = recovery_timeout_ns
        threshold._fail_counter = Atomic[Int](0)
        threshold._first_failure_time = 0
        threshold._state = CircuitState.Closed
        return threshold
    
    # Registra un fallo y verifica si debe abrirse el circuit breaker
    def record_failure(self) -> Bool
        var count = self._fail_counter.acquire() + 1
        self._fail_counter.release(count)
        
        if count >= self.fail_count {
            self._state = CircuitState.Open
            self._first_failure_time = Int64.now_ns()
            return True  # Circuit breaker abierto
        }
        return False
    
    # Registra un éxito y resetea el contador (o decrementa)
    def record_success(self) -> Bool
        var count = self._fail_counter.acquire() - 1
        self._fail_counter.release(max(count, 0))  # No permitir negativo
        
        if count < self.fail_count && self._state == CircuitState.Open {
            # Intentar transición a half-open después de timeout
            var elapsed = Int64.now_ns() - self._first_failure_time
            if elapsed >= self.recovery_timeout_ns {
                self._state = CircuitState.HalfOpen
                return True  # Transición a half-open
            }
        }
        return False
    
    # Verifica si se puede ejecutar una operación
    def can_execute(self) -> Bool
        return self._state != CircuitState.Open
    
    # Obtiene el estado actual
    def state(self) -> CircuitState
        return self._state
    
    # Forza el estado a closed (reinicio manual)
    def force_close(self) -> Bool
        self._state = CircuitState.Closed
        self._fail_counter = Atomic[Int](0)
        self._first_failure_time = 0
        return True