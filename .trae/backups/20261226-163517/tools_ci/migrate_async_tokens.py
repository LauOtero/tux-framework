#!/usr/bin/env python3
"""Migra los tokens de corrutina de tux-framework entre sintaxis inestable y estable.

Mojo 1.3 expone las corrutinas con los identificadores inestables ``__async``
y ``__await``. Cuando Structured Async se estabilice, la migración se limita a
los archivos de la frontera de corrutinas (``exec/coro_ops.mojo`` y, si
expusiera código, ``exec/executor.mojo``): la API pública no cambia porque el
resto del framework consume ``HalExecutor``, ``Event``, ``Task``, ``Stream``,
``CommandGraph`` y las fachadas ``await_event``/``await_join``/``await_race``.

Uso:
    python3 tools/ci/migrate_async_tokens.py --to-stable
    python3 tools/ci/migrate_async_tokens.py --to-unstable
    python3 tools/ci/migrate_async_tokens.py --check --to-stable
    python3 tools/ci/migrate_async_tokens.py --check --to-unstable

La sustitución solo afecta a **código**: se omiten docstrings, cadenas y
comentarios, de modo que la prosa puede seguir describiendo ambos lenguajes.
"""

from __future__ import annotations

import argparse
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]

# Frontera de corrutinas del framework (rutas relativas a la raíz).
DEFAULT_TARGETS = (
    "src/tux_framework/exec/coro_ops.mojo",
    "src/tux_framework/exec/executor.mojo",
)

# Tokens de sintaxis de corrutinas sobre código limpio.
UNSTABLE_RE = re.compile(r"\b(__async|__await)\b")
STABLE_RE = re.compile(r"\b(?:async\s+def|await)\b")

# Transformaciones: actual -> nueva (sobre fragmentos de código).
TO_STABLE = {
    "re": re.compile(r"\b__async\b"),
    "replacement": "async",
}
TO_STABLE_AWAIT = {
    "re": re.compile(r"\b__await\b"),
    "replacement": "await",
}
TO_UNSTABLE_ASYNC = {
    "re": re.compile(r"\basync(?=\s+def\b)"),
    "replacement": "__async",
}
TO_UNSTABLE_AWAIT = {
    "re": re.compile(r"\bawait\b"),
    "replacement": "__await",
}

MAPPING = {
    "stable": (TO_STABLE, TO_STABLE_AWAIT),
    "unstable": (TO_UNSTABLE_ASYNC, TO_UNSTABLE_AWAIT),
}


def _replace_code(code: str, mode: str) -> str:
    for rule in MAPPING[mode]:
        pattern: re.Pattern[str] = rule["re"]
        replacement: str = rule["replacement"]
        code = pattern.sub(replacement, code)
    return code


def rewrite_text(text: str, mode: str) -> str:
    """Reescribe tokens de corrutina fuera de docstrings/cadenas/comentarios."""
    out: list[str] = []
    code: list[str] = []
    n = len(text)
    i = 0

    def flush() -> None:
        if code:
            out.append(_replace_code("".join(code), mode))
            code.clear()

    while i < n:
        triple = text.startswith('"""', i) or text.startswith("'''", i)
        if triple:
            flush()
            quote = text[i : i + 3]
            end = text.find(quote, i + 3)
            if end == -1:
                end = n - 3
            out.append(text[i : end + 3])
            i = end + 3
            continue
        ch = text[i]
        if ch == "#":
            flush()
            end = text.find("\n", i)
            if end == -1:
                end = n
            out.append(text[i:end])
            i = end
            continue
        if ch in ('"', "'"):
            flush()
            quote = ch
            j = i + 1
            while j < n:
                if text[j] == "\\":
                    j += 2
                    continue
                if text[j] == quote:
                    j += 1
                    break
                if text[j] == "\n":
                    break
                j += 1
            out.append(text[i:j])
            i = j
            continue
        code.append(ch)
        i += 1
    flush()
    return "".join(out)


