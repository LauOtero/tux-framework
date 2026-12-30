# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
"""Tuxi DSL Engine - API pública del motor DSL."""

from tux_framework_common.dsl.tuxi.lexer import Lexer, TuxiToken, TuxiTokenType
from tux_framework_common.dsl.tuxi.parser import Parser, AstNode, AstNodeType
from tux_framework_common.dsl.tuxi.evaluator import Evaluator, ExecutionEnvironment
from tux_framework_common.dsl.tuxi.state import DslState
from tux_framework_common.dsl.tuxi.config import TuxiConfig
from tux_framework_common.dsl.tuxi.errors import TuxiErrorType, TuxiError, TuxiException
from tux_framework_common.dsl.tuxi.math import tuxi_math
from tux_framework_common.dsl.tuxi.objects import TuxiObject

/// Motor DSL Tuxi Engine - API pública completa.
///
/// Motor de scripting DSL (Domain Specific Language) para TuxedoRT.
/// Proporciona análisis léxico, parsing, evaluación y ejecución de scripts
/// definidos en el dialecto Tuxi.
///
/// Estructura:
/// ```mojo
/// var source = "if (x > 0) { x = x - 1 }"
/// var lexer = Lexer(source)
/// var parser = Parser(source)
/// var ast = parser.parse()
/// var evaluator = Evaluator(ast)
/// var result = evaluator.evaluate()
/// ```
public API tuxi_dsl