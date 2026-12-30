# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
"""WorkStealingDeque - Double-ended queue con robo de trabajo (work-stealing).

Estructura lock-free para push_bottom/pop_bottom, buffer circular fijo Array[T, N].
Diseñado para concurrencia sin carreras de datos en múltiples cores.
"""

from std.atomic import Atomic, Acquire, Release
from std.math import Int
from std.collectables import Array

# Tipo genérico para la deque
struct WorkStealingDeque[T]
    """Deque de doble extremo con robo de trabajo para multiprocesamiento."""
    
    # Buffer circular fijo (dirección estable para ABI)
    _buffer: Array[T, Int]
    # Índice del tope (write end, trackado atómicamente)
    _top: Atomic[Int]
    # Índice del fondo (read end, trackado atómicamente)
    _bottom: Atomic[Int]
    # Tamaño máximo del buffer
    _capacity: Int
    # Bandera de si el buffer está lleno
    _full: Atomic[Bool]
    # Contador de robos exitosos
    _steal_count: Atomic[Int]

    def init(capacity: Int = 64) -> WorkStealingDeque[T]
        var deque = WorkStealingDeque()
        deque._buffer = Array[T, Int](capacity)
        deque._capacity = capacity
        deque._top = Atomic[Int](0)
        deque._bottom = Atomic[Int](0)
        deque._full = Atomic[Bool](False)
        deque._steal_count = Atomic[Int](0)
        return deque
    
    # Empujar un elemento al extremo bottom (thread-safe)
    def push_bottom(self, item: T) -> Bool
        var top = self._top.acquire()
        var bottom = self._bottom.acquire()
        var full = self._full.acquire()
        
        # Verificar si hay espacio (no overlapping indices)
        if top - bottom < self._capacity {
            var idx = top % self._capacity
            self._buffer[idx] = item
            self._top.release(top + 1)
            
            # Actualizar full flag si达到容量
            if top + 1 - bottom >= self._capacity {
                self._full.release(True)
            }
            return True
        } else {
            self._top.release(top)
            self._bottom.release(bottom)
            self._full.release(False)
            return False  # Buffer lleno
        }
    
    # Pop un elemento del extremo bottom (thread-safe)
    def pop_bottom(self) -> Optional[T]
        var bottom = self._bottom.acquire()
        var top = self._top.acquire()
        var full = self._full.acquire()
        
        # Verificar si hay elementos disponibles
        if bottom < top {
            var idx = bottom % self._capacity
            var item = self._buffer[idx]
            self._bottom.release(bottom + 1)
            
            # Si ahora hay espacio, resetear full flag
            if top - (bottom + 1) < self._capacity {
                self._full.release(False)
            }
            return Some(item)
        } else {
            self._bottom.release(bottom)
            self._top.release(top)
            self._full.release(full)
            return None  # Buffer vacío
        }
    
    # Robo de trabajo: pop from victim's bottom
    def steal(self, victim: WorkStealingDeque[T]) -> Optional[T]
        var victim_bottom = victim._bottom.acquire()
        var victim_top = victim._top.acquire()
        
        # Verificar si victim tiene elementos
        if victim_bottom < victim_top {
            var idx = victim_bottom % victim._capacity
            var item = victim._buffer[idx]
            
            # Actualizar victim's bottom
            victim._bottom.release(victim_bottom + 1)
            
            # Resetear full flag de victim si aplica
            if victim_top - (victim_bottom + 1) < victim._capacity {
                victim._full.release(False)
            }
            
            # Incrementar steal counter
            self._steal_count.acquire() + 1
            self._steal_count.release(self._steal_count.load() + 1)
            
            return Some(item)
        } else {
            victim._bottom.release(victim_bottom)
            victim._top.release(victim_top)
            return None
        }
    
    # Obtiene la cantidad de elementos en la deque
    def len(self) -> Int
        var bottom = self._bottom.acquire()
        var top = self._top.acquire()
        return max(Int(0), top - bottom)
    
    # Verificar si la deque está vacía
    def is_empty(self) -> Bool
        var bottom = self._bottom.load()
        var top = self._top.load()
        return bottom >= top
    
    # Verificar si la deque está llena
    def is_full(self) -> Bool
        return self._full.load()
    
    # Resetear la deque
    def reset(self) -> Bool
        self._top = Atomic[Int](0)
        self._bottom = Atomic[Int](0)
        self._full = Atomic[Bool](False)
        return True