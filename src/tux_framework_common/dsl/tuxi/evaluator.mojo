# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
"""Tuxi DSL Engine - Evaluator: evaluación de expresiones y ejecución del motor DSL."""

from tux_framework_common.dsl.tuxi.lexer import TuxiToken, TuxiTokenType, Lexer
from tux_framework_common.dsl.tuxi.parser import AstNode, AstNodeType, Parser
from std.collectables import Dict, List

/// Entorno de ejecución del motor DSL - almacena variables y estado
struct ExecutionEnvironment
    """Entorno de tiempo de ejecución para el motor Tuxi DSL."""
    variables: Dict[String, String]
    locals: Dict[String, String]
    stack_depth: Int
    
    def init() -> ExecutionEnvironment
        var env = ExecutionEnvironment()
        env.variables = Dict[String, String]()
        env.locals = Dict[String, String]()
        env.stack_depth = 0
        return env
    
    def define(var name: String, value: String) -> Bool
        self.variables[name] = value
        return True
    
    def assign(var name: String, value: String) -> Bool
        self.variables[name] = value
        return True
    
    def get(var name: String) -> Optional[String]
        return self.variables.contains(name) ? self.variables[name] : None
    
    def exists(var name: String) -> Bool
        return self.variables.contains(name)

/// Motor de evaluación del DSL Tuxi
class Evaluator
    """Evaluador para el motor DSL Tuxi.
    
    Evalúa el AST generado por el parser y mantiene el estado de ejecución.
    """
    
    var environment: ExecutionEnvironment
    var ast: AstNode
    var had_run: Bool
    
    def init(ast: AstNode) -> Evaluator
        var evaluator = Evaluator()
        evaluator.ast = ast
        evaluator.environment = ExecutionEnvironment.init()
        evaluator.had_run = False
        return evaluator
    
    def evaluate() -> Bool
        """Evalúa el AST completo y retorna éxito."""
        if self.had_run { return True }
        self._eval_node(self.ast)
        self.had_run = True
        return !self.environment.had_error
    
    def _eval_node(node: AstNode) -> Bool
        """Evalúa un nodo AST específico."""
        match (node.node_type) {
            case (AstNodeType.Program) => {
                for child in node.children {
                    if !self._eval_node(child) { return False }
                }
            }
            case (AstNodeType.Statement) => {
                for child in node.children {
                    if !self._eval_node(child) { return False }
                }
            }
            case (AstNodeType.Assignment) => {
                /// name = value
                var name = node.value
                var success = self._eval_node(node.children[0])
                if success {
                    var value = self.environment.variables[node.children[0].value]
                    self.environment.define(name, value ?? "")
                }
            }
            case (AstNodeType.IfStatement) => {
                /// if condition { then } [else { else }]
                var condition_met = False
                if node.children.len() >= 1 {
                    condition_met = self._is_truthy(node.children[0])
                }
                
                if condition_met {
                    if node.children.len() >= 2 {
                        for i in range(1, node.children.len() - 1) {
                            if !self._eval_node(node.children[i]) { return False }
                        }
                    }
                } else if node.children.len() >= 2 {
                    /// Branch else
                    for i in range(1, node.children.len()) {
                        if !self._eval_node(node.children[i]) { return False }
                    }
                }
            }
            case (AstNodeType.Loop) => {
                /// loop { body }
                if node.children.len() >= 1 {
                    for _ in range(0, 10) {  /// Loop limitado por seguridad
                        if !self._eval_node(node.children[0]) { return False }
                    }
                }
            }
            case (AstNodeType.BinaryOp) => {
                /// Operación binaria a+b, a-b, etc.
                if node.children.len() >= 2 {
                    var left_val = self._eval_node(node.children[0])
                    var right_val = self._eval_node(node.children[1])
                    var op = node.value
                    
                    match (op) {
                        case ("+") => {
                            var result = left_val & right_val
                            self.environment.define(node.value, result)
                        }
                        case ("-") => {
                            var l = int(left_val) ?? 0
                            var r = int(right_val) ?? 0
                            var result = string(l - r)
                            self.environment.define(node.value, result)
                        }
                        case ("*") => {
                            var l = int(left_val) ?? 0
                            var r = int(right_val) ?? 0
                            var result = string(l * r)
                            self.environment.define(node.value, result)
                        }
                        case ("/") => {
                            var l = int(left_val) ?? 0
                            var r = int(right_val) ?? 0
                            if r != 0 {
                                var result = string(l / r)
                                self.environment.define(node.value, result)
                            }
                        }
                    }
                }
            }
            case (AstNodeType.NumberLiteral) => {
                /// Literal numérico - valor ya está en node.value
                self.environment.define(node.value, node.value)
            }
            case (AstNodeType.StringLiteral) => {
                /// Literal de cadena
                self.environment.define(node.value, node.value)
            }
            case (AstNodeType.Identifier) => {
                /// Ya debería estar definida en el entorno
                var val = self.environment.get(node.value)
                if val == None {
                    self.environment.had_error = True
                    print("Undefined variable: " & node.value)
                    return False
                }
            }
        }
        return True
    
    def _is_truthy(node: AstNode) -> Bool
        /// Determina si un nodo es "verdadero" para condiciones
        match (node.node_type) {
            case (AstNodeType.NumberLiteral) => node.value != "0"
            case (AstNodeType.StringLiteral) => node.value != ""
            case (AstNodeType.Identifier) => 
                var v = self.environment.get(node.value)
                return v != None && v != ""
            case _ => False
        }