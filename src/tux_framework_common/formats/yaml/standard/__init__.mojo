# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
"""StrictYAML estándar - API pública de parsing y emisión YAML."""

from tux_framework_common.formats.yaml.standard.parser import YamlScalar, YamlNodeType
from tux_framework_common.formats.yaml.standard.emitter import (
    YamlEmitStyle,
    YamlPair,
    emit_mapping,
    emit_sequence,
    emit_scalar,
)

# API pública de StrictYAML estándar.
#
# Parser/emitter YAML 1.2 estricto sin extensiones Tuxi.
# Zero-cost cuando no se usan extensiones Tuxi.
#
# Criterios de aceptación:
# - Parsea cualquier documento YAML 1.2 válido sin usar extensiones Tuxi
# - Cero asignación dinámica en el camino caliente (usar Array[T, N] fijos)
# - Errores tipados YamlError, nunca abort
public API yaml_standard