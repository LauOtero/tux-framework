#!/usr/bin/env python3
"""Compuerta de CI: prohíbe asignación dinámica en runtime (tux-framework).

Escanea `src/`, `plugins/` y `sdk/include/` buscando llamadas de asignación
dinámica de C (`malloc`, `calloc`, `realloc`, `free`, `aligned_alloc`,
`posix_memalign`) fuera de comentarios y literales de cadena.
"""

from __future__ import annotations

import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
SCAN_DIRS = ("src", "plugins", "sdk/include")
EXTENSIONS = {".c", ".h", ".mojo"}
FORBIDDEN = re.compile(
    r"\b(malloc|calloc|realloc|free|aligned_alloc|posix_memalign)\s*\("
)

BLOCK_COMMENT = re.compile(r"/\*.*?\*/", re.DOTALL)
LINE_COMMENT = re.compile(r"//[^\n]*")
STRING_LITERAL = re.compile(r'"(?:\\.|[^"\\])*"')
CHAR_LITERAL = re.compile(r"'(?:\\.|[^'\\])'")


def sanitize(text: str) -> str:
    text = BLOCK_COMMENT.sub(" ", text)
    text = LINE_COMMENT.sub(" ", text)
    text = STRING_LITERAL.sub('""', text)
    text = CHAR_LITERAL.sub("' '", text)
    return text


def main() -> int:
    violations: list[str] = []
    for directory in SCAN_DIRS:
        base = ROOT / directory
        if not base.exists():
            continue
        for path in sorted(base.rglob("*")):
            if path.suffix not in EXTENSIONS or not path.is_file():
                continue
            content = sanitize(path.read_text(encoding="utf-8", errors="replace"))
            for lineno, line in enumerate(content.splitlines(), start=1):
                match = FORBIDDEN.search(line)
                if match:
                    rel = path.relative_to(ROOT)
                    violations.append(f"{rel}:{lineno}: {match.group(0)}")

    if violations:
        print("FAIL: asignación dinámica prohibida en rutas de runtime:", file=sys.stderr)
        for item in violations:
            print(f"  - {item}", file=sys.stderr)
        return 1
    print("OK: sin asignación dinámica (malloc/free) en src/, plugins/ ni sdk/include/")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
