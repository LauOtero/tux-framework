# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
"""StrictINI estándar - API pública de parsing y emisión INI."""

from tux_framework_common.formats.ini.standard.parser import IniSectionData, IniPair
from tux_framework_common.formats.ini.standard.emitter import (
    IniEmitStyle,
    emit_section,
)

# API pública de StrictINI estándar.
#
# Parser/emitter INI 1.0 estricto sin extensiones Tuxi.
# Zero-cost cuando no se usan extensiones Tuxi.
public API ini_standard