def code_only_lines(text: str) -> list[tuple[int, str]]:
    """Devuelve (línea, código) con docstrings/cadenas/comentarios en blanco."""
    masked = text
    # Reutiliza el escáner de reescritura sin transformar tokens.
    out: list[str] = []
    code: list[str] = []
    n = len(masked)
    i = 0
    line = 1
    while i < n:
        triple = masked.startswith('"""', i) or masked.startswith("'''", i)
        if triple:
            quote = masked[i : i + 3]
            end = masked.find(quote, i + 3)
            if end == -1:
                end = n - 3
            segment = masked[i : end + 3]
            out.append("\n" * segment.count("\n"))
            line += segment.count("\n")
            i = end + 3
            continue
        ch = masked[i]
        if ch == "#":
            end = masked.find("\n", i)
            if end == -1:
                end = n
            out.append(" " * (end - i))
            i = end
            continue
        if ch in ('"', "'"):
            quote = ch
            j = i + 1
            while j < n:
                if masked[j] == "\\":
                    j += 2
                    continue
                if masked[j] == quote:
                    j += 1
                    break
                if masked[j] == "\n":
                    break
                j += 1
            segment = masked[i:j]
            out.append("".join("\n" if c == "\n" else " " for c in segment))
            i = j
            continue
        out.append(ch)
        i += 1
    clean = "".join(out)
    return list(enumerate(clean.splitlines(), start=1))


def classify(text: str) -> tuple[int, int]:
    """Cuenta ocurrencias de código inestable y estable en el texto."""
    unstable = 0
    stable = 0
    for _, line in code_only_lines(text):
        unstable += len(UNSTABLE_RE.findall(line))
        stable += len(STABLE_RE.findall(line))
    return unstable, stable


def parse_args(argv: list[str]) -> argparse.Namespace:
    parser = argparse.ArgumentParser(
        description="Migra tokens de corrutina (__async/__await <-> async/await)"
    )
    mode = parser.add_mutually_exclusive_group(required=True)
    mode.add_argument(
        "--to-stable",
        action="store_true",
        help="reemplaza __async/__await por async/await",
    )
    mode.add_argument(
        "--to-unstable",
        action="store_true",
        help="reemplaza async/await por __async/__await",
    )
    parser.add_argument(
        "--check",
        action="store_true",
        help="solo valida el estado; no modifica archivos",
    )
    parser.add_argument(
        "--dry-run", action="store_true", help="muestra cambios sin escribirlos"
    )
    parser.add_argument(
        "--root",
        type=Path,
        default=ROOT,
        help="raíz del proyecto (útil para pruebas aisladas)",
    )
    parser.add_argument(
        "files",
        nargs="*",
        help="rutas relativas a --root (por defecto DEFAULT_TARGETS)",
    )
    return parser.parse_args(argv)


def main(argv: list[str] | None = None) -> int:
    args = parse_args(argv if argv is not None else sys.argv[1:])
    target_mode = "stable" if args.to_stable else "unstable"
    files = tuple(args.files) if args.files else DEFAULT_TARGETS
    errors: list[str] = []
    changed: list[str] = []

    for rel in files:
        path = args.root / rel
        if not path.exists():
            errors.append(f"falta archivo objetivo: {rel}")
            continue
        original = path.read_text(encoding="utf-8")
        unstable, stable = classify(original)
        if unstable and stable:
            errors.append(
                f"{rel}: mezcla de sintaxis inestable ({unstable}) y estable "
                f"({stable}); resuelve con --to-stable o --to-unstable"
            )
            continue
        if args.check:
            if target_mode == "stable" and unstable:
                errors.append(
                    f"{rel}: aún contiene {unstable} token(s) inestables "
                    "(__async/__await)"
                )
            if target_mode == "unstable" and stable:
                errors.append(
                    f"{rel}: aún contiene {stable} token(s) estables "
                    "(async/await)"
                )
            continue

        rewritten = rewrite_text(original, target_mode)
        if rewritten != original:
            changed.append(rel)
            if not args.dry_run:
                path.write_text(rewritten, encoding="utf-8")
            new_unstable, new_stable = classify(rewritten)
            if new_unstable and new_stable:
                errors.append(
                    f"{rel}: la reescritura dejó sintaxis mezclada "
                    f"(inestable={new_unstable}, estable={new_stable})"
                )

    if errors:
        print("FAIL: migración de corrutinas:", file=sys.stderr)
        for err in errors:
            print(f"  - {err}", file=sys.stderr)
        return 1

    if args.check:
        estado = "estable (async/await)" if target_mode == "stable" else "inestable (__async/__await)"
        print(f"OK: {len(files)} archivo(s) ya en sintaxis {estado}")
    else:
        accion = "se modificarían" if args.dry_run else "modificados"
        lista = ", ".join(changed) if changed else "ninguno"
        print(f"OK: {len(changed)} archivo(s) {accion}: {lista}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
