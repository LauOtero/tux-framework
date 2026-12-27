"""Módulo de harnais de benchmarks autoalojado para Mojo 1.3.

Proporciona estructuras y utilidades para cronometrar closures,
muestreo por iteración o batched, informe JSON/CSV y verificación
de estabilidad de la máquina durante las corridas.

Este módulo es runtime-agnóstico y solo depende de stdlib de Mojo.
Se ubica en `src/tux_framework_common/bench/` y puede ser importado
como `tux_framework_common.bench`.

Ejemplo de uso:
    from tux_framework_common.bench import Benchmark, BenchResult, Metric

    var b = Benchmark(1_000_000)
    b.throughput(Metric.elements(), 1_000_000)
"""
from bench import (
    Metric,
    Host,
    Benchmark,
    BenchResult,
    Stability,
    _timer_resolution_ns,
    _load_average,
    _proc_load_average,
    _json_report,
    _csv_report,
    _table,
    _stability_report,
    _json_string_array,
    _csv_header,
    _csv_row,
    _format_ns,
    _round,
    _scaled_rate,
    _pad,
    _sampling_cell,
    _dashes,
)