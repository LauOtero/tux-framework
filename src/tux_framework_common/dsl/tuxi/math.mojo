# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
"""Tuxi DSL Engine - Math: operaciones matemáticas del motor DSL."""

from tux_framework_common.dsl.tuxi.evaluator import ExecutionEnvironment
from std.math import Int, Float

/// Operaciones matemáticas del motor Tuxi DSL
module tuxi_math
    """Operaciones matemáticas para el motor DSL Tuxi."""
    
    def add(a: Int, b: Int) -> Int
        return a + b
    
    def sub(a: Int, b: Int) -> Int
        return a - b
    
    def mul(a: Int, b: Int) -> Int
        return a * b
    
    def div(a: Int, b: Int) -> Optional[Int]
        if b != 0 {
            return Some(a / b)
        }
        return None
    
    def mod(a: Int, b: Int) -> Int
        return a % b
    
    def pow(base: Int, exp: Int) -> Int
        return base ^ exp
    
    def abs(val: Int) -> Int
        return if val < 0 then -val else val
    
    def min(a: Int, b: Int) -> Int
        return if a < b then a else b
    
    def max(a: Int, b: Int) -> Int
        return if a > b then a else b