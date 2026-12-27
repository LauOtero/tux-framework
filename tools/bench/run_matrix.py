#!/usr/bin/env python3
"""Ejecuta la matriz de benchmarks Mojo de tux-framework y resume la salida."""

from __future__ import annotations

import shutil
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]

BENCHMARKS = (
    "tests/benchmark/bench_dispatch.mojo",
    "tests/benchmark/bench_simd.mojo",
    "tests/benchmark/bench_offload.mojo",
    "tests/benchmark/bench_crc.mojo",
    "tests/benchmark/bench_crypto.mojo",
)


def mojo_cmd() -> list[str]:
    if shutil.which("mojo"):
        return ["mojo"]
    return ["pixi", "run", "mojo"]


def main() -> int:
    cmd = mojo_cmd()
    failures = 0
    for bench in BENCHMARKS:
        path = ROOT / bench
        if not path.exists():
            print(f"[skip] {bench} no existe")
            continue
        print(f"=== {bench} ===")
        proc = subprocess.run(
            [
                *cmd,
                "run",
                "-O3",
                "-I",
                "src/tux_framework_common",
                "-I",
                "src/tux_framework_gpu",
                "-I",
                "src",
                "-I",
                ".",
                bench,
            ],
            cwd=ROOT,
            capture_output=True,
            text=True,
        )
        if proc.stdout.strip():
            print(proc.stdout.strip())
        if proc.returncode != 0:
            failures += 1
            print(proc.stderr.strip(), file=sys.stderr)

    if failures:
        print(f"FALLO: {failures} benchmark(s) con error", file=sys.stderr)
        return 1
    print("OK: matriz de benchmarks completada")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
