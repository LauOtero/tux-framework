#!/usr/bin/env python3
"""Ejecuta los benchmarks de tux_framework_db y resume la salida."""

from __future__ import annotations

import shutil
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
BENCHMARKS = ("tests/benchmark/bench_db.mojo", "tests/benchmark/bench_db_simd.mojo")


def mojo_cmd() -> list[str]:
    if shutil.which("mojo"):
        return ["mojo"]
    return ["pixi", "run", "mojo"]


def main() -> int:
    cmd = mojo_cmd()
    failures = 0
    ran = 0
    for bench in BENCHMARKS:
        path = ROOT / bench
        if not path.exists():
            print(f"[pendiente] {bench} no existe todavía")
            continue
        ran += 1
        print(f"=== {bench} ===")
        proc = subprocess.run(
            [
                *cmd,
                "run",
                "-O3",
                "-I",
                "src/tux_framework_common",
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
        print(f"FALLO: {failures} benchmark(s) DB con error", file=sys.stderr)
        return 1
    if ran == 0:
        print("FAIL: no hay benchmarks DB implementados", file=sys.stderr)
        return 1
    print(f"OK: {ran} benchmark(s) DB completados")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
