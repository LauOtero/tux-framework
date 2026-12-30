# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
"""Tuxi DSL Engine - Config: configuración y flags del motor DSL."""

from tux_framework_common.dsl.tuxi.lexer import Lexer
from tux_framework_common.dsl.tuxi.parser import Parser, AstNode, AstNodeType
from tux_framework_common.dsl.tuxi.evaluator import Evaluator, ExecutionEnvironment
from std.collectables import List

/// Configuración del motor Tuxi DSL Engine
struct TuxiConfig
    """Configuración del motor DSL Tuxi."""
    enable_debug: Bool
    enable_tracing: Bool
    max_execution_time_ns: Int
    max_recursion_depth: Int
    strict_mode: Bool
    
    def init() -> TuxiConfig
        var config = TuxiConfig()
        config.enable_debug = False
        config.enable_tracing = False
        config.max_execution_time_ns = 1000000  /// 1ms por defecto
        config.max_recursion_depth = 50
        config.strict_mode = True
        return config
    
    def from_lexer(lexer: Lexer) -> TuxiConfig
        var config = TuxiConfig.init()
        /// Analizardirectivas de configuración desde el lexer
        while lexer.current_token != None {
            match (lexer.current_token.token_type) {
                case (TuxiTokenType.Identifier) => 
                    var key = lexer.current_token.value
                    lexer._consume()
                    if lexer.current_token != None && lexer.current_token.token_type == TuxiTokenType.Operator && lexer.current_token.value == "=" {
                        lexer._consume()
                        if lexer.current_token != None {
                            var val = lexer.current_token.value
                            lexer._consume()
                            /// Aplicar configuración según clave
                            match (key) {
                                case ("debug") => config.enable_debug = val == "true"
                                case ("tracing") => config.enable_tracing = val == "true"
                                case ("strict") => config.strict_mode = val == "true"
                                case _ => ;;  /// Ignorar desconocido
                            }
                        }
                    }
                default => break
            }
        }
        return config