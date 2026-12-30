# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
"""SystemMachine - Representación de máquina del sistema.

Tipos y utilidades para descripción de máquina (CNC, láser, plasma, 3D),
descubrimiento de cinemáticas y estado publicable.
"""

from std.math import Int, Float64
from std.collectables import Array, String

# Tipos de máquina soportados
enum class MachineType
    CNC       #< Máquina CNC convencional
    LASER     #< Máquina de corte por láser
    PLASMA    #< Máquina de corte por plasma
    THREE_D   #< Impresora 3D / fresadora 3D
    MILLING   #< Fresadora universal

# Estado de la máquina
struct MachineState
    """Estado actual de la máquina."""
    machine_type: MachineType
    position: Array[Float64, 3]  # X, Y, Z positions
    status: String = "IDLE"
    feed_rate: Float64 = 0.0
    spindle_speed: Float64 = 0.0
    error_code: Int = 0

# Descubrimiento de cinemáticas
struct KinematicsInfo
    """Información de cinemáticas de la máquina."""
    name: String
    joint_count: Int
    joint_names: Array[String, 6]  # Hasta 6 ejes
    transformation_matrix: Array[Array[Float64, 4], 4]  # Matriz 4x4

def init(name: String, joint_count: Int, joint_names: Array[String, 6]) -> KinematicsInfo
    var kin = KinematicsInfo()
    kin.name = name
    kin.joint_count = joint_count
    kin.joint_names = joint_names
    # Inicializar matriz de transformación identidad
    for i in range(0, 4) {
        for j in range(0, 4) {
            kin.transformation_matrix[i][j] = if i == j then 1.0 else 0.0
        }
    }
    return kin