# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
"""Tuxi DSL Engine - State: estado de máquina del motor DSL."""

from tux_framework_common.dsl.tuxi.evaluator import ExecutionEnvironment, Evaluator
from tux_framework_common.dsl.tuxi.parser import AstNode, AstNodeType
from std.collectables import Dict, List

/// Estado de máquina del motor Tuxi DSL
struct DslState
    """Estado persistente del motor DSL Tuxi."""
    env: ExecutionEnvironment
    ast: AstNode
    variables: Dict[String, String]
    call_stack: List[String]
    error_message: String
    execution_count: Int
    max_executions: Int
    
    def init(ast: AstNode) -> DslState
        var state = DslState()
        state.ast = ast
        state.env = ExecutionEnvironment.init()
        state.variables = Dict[String, String]()
        state.call_stack = List[String]()
        state.error_message = ""
        state.execution_count = 0
        state.max_executions = 100  /// Límite de seguridad por defecto
        return state
    
    def run(max_iterations: Int = -1) -> Bool
        """Ejecuta el DSL con límite de iteraciones."""
        if max_iterations > 0 {
            self.max_executions = max_iterations
        }
        
        if self.execution_count >= self.max_executions {
            print("Maximum execution count reached: " & string(self.max_executions))
            return True
        }
        
        self.execution_count += 1
        result = self._execute_ast(self.ast)
        return result
    
    def _execute_ast(node: AstNode) -> Bool
        """Ejecuta un nodo AST específico."""
        result = True
        
        match (node.node_type) {
            case (AstNodeType.Program) => {
                for child in node.children {
                    if !result { break }
                    result = self._execute_ast(child)
                }
            }
            case (AstNodeType.Assignment) => {
                var name = node.value
                var value_str = ""
                
                if node.children.len() >= 1 {
                    result = self._execute_ast(node.children[0])
                    if result {
                        value_str = self.environment.variables[node.children[0].value] ?? ""
                        state.variables[name] = value_str
                    }
                }
            }
            case (AstNodeType.IfStatement) => {
                var condition_met = self._is_truthy(node.children[0]) if node.children.len() >= 1 else False
                
                if condition_met {
                    if node.children.len() >= 2 {
                        result = self._execute_ast(node.children[1])  /// then branch
                    }
                } else if node.children.len() >= 3 {
                    /// else branch
                    if node.children.len() >= 3 {
                        result = self._execute_ast(node.children[2])
                    }
                }
            }
            case (AstNodeType.Loop) => {
                if node.children.len() >= 1 {
                    /// Loop con límite de seguridad
                    var iterations = min(node.children.len(), self.max_executions - self.execution_count)
                    for _ in range(0, iterations) {
                        if !self._execute_ast(node.children[0]) { result = False; break }
                    }
                }
            }
            case (AstNodeType.BinaryOp) => {
                if node.children.len() >= 2 {
                    var left_val = self._safe_get_var(node.children[0])
                    var right_val = self._safe_get_var(node.children[1])
                    var op = node.value
                    
                    var l = int(left_val) ?? 0
                    var r = int(right_val) ?? 0
                    
                    var res = switch (op) {
                        "+" => l + r
                        "-" => l - r
                        "*" => l * r
                        "/" => if r != 0 then l / r else 0
                        else => 0
                    }
                    
                    self.environment.define(node.value, string(res))
                    state.variables[node.value] = string(res)
                }
            }
            case (AstNodeType.Identifier) => {
                var val = self.environment.variables[node.value]
                if val == None {
                    self.environment.error_message = "Undefined variable: " & node.value
                    result = False
                }
            }
        }
        return result
    
    def _safe_get_var(node: AstNode) -> String
        """Obtiene el valor de una variable de forma segura."""
        val = self.environment.variables[node.value]
        return val ?? "0"
    
    def _is_truthy(node: AstNode) -> Bool
        var v = self.environment.variables[node.value] if node.value != "" else None
        return v != None && v != ""
    
    def get_variable(name: String) -> Optional[String]
        return self.variables[name]
    
    def set_variable(name: String, value: String) -> Bool
        self.variables[name] = value
        return True