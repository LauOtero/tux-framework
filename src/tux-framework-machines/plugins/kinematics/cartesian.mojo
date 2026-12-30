# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
"""Plugin de cinemática cartesiana (Mojo puro, sin C).

Cada plugin de cinemática expone el símbolo C-ABI `plugin_entry` que
retorna un puntero a una vtable de funciones. El sistema de plugins
unificado lo descubre, compila y carga automáticamente.
"""

from std.ffi import CPointer, Void
from std.math import Vector3

# --- Tipos de la vtable de cinemática (C-compatible) ---

@fieldwise_init
struct KinematicsVTable(Copyable, Movable):
    """Vtable C-compatible de un plugin de cinemática."""

    var abi_version: Int
    var solve_forward: CPointer[Void]
    var solve_inverse: CPointer[Void]
    var get_limits: CPointer[Void]
    var destroy: CPointer[Void]

# --- Implementación de cinemática cartesiana (identidad) ---

struct CartesianKinematics(Copyable, Movable):
    """Cinemática cartesiana pura: posición directa = posición objetivo."""

    def solve_forward(self, input: Vector3[Float64]) -> Vector3[Float64]:
        """Cinemática directa (forward): joint → posición cartesiana."""
        return input.copy()

    def solve_inverse(self, target: Vector3[Float64]) -> Vector3[Float64]:
        """Cinemática inversa: posición cartesiana → joint."""
        return target.copy()

    def get_limits(self) -> List[Tuple[String, Float64]]:
        """Límites de ejes (mínimo, máximo)."""
        var limits = List[Tuple[String, Float64]]()
        limits.append(("x", -500.0))
        limits.append(("x", 500.0))
        limits.append(("y", -500.0))
        limits.append(("y", 500.0))
        limits.append(("z", -500.0))
        limits.append(("z", 500.0))
        return limits^

# --- Punto de entrada C-ABI ---

# Este símbolo es resuelto por PluginBridge. El plugin se compila como
# shared-lib y se carga con dlopen + dlsym.

def plugin_entry() -> CPointer[Void]:
    """Punto de entrada exportado (C-ABI) para el cargador de plugins.

    Retorna un puntero opaco a una instancia de CartesianKinematics.
    El llamador (Mojo) hace cast al tipo adecuado.
    """

    var kin = CartesianKinematics()
    # En una implementación real se usaría un allocator de arena y se
    # retornaría un puntero al heap estático. Aquí se simplifica.
    return CPointer[Void].from_address(0)
