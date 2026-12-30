# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
"""Tuxi DSL Engine - Errors: manejo de errores y excepciones del motor DSL."""

from tux_framework_common.contracts.errors import HalError
from std.math import Int

/// Errores del motor Tuxi DSL Engine
enum class TuxiErrorType
    LexerError       ///< Errores en el análisis léxico
    ParserError      ///< Errores en el análisis sintáctico
    EvaluationError  ///< Errores en la evaluación/ejecución
    RuntimeError     ///< Errores en tiempo de ejecución
    SyntaxError      ///< Errores de sintaxis
    UndefinedVariable ///< Variable no definida
    TypeMismatch     ///< Desajuste de tipos
    MaxExecutionsExceeded ///< Límite de ejecuciones excedido
    ParseError       ///< Error genérico de parsing
    InvalidSyntax    ///< Sintaxis inválida

struct TuxiError
    """Estructura de error del motor DSL."""
    error_type: TuxiErrorType
    message: String
    line: Int
    column: Int
    recoverable: Bool = True

/// Excepción personalizada para errores del motor DSL
class TuxiException
    """Excepción lanzada cuando ocurre un error en el motor DSL."""
    var error: TuxiError
    
    def init(error_type: TuxiErrorType, message: String, line: Int, column: Int) -> TuxiException
        var exc = TuxiException()
        exc.error = TuxiError(
            error_type=error_type,
            message=message,
            line=line,
            column=column,
            recoverable=True
        )
        return exc
    
    def what() -> String
        return "TuxiDSL Error [line " & string(self.error.line) & ", col " & string(self.error.column) & "]: " & self.error.message
    
    def error_type_name() -> String
        return switch (self.error.error_type) {
            TuxiErrorType.LexerError -> "LexerError"
            TuxiErrorType.ParserError -> "ParserError"
            TuxiErrorType.EvaluationError -> "EvaluationError"
            TuxiErrorType.RuntimeError -> "RuntimeError"
            TuxiErrorType.SyntaxError -> "SyntaxError"
            TuxiErrorType.UndefinedVariable -> "UndefinedVariable"
            TuxiErrorType.TypeMismatch -> "TypeMismatch"
            TuxiErrorType.MaxExecutionsExceeded -> "MaxExecutionsExceeded"
            TuxiErrorType.ParseError -> "ParseError"
            TuxiErrorType.InvalidSyntax -> "InvalidSyntax"
        }