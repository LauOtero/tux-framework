# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
"""StrictJSON estándar - API pública de parsing y emisión JSON."""

from tux_framework_common.formats.json.standard.parser import JsonScalar, JsonNodeType
from tux_framework_common.formats.json.standard.emitter import (
    JsonEmitStyle,
    emit_json,
)

# API pública de StrictJSON estándar.
#
# Parser/emitter JSON 1.1 estricto sin extensiones Tuxi.
# Zero-cost cuando no se usan extensiones Tuxi.
public API json_standard