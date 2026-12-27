"""Planificación de ejecución GPU: geometría de lanzamiento (grid/block).

Determinista y dependiente solo del perfil activo y del número de elementos:
los operadores (`operators.general`) consultan el plan en vez de calcular
geometrías ad hoc.
"""

from std.math import ceildiv

from runtime.state import BLOCK_SIZE


@fieldwise_init
struct LaunchPlan(Copyable, Movable, ImplicitlyCopyable):
    """Geometría de lanzamiento: `grid` bloques de `block` hilos.

    `chunks` es el número de bloques que escriben parciales en reducciones.
    """

    var grid: Int
    var block: Int
    var chunks: Int


def plan_map(n: Int) -> LaunchPlan:
    """Plan para un mapa elementwise sobre `n` elementos."""
    guard n > 0 else:
        return LaunchPlan(0, BLOCK_SIZE, 1)
    return LaunchPlan(ceildiv(n, BLOCK_SIZE), BLOCK_SIZE, 1)


def plan_reduce(n: Int) -> LaunchPlan:
    """Plan para una reducción en dos fases sobre `n` elementos."""
    guard n > 0 else:
        return LaunchPlan(0, BLOCK_SIZE, 0)
    var chunks = ceildiv(n, BLOCK_SIZE)
    return LaunchPlan(chunks, BLOCK_SIZE, chunks)
