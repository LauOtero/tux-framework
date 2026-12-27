#!/usr/bin/env python3
"""Compuerta de CI: coherencia de versiones ABI entre núcleo, SDK y plugins."""

from __future__ import annotations

import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]

REQUIRED_PLUGIN_FILES = ("plugin.toml", "targets.mojo", "hooks.mojo")


def parse_core_abi() -> int:
    text = (ROOT / "src/tux_framework/plugin/driver_abi.mojo").read_text(encoding="utf-8")
    match = re.search(r"tux_framework_ABI_VERSION\s*=\s*(\d+)", text)
    if not match:
        raise ValueError("No se encontró tux_framework_ABI_VERSION en driver_abi.mojo")
    return int(match.group(1))


def parse_header_abi() -> int:
    header = ROOT / "sdk/include/tux_framework/tux_framework_abi.h"
    text = header.read_text(encoding="utf-8")
    match = re.search(r"#define\s+tux_framework_ABI_VERSION\s+(\d+)u?", text)
    if not match:
        raise ValueError("No se encontró tux_framework_ABI_VERSION en tux_framework_abi.h")
    return int(match.group(1))


def parse_manifest_abi(manifest: Path) -> int:
    text = manifest.read_text(encoding="utf-8")
    match = re.search(r"^abi_version\s*=\s*(\d+)\s*$", text, re.MULTILINE)
    if not match:
        raise ValueError(f"{manifest.relative_to(ROOT)}: falta abi_version")
    return int(match.group(1))


def main() -> int:
    errors: list[str] = []

    try:
        core = parse_core_abi()
        header = parse_header_abi()
    except Exception as exc:  # noqa: BLE001
        print(f"FAIL: {exc}", file=sys.stderr)
        return 1

    if core != header:
        errors.append(
            f"ABI núcleo ({core}) != ABI cabecera SDK ({header})"
        )

    plugins_dir = ROOT / "plugins"
    if not plugins_dir.exists():
        errors.append("No existe la carpeta plugins/")
    else:
        for plugin in sorted(p for p in plugins_dir.iterdir() if p.is_dir()):
            for required in REQUIRED_PLUGIN_FILES:
                candidate = plugin / required
                if not candidate.exists():
                    errors.append(f"{plugin.name}: falta {required}")
            manifest = plugin / "plugin.toml"
            if manifest.exists():
                try:
                    abi = parse_manifest_abi(manifest)
                except ValueError as exc:
                    errors.append(str(exc))
                    continue
                if abi != core:
                    errors.append(
                        f"{plugin.name}: abi_version={abi} != núcleo {core}"
                    )

    if errors:
        print("FAIL: versiones ABI inconsistentes:", file=sys.stderr)
        for err in errors:
            print(f"  - {err}", file=sys.stderr)
        return 1

    print(f"OK: ABI {core} coherente entre núcleo, SDK y plugins")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
