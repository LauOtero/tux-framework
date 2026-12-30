# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
"""Tuxi DSL Engine - Parser: análisis sintáctico del motor DSL."""

from tux_framework_common.dsl.tuxi.lexer import TuxiToken, TuxiTokenType, Lexer
from std.collectables import List, Optional

/// Nodo del árbol sintáctico abstracto (AST)
enum class AstNodeType
    Program       ///< Programa completo
    Statement     ///< Declaración/statement
    Assignment    ///< Asignación de variable
    IfStatement   ///< Estructura condicional
    Loop          ///< Bucle/loop
    FunctionCall  ///< Llamada a función
    BinaryOp      ///< Operación binaria
    Identifier    ///< Referencia a identificador
    NumberLiteral ///< Literal numérico
    StringLiteral ///< Literal de cadena

struct AstNode
    """Nodo del árbol sintáctico abstracto."""
    node_type: AstNodeType
    value: String = ""
    line: Int = 1
    column: Int = 1
    children: List[AstNode] = List[AstNode]()

/// Parser sintáctico del motor DSL Tuxi
class Parser
    """Parser para el motor DSL Tuxi.
    
    Convierte tokens en un árbol sintáctico abstracto (AST).
    """
    
    var lexer: Lexer
    var current_token: Optional[TuxiToken]
    var had_error: Bool
    
    def init(source: String) -> Parser
        var parser = Parser()
        parser.lexer = Lexer.init(source)
        parser.current_token = parser.lexer.token()
        parser.had_error = False
        return parser
    
    def parse() -> Optional[AstNode]
        /// Retorna el nodo raíz del AST o None si hay error
        var program = AstNode(AstNodeType.Program)
        self._block(program)
        return Some(program) if !self.had_error else None
    
    def _expression() -> AstNode
        /// Parsea una expresión simple (para compatibilidad)
        var left = self._term()
        
        while self.current_token != None {
            match (self.current_token.token_type) {
                case (TuxiTokenType.Operator) => 
                    var operator = self.current_token.value
                    self._consume()
                    var right = self._term()
                    var bin_op = AstNode(AstNodeType.BinaryOp)
                    bin_op.value = operator
                    bin_op.children = [left, right]
                    left = bin_op
                case _ => break
            }
        }
        return left
    
    def _term() -> AstNode
        var node = self._factor()
        
        while self.current_token != None {
            match (self.current_token.token_type) {
                case (TuxiTokenType.Delimiter) => 
                    var delim = self.current_token.value
                    if delim == "(" {
                        self._consume()
                        var inner = self._expression()
                        self._expect(TuxiTokenType.Delimiter, ")")
                        var call = AstNode(AstNodeType.FunctionCall)
                        call.value = inner.value
                        call.children = [node]
                        node = call
                    } else {
                        self._error("Expected ')'")
                    }
                case _ => break
            }
        }
        return node
    
    def _factor() -> AstNode
        if self.current_token == None {
            self._error("Unexpected end of input")
            return AstNode(AstNodeType.Identifier, "error")
        }
        
        match (self.current_token.token_type) {
            case (TuxiTokenType.Number) => {
                var num_str = self.current_token.value
                self._consume()
                var node = AstNode(AstNodeType.NumberLiteral)
                node.value = num_str
                return node
            }
            case (TuxiTokenType.StringLiteral) => {
                var str_val = self.current_token.value
                self._consume()
                var node = AstNode(AstNodeType.StringLiteral)
                node.value = str_val
                return node
            }
            case (TuxiTokenType.Identifier) => {
                var ident = self.current_token.value
                self._consume()
                var node = AstNode(AstNodeType.Identifier)
                node.value = ident
                return node
            }
            case _ => {
                self._error("Expected number, string, or identifier")
                return AstNode(AstNodeType.Identifier, "error")
            }
        }
    
    def _block(out_node: AstNode)
        /// Parsea un bloque de statements hasta EOF o '}'
        while self.current_token != None {
            match (self.current_token.token_type) {
                case (TuxiTokenType.Keyword) => 
                    var keyword = self.current_token.value
                    if keyword == "if" {
                        self._consume()
                        var condition = self._expression()
                        self._expect(TuxiTokenType.Delimiter, ")")
                        var then_branch = AstNode(AstNodeType.Statement)
                        self._block(then_branch)
                        var else_branch: Optional[AstNode] = None
                        if self.current_token != None && self.current_token.token_type == TuxiTokenType.Keyword && self.current_token.value == "else" {
                            self._consume()
                            else_branch = AstNode(AstNodeType.Statement)
                            self._block(else_branch)
                        }
                        var if_stmt = AstNode(AstNodeType.IfStatement)
                        if_stmt.children = [condition, then_branch, else_branch]
                        out_node.children.append(if_stmt)
                    elif keyword == "loop" {
                        self._consume()
                        var body = AstNode(AstNodeType.Statement)
                        self._block(body)
                        var loop_node = AstNode(AstNodeType.Loop)
                        loop_node.children = [body]
                        out_node.children.append(loop_node)
                    }
                case (TuxiTokenType.Identifier) => {
                    var ident = self.current_token.value
                    self._consume()
                    var assign = AstNode(AstNodeType.Assignment)
                    assign.value = ident
                    var expr = self._expression()
                    assign.children = [expr]
                    out_node.children.append(assign)
                case _ => break
            }
            if self.had_error { break }
        }
    
    def _consume()
        var tok = self.current_token
        self.current_token = self.lexer.token()
    
    def _expect(expected_type: TuxiTokenType, expected_value: String = "") -> Bool
        if self.current_token == None {
            self._error("Expected " & expected_value)
            return False
        }
        if self.current_token.token_type != expected_type {
            self._error("Expected " & expected_value & ", got " & self.current_token.token_type)
            return False
        }
        if !expected_value.is_empty() && self.current_token.value != expected_value {
            self._error("Expected " & expected_value & ", got " & self.current_token.value)
            return False
        }
        self._consume()
        return True
    
    def _error(msg: String)
        self.had_error = True
        print("Parser error at line " & self.current_token.line & ": " & msg)