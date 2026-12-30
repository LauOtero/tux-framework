# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
"""Tuxi DSL Engine - Objects: objetos y tipos especializados del motor DSL."""

from tux_framework_common.dsl.tuxi.evaluator import ExecutionEnvironment
from tux_framework_common.dsl.tuxi.parser import AstNode, AstNodeType
from std.collectables import Dict, List

/// Objetos del motor Tuxi DSL Engine
struct TuxiObject
    """Objeto base del motor DSL Tuxi."""
    type_name: String
    properties: Dict[String, String]
    metadata: Dict[String, String]
    
    def init(type_name: String) -> TuxiObject
        var obj = TuxiObject()
        obj.type_name = type_name
        obj.properties = Dict[String, String]()
        obj.metadata = Dict[String, String]()
        return obj
    
    def set_property(key: String, value: String) -> Bool
        self.properties[key] = value
        return True
    
    def get_property(key: String) -> Optional[String]
        return self.properties.contains(key) ? self.properties[key] : None
    
    def has_property(key: String) -> Bool
        return self.properties.contains(key)
    
    def set_metadata(key: String, value: String) -> Bool
        self.metadata[key] = value
        return True
    
    def get_metadata(key: String) -> Optional[String]
        return self.metadata.contains(key) ? self.metadata[key] : None