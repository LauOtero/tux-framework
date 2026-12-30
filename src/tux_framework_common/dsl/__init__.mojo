"""DSL Engine - reexport de módulos del motor Tuxi DSL.

Agrupa todos los módulos del motor DSL Tuxi (léxico, parser, evaluador, estado,
matemáticas y objetos) en una API pública re-exportada para consumo desde
tux-framework y tux-framework-gpu.
"""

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

