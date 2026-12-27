#!/usr/bin/env python3
"""Compuerta de CI: compilación selectiva (solo se emite lo usado) con -O3.

Mojo 1.3 elabora en modo programa completo: al compilar un consumidor, solo
las funciones alcanzables desde `main` se traducen a IR y código máquina,
aunque el paquete raíz re-exporte módulos que el consumidor no referencia, y
las tablas `comptime` de módulos no usados no se materializan. Esta compuerta
fija ese contrato:

1. Compila `examples/map_cpu.mojo` con `mojo build --emit llvm -O3`.
2. Exige que estén los símbolos de los subsistemas realmente usados
   (`discover`, `diagnose`, `scale_f32`, `reduce_f32`).
3. Prohíbe que aparezcan símbolos de subsistemas no referenciados por la
   sonda (cripto, CRC, IPC, wire, planificador asíncrono, GPU nativa, política
   de tiempo real, FEC, plugins, UDS).
"""

from __future__ import annotations

import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]

PROBE = "examples/map_cpu.mojo"
INCLUDE_ARGS = ("-I", "src/tux_framework_common", "-I", "src", "-I", ".")

# Símbolos que deben aparecer en el IR (subsistemas usados por la sonda).
USED_SYMBOLS = {
    "hal.discover": "discover",
    "hal.diagnose": "diagnose",
    "hal.scale_f32": "scale_f32",
    "hal.reduce_f32": "reduce_f32",
}

# Símbolos que no deben aparecer (subsistemas no referenciados por la sonda).
FORBIDDEN_SYMBOLS = {
    "crypto": ("aes_", "ghash", "sha256", "CtrDrbg"),
    "crc": ("crc_compute", "crc32c", "crc_find"),
    "ipc": ("ShmChannel", "shm_header"),
    "wire": ("pdu_codec",),
    "exec": ("HalExecutor",),
    "gpu_nativa": ("probe_native_gpu",),
    "rt_policy": ("plan_cores",),
    "fec": ("rs_encode", "gf8_mul"),
    "plugins": ("load_manifest",),
    "uds": ("uds",),
    "db": ("dbbridge", "tux_framework_db", "sqlite3_"),
    "threads": ("parallel_for", "WorkerPool", "ThreadHandle"),
}


def mojo_cmd() -> list[str]:
    if shutil.which("mojo"):
        return ["mojo"]
    return ["pixi", "run", "mojo"]


def main() -> int:
    probe = ROOT / PROBE
    if not probe.exists():
        print(f"FAIL: falta la sonda de compilación {PROBE}", file=sys.stderr)
        return 1

    with tempfile.TemporaryDirectory(prefix="tux-framework-selective-") as tmp:
        ir_path = Path(tmp) / "probe.ll"
        cmd = [
            *mojo_cmd(),
            "build",
            "-O3",
            "--emit",
            "llvm",
            *INCLUDE_ARGS,
            "-o",
            str(ir_path),
            PROBE,
        ]
        proc = subprocess.run(cmd, cwd=ROOT, capture_output=True, text=True)
        if proc.returncode != 0 or not ir_path.exists():
            print(
                f"FAIL: no se pudo compilar {PROBE} con -O3 --emit llvm",
                file=sys.stderr,
            )
            if proc.stderr.strip():
                print(proc.stderr.strip(), file=sys.stderr)
            return 1
        ir = ir_path.read_text(encoding="utf-8")

    errors: list[str] = []
    for label, symbol in USED_SYMBOLS.items():
        if symbol not in ir:
            errors.append(
                f"símbolo usado ausente en el IR: {label} ('{symbol}')"
            )
    for label, symbols in FORBIDDEN_SYMBOLS.items():
        for symbol in symbols:
            if symbol in ir:
                errors.append(
                    f"código no referenciado emitido en el IR: {label} ('{symbol}')"
                )

    if errors:
        print("FAIL: compilación selectiva rota:", file=sys.stderr)
        for err in errors:
            print(f"  - {err}", file=sys.stderr)
        return 1

    print(
        f"OK: compilación selectiva verificada con -O3 "
        f"({len(USED_SYMBOLS)} símbolos usados presentes, "
        f"{len(FORBIDDEN_SYMBOLS)} subsistemas no usados ausentes)"
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
