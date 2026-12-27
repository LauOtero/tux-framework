#!/usr/bin/env python3
"""Compuerta de documentación (doc-gate): rutas, manifiestos y módulos.

Verifica:
1. Existencia de los documentos técnicos obligatorios (framework, DB y guía
   operativa de DBBridge).
2. Que los `BUILD.toml` de los cuatro componentes existan, parseen como TOML,
   declaren `[component].name` y que los directorios de `[build].packages`
   existan bajo `include_root`.
3. Que los módulos de `tux_framework/threads` y `tux_framework_db` tengan
   docstring de módulo (triple comilla al inicio).
"""

from __future__ import annotations

import re
import sys
import tomllib
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]

REQUIRED_DOCS = (
    "docs/ESPECIFICACION-FRAMEWORK-TUX-HETEROGENEO.md",
    "docs/MANUAL-DESARROLLO-TUX-FRAMEWORK.md",
    "docs/MANUAL-FUNCIONALIDADES-TUX-FRAMEWORK.md",
    "docs/MODULARIZACION-TUX-FRAMEWORK.md",
    "docs/INFORME-TECNICO-IMPLEMENTACION-DBBRIDGE.md",
    "docs/TAREAS-IMPLEMENTACION-DBBRIDGE.md",
    "docs/guides/multiarch.md",
    "docs/guides/accelerators.md",
    "docs/guides/plugins.md",
    "docs/guides/crypto.md",
    "docs/guides/dbbridge.md",
    "docs/skills.md",
)

# Manifiestos de componentes verificados por doc-gate.
MANIFESTS = (
    "src/tux_framework/BUILD.toml",
    "src/tux_framework_common/BUILD.toml",
    "src/tux_framework_gpu/BUILD.toml",
    "src/tux_framework_db/BUILD.toml",
)


def check_docstring(path: Path) -> bool:
    text = path.read_text(encoding="utf-8", errors="replace").lstrip()
    return text.startswith('"""') or text.startswith("'''")


def main() -> int:
    errors: list[str] = []
    for rel in REQUIRED_DOCS:
        if not (ROOT / rel).is_file():
            errors.append(f"falta documento requerido: {rel}")

    for build_rel in MANIFESTS:
        build = ROOT / build_rel
        if not build.is_file():
            errors.append(f"falta manifiesto: {build_rel}")
            continue
        try:
            data = tomllib.loads(build.read_text(encoding="utf-8"))
        except tomllib.TOMLDecodeError as exc:
            errors.append(f"{build_rel}: TOML inválido: {exc}")
            continue
        if not data.get("component", {}).get("name"):
            errors.append(f"{build_rel}: falta [component].name")
        build_cfg = data.get("build", {})
        include_root = ROOT / str(build_cfg.get("include_root", ""))
        for pkg in build_cfg.get("packages", []):
            pkg_dir = include_root / pkg
            if not pkg_dir.is_dir():
                errors.append(
                    f"{build_rel}: paquete '{pkg}' sin directorio {pkg_dir.relative_to(ROOT)}"
                )

    for root in ("src/tux_framework/threads", "src/tux_framework_db"):
        base = ROOT / root
        if not base.is_dir():
            continue
        for path in sorted(base.rglob("*.mojo")):
            if not check_docstring(path):
                errors.append(f"{path.relative_to(ROOT)}: falta docstring de módulo")

    if errors:
        print("FAIL: doc-gate:", file=sys.stderr)
        for err in errors:
            print(f"  - {err}", file=sys.stderr)
        return 1
    print(
        f"OK: doc-gate ({len(REQUIRED_DOCS)} documentos, "
        f"{len(MANIFESTS)} manifiestos y docstrings de módulos DB/threads)"
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
