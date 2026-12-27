"""Capa común (sin FFI ni drivers) del framework DBBridge.

Re-exporta tipos algebraicos, parámetros, resultados, dialecto y configuración
para consumo desde la fachada y los adaptadores.
"""

from .config import EngineConfig
from .dialect import (
    quote_identifier,
    redact_dsn,
    redact_secrets,
    translate_placeholders,
    validate_sql,
)
from .metrics import DbMetrics
from .options import QueryOptions, RetryPolicy
from .runtime_profile import DbRtProfile
from .params import Params
from .result import (
    Result,
    ResultIterator,
    Row,
    empty_result,
    make_result,
)
from .types import (
    Backend,
    DbError,
    DbErrorKind,
    IsolationLevel,
    Value,
)
