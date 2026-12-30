# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
"""Tuxi DSL Engine - Lexer: análisis léxico del motor DSL."""

from std.collectables import String

/// Tokens del motor DSL Tuxi
enum class TuxiTokenType
    Keyword       ///< Palabras reservadas (if, else, loop, etc.)
    Identifier    ///< Identificadores de variables
    Number        ///< Números literales
    StringLiteral ///< Cadenas de texto
    Operator      ///< Operadores (+, -, *, /, =, etc.)
    Delimiter     ///< Delimitadores (paréntesis, corchetes, llaves)
    Comment       ///< Comentarios
    EndOfFile     ///< Fin de archivo

struct TuxiToken
    """Token individual del análisis léxico."""
    token_type: TuxiTokenType
    value: String
    line: Int
    column: Int

/// Analizador léxico del motor DSL Tuxi
class Lexer
    """Lexer para el motor DSL Tuxi.
    
    Convierte el código fuente Tuxi en una secuencia de tokens.
    """
    
    var source: String
    var pos: Int
    var line: Int
    var column: Int
    
    def init(source: String) -> Lexer
        var lexer = Lexer()
        lexer.source = source
        lexer.pos = 0
        lexer.line = 1
        lexer.column = 1
        return lexer
    
    def token() -> Optional[TuxiToken]
        /// Retorna el siguiente token o None en EOF
        switch (self.advance()) {
            case (None) => return None
            case (Some(token)) => return Some(token)
        }
    
    def advance() -> Optional[TuxiToken]
        /// Retorna el siguiente token y avanza la posición
        if self.pos >= len(self.source) {
            return None  /// EOF
        }
        
        var start_line = self.line
        var start_column = self.column
        
        /// Saltar espacios en blanco
        while self.pos < len(self.source) && self.source[self.pos] == ' ' {
            self.pos += 1
            self.column += 1
        }
        
        /// Saltar comentarios de línea
        if self.pos < len(self.source) && self.source[self.pos] == '#' {
            while self.pos < len(self.source) && self.source[self.pos] != '\n' {
                self.pos += 1
                self.column += 1
            }
            return self.token()  /// Recursivo para siguiente token
        }
        
        var char = self.source[self.pos]
        
        /// Números
        if char >= '0' && char <= '9' {
            return self._read_number()
        }
        
        /// Cadenas
        if char == '"' {
            return self._read_string()
        }
        
        /// Operadores y delimitadores
        switch (char) {
            case '+' => self.pos += 1; self.column += 1; return Some(TuxiToken(TuxiTokenType.Operator, "+", start_line, start_column))
            case '-' => self.pos += 1; self.column += 1; return Some(TuxiToken(TuxiTokenType.Operator, "-", start_line, start_column))
            case '*' => self.pos += 1; self.column += 1; return Some(TuxiToken(TuxiTokenType.Operator, "*", start_line, start_column))
            case '/' => self.pos += 1; self.column += 1; return Some(TuxiToken(TuxiTokenType.Operator, "/", start_line, start_column))
            case '=' => self.pos += 1; self.column += 1; return Some(TuxiToken(TuxiTokenType.Operator, "=", start_line, start_column))
            case '<' => self.pos += 1; self.column += 1; return Some(TuxiToken(TuxiTokenType.Operator, "<", start_line, start_column))
            case '>' => self.pos += 1; self.column += 1; return Some(TuxiToken(TuxiTokenType.Operator, ">", start_line, start_column))
            case '(' => self.pos += 1; self.column += 1; return Some(TuxiToken(TuxiTokenType.Delimiter, "(", start_line, start_column))
            case ')' => self.pos += 1; self.column += 1; return Some(TuxiToken(TuxiTokenType.Delimiter, ")", start_line, start_column))
            case '{' => self.pos += 1; self.column += 1; return Some(TuxiToken(TuxiTokenType.Delimiter, "{", start_line, start_column))
            case '}' => self.pos += 1; self.column += 1; return Some(TuxiToken(TuxiTokenType.Delimiter, "}", start_line, start_column))
            case '[' => self.pos += 1; self.column += 1; return Some(TuxiToken(TuxiTokenType.Delimiter, "[", start_line, start_column))
            case ']' => self.pos += 1; self.column += 1; return Some(TuxiToken(TuxiTokenType.Delimiter, "]", start_line, start_column))
            case '\n' => self.pos += 1; self.line += 1; self.column = 1; return self.token()
            case _ => 
                self.pos += 1
                self.column += 1
                return Some(TuxiToken(TuxiTokenType.Identifier, String(char), start_line, start_column))
        }
    
    def _read_number() -> Optional[TuxiToken]
        var start = self.pos
        var has_dot = False
        
        while self.pos < len(self.source) {
            char = self.source[self.pos]
            if char >= '0' && char <= '9' {
                self.pos += 1
                self.column += 1
            } else if char == '.' && !has_dot {
                has_dot = True
                self.pos += 1
                self.column += 1
            } else {
                break
            }
        }
        
        var num_str = self.source[start:self.pos]
        return Some(TuxiToken(TuxiTokenType.Number, num_str, start_line, start_column))
    
    def _read_string() -> Optional[TuxiToken]
        self.pos += 1  /// Skip opening quote
        self.column += 1
        var result = ""
        
        while self.pos < len(self.source) {
            char = self.source[self.pos]
            if char == '"' {
                self.pos += 1
                self.column += 1
                return Some(TuxiToken(TuxiTokenType.StringLiteral, result, start_line, start_column))
            } else if char == '\\' {
                self.pos += 1
                self.column += 1
                if self.pos < len(self.source) {
                    var escape_char = self.source[self.pos]
                    result &= switch (escape_char) {
                        'n' -> "\n"
                        't' -> "\t"
                        '\\' -> "\\"
                        '"' -> "\""
                        _ -> String(escape_char)
                    }
                }
            } else {
                result &= char
                self.pos += 1
                self.column += 1
            }
        }
        /// Error: string no cerrado
        return None