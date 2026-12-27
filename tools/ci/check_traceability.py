#!/usr/bin/env python3
"""Compuerta de CI: trazabilidad de estructura, imports, modularidad y sintaxis.

Verifica:
1. Que las rutas núcleo y artefactos declarados existan (3 componentes).
2. Que todos los imports de los paquetes tux_framework resuelvan a archivos reales en
   alguna de las raíces de inclusión (`src`, `src/tux_framework_common`,
   `src/tux_framework_gpu`).
3. Aislamiento modular (sin acoplamientos circulares ni dependencias prohibidas):
   - `tux_framework` y `tux_framework_common` no importan `max.*`.
   - `tux_framework_common` y `tux_framework_gpu` no importan `tux_framework`.
4. Que no reaparezca sintaxis obsoleta de Mojo (`fn `, `UnsafePointer`,
   `@always_inline`, `@noinline`, `@parameter`, `__del__`, `InlineArray`).
5. Confinamiento y preparación de corrutinas (Structured Async):
   - los tokens inestables (`__async`, `__await`, `Coroutine`) y los futuros
     tokens estables (`async def`, `await`) solo pueden existir en CÓDIGO
     dentro de `src/tux_framework/exec/coro_ops.mojo` (frontera única) y
     `src/tux_framework/exec/executor.mojo` (solo consumo/documentación);
   - todo token de `coro_ops.mojo` debe estar en o tras la marca
     `[FRONTERA DE MIGRACIÓN]` y no se puede mezclar sintaxis inestable con
     estable; `executor.mojo` no puede declarar tokens de corrutina en código;
   - `tools/ci/migrate_async_tokens.py` realiza la sustitución mecánica entre
     ambas sintaxis sin tocar docstrings/comentarios.
"""

from __future__ import annotations

import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]

REQUIRED_PATHS = (
    "pixi.toml",
    "README.md",
    "LICENSE",
    "docs/MANUAL-DESARROLLO-TUX-FRAMEWORK.md",
    "src/tux_framework/BUILD.toml",
    "src/tux_framework/__init__.mojo",
    "src/tux_framework/core/runtime.mojo",
    "src/tux_framework/sys/cpuid.mojo",
    "src/tux_framework/sys/devicetree.mojo",
    "src/tux_framework/sys/fs.mojo",
    "src/tux_framework/sys/hwcaps.mojo",
    "src/tux_framework/sys/topology.mojo",
    "src/tux_framework/memory/zerocopy.mojo",
    "src/tux_framework/memory/pool.mojo",
    "src/tux_framework/exec/stream.mojo",
    "src/tux_framework/exec/event.mojo",
    "src/tux_framework/exec/task.mojo",
    "src/tux_framework/exec/graph.mojo",
    "src/tux_framework/dispatch/registry.mojo",
    "src/tux_framework/dispatch/specialization.mojo",
    "src/tux_framework/dispatch/table.mojo",
    "src/tux_framework/dispatch/cost.mojo",
    "src/tux_framework/dispatch/fusion.mojo",
    "src/tux_framework/plugin/loader.mojo",
    "src/tux_framework/plugin/hooks.mojo",
    "src/tux_framework/plugin/driver_abi.mojo",
    "src/tux_framework/backend/cpu_simd.mojo",
    "src/tux_framework/backend/plugin_bridge.mojo",
    "src/tux_framework/api/hal.mojo",
    "src/tux_framework/gpu/hw.mojo",
    "src/tux_framework/gpu/init.mojo",
    "src/tux_framework/gpu/kernels.mojo",
    "src/tux_framework/gpu/driver.mojo",
    "src/tux_framework/ipc/shm_channel.mojo",
    "src/tux_framework/ipc/uds_client.mojo",
    "src/tux_framework/ipc/corert.mojo",
    "src/tux_framework/wire/pdu_codec.mojo",
    "src/tux_framework/rt/fastclock.mojo",
    "src/tux_framework/rt/sched.mojo",
    "src/tux_framework/rt/policy.mojo",
    "src/tux_framework/rt/corert.mojo",
    "src/tux_framework/crc/params.mojo",
    "src/tux_framework/crc/engine.mojo",
    "src/tux_framework/crc/software.mojo",
    "src/tux_framework/crc/hw.mojo",
    "src/tux_framework/crc/clmul.mojo",
    "src/tux_framework/crc/catalog.mojo",
    "src/tux_framework/crypto/params.mojo",
    "src/tux_framework/crypto/aes_soft.mojo",
    "src/tux_framework/crypto/aes_hw.mojo",
    "src/tux_framework/crypto/ghash.mojo",
    "src/tux_framework/crypto/sha.mojo",
    "src/tux_framework/crypto/drbg.mojo",
    "src/tux_framework/crypto/engine.mojo",
    "src/tux_framework_common/BUILD.toml",
    "src/tux_framework_common/contracts/errors.mojo",
    "src/tux_framework_common/contracts/domain.mojo",
    "src/tux_framework_common/contracts/capabilities.mojo",
    "src/tux_framework_common/contracts/tensor.mojo",
    "src/tux_framework_common/contracts/config.mojo",
    "src/tux_framework_common/contracts/placement.mojo",
    "src/tux_framework_common/contracts/logging.mojo",
    "src/tux_framework_common/contracts/gpu_iface.mojo",
    "src/tux_framework_common/memory/buffer.mojo",
    "src/tux_framework_common/memory/arena.mojo",
    "src/tux_framework/exec/queue.mojo",
    "src/tux_framework/exec/reactor.mojo",
    "src/tux_framework/exec/executor.mojo",
    "src/tux_framework/exec/coro_ops.mojo",
    "src/tux_framework/sys/dynlib.mojo",
    "src/tux_framework/threads/__init__.mojo",
    "src/tux_framework/threads/ffi.mojo",
    "src/tux_framework/threads/atomic.mojo",
    "src/tux_framework/threads/thread.mojo",
    "src/tux_framework/threads/mutex.mojo",
    "src/tux_framework/threads/parallel.mojo",
    "src/tux_framework/threads/pool.mojo",
    "tests/unit/test_threads.mojo",
    "src/tux_framework_db/BUILD.toml",
    "src/tux_framework_db/__init__.mojo",
    "src/tux_framework_db/dbbridge/__init__.mojo",
    "src/tux_framework_db/dbbridge/connection.mojo",
    "src/tux_framework_db/dbbridge/ffi/detection.mojo",
    "src/tux_framework_db/dbbridge/core/bytes.mojo",
    "src/tux_framework_db/dbbridge/core/metrics.mojo",
    "src/tux_framework_db/dbbridge/core/options.mojo",
    "src/tux_framework_db/dbbridge/core/runtime_profile.mojo",
    "src/tux_framework_db/dbbridge/pool/pool.mojo",
    "src/tux_framework_db/sqlite/__init__.mojo",
    "src/tux_framework_db/sqlite/core/ffi.mojo",
    "src/tux_framework_db/postgres/__init__.mojo",
    "src/tux_framework_db/postgres/core/_ffi.mojo",
    "src/tux_framework_db/postgres/pool/pool.mojo",
    "src/tux_framework_db/mariadb/__init__.mojo",
    "src/tux_framework_db/mariadb/core/_ffi.mojo",
    "tests/unit/test_dbbridge_core.mojo",
    "tests/unit/test_dbbridge_detection.mojo",
    "tests/unit/test_dbbridge_fuzz.mojo",
    "tests/unit/test_dbbridge_memory.mojo",
    "tests/unit/test_dbbridge_simd.mojo",
    "tests/unit/test_dbbridge_rt.mojo",
    "tests/unit/test_dbbridge_resilience.mojo",
    "tests/integration/test_dbbridge_sqlite.mojo",
    "tests/integration/test_dbbridge_mariadb.mojo",
    "tests/integration/test_dbbridge_postgres.mojo",
    "tests/integration/test_dbbridge_metrics.mojo",
    "tests/integration/test_dbbridge_pool.mojo",
    "tests/constant_time/test_db_jitter.mojo",
    "tests/arch/test_db_abi_layouts.mojo",
    "tests/stress/test_dbbridge_stress.mojo",
    "tests/benchmark/bench_db.mojo",
    "tests/benchmark/bench_db_simd.mojo",
    "scripts/run-tests-db.sh",
    "scripts/run-stress.sh",
    "tools/bench/run_db_matrix.py",
    "tools/ci/check_docs.py",
    "docs/implementation/INFORME-TECNICO-IMPLEMENTACION-DBBRIDGE.md",
    "docs/implementation/TAREAS-IMPLEMENTACION-DBBRIDGE.md",
    "docs/guides/dbbridge.md",
    "src/tux_framework_common/integrity/fec/gf256.mojo",
    "src/tux_framework_common/integrity/fec/reed_solomon.mojo",
    "src/tux_framework_common/integrity/fec/__init__.mojo",
    "src/tux_framework_gpu/BUILD.toml",
    "src/tux_framework_gpu/runtime/state.mojo",
    "src/tux_framework_gpu/runtime/session.mojo",
    "src/tux_framework_gpu/runtime/calibrate.mojo",
    "src/tux_framework_gpu/kernels/generic.mojo",
    "src/tux_framework_gpu/kernels/arch/__init__.mojo",
    "src/tux_framework_gpu/kernels/arch/nvidia.mojo",
    "src/tux_framework_gpu/kernels/arch/amd.mojo",
    "src/tux_framework_gpu/kernels/arch/apple.mojo",
    "src/tux_framework_gpu/operators/general.mojo",
    "src/tux_framework_gpu/operators/plan.mojo",
    "src/tux_framework_gpu/operators/buffer.mojo",
    "src/tux_framework_gpu/inference/engine.mojo",
    "src/tux_framework_gpu/facade/api.mojo",
    "src/tux_framework_gpu/facade/__init__.mojo",
    "scripts/run-tests.sh",
    "scripts/run-modes.sh",
    "tests/modes/test_mojo_only.mojo",
    "tests/modes/test_max_only.mojo",
    "tests/modes/test_combined.mojo",
    "tests/performance/test_modular_overhead.mojo",
    "tests/unit/test_common.mojo",
    "tests/unit/test_wire_codec.mojo",
    "tests/unit/test_ipc_shm.mojo",
    "tests/unit/test_rt_clock.mojo",
    "tests/unit/test_rt_policy.mojo",
    "tests/unit/test_corert.mojo",
    "tests/unit/test_executor.mojo",
    "tests/constant_time/test_executor_jitter.mojo",
    "tests/benchmark/bench_async.mojo",
    "tests/unit/test_gpu_native.mojo",
    "tests/integration/test_tuxhal_gpu_standalone.mojo",
    "tools/ci/migrate_async_tokens.py",
    "tools/crcgen/crc_catalog.csv",
    "tools/crcgen/generate_mojo_crc.py",
    "tests/kat/test_crc_catalog_kat.mojo",
    "tests/unit/test_crc_engine.mojo",
    "tests/constant_time/test_crc_engine_ct.mojo",
    "tests/benchmark/bench_crc.mojo",
    "tests/kat/test_aes_kat.mojo",
    "tests/kat/test_sha_kat.mojo",
    "tests/kat/test_drbg_kat.mojo",
    "tests/unit/test_crypto_engine.mojo",
    "tests/unit/test_hwcaps.mojo",
    "tests/unit/test_csprng_stats.mojo",
    "tests/constant_time/test_crypto_ct.mojo",
    "tests/integration/test_crypto_api.mojo",
    "tests/integration/test_crypto_ext_api.mojo",
    "tests/benchmark/bench_crypto.mojo",
    "tests/fixtures/cpuinfo_x86_sse42.txt",
    "tests/fixtures/cpuinfo_x86_aes.txt",
    "tests/fixtures/cpuinfo_riscv_zkne.txt",
    "tests/fixtures/plugin_missing_lib.toml",
    "tests/fixtures/plugin_bad_symbol.toml",
    "tests/fixtures/plugin_no_entry.toml",
    "tests/fixtures/model_add_cpu.mef",
    "tests/fixtures/model_add_gpu.mef",
    "tests/fixtures/model_fp8_ident.mef",
    "tests/unit/test_phase1_control.mojo",
    "tests/integration/test_phase3_gpu.mojo",
    "tests/integration/test_phase3_engine.mojo",
    "tests/integration/test_zerocopy.mojo",
    "tests/integration/test_command_graph.mojo",
    "tests/arch/test_topology.mojo",
    "tests/integration/test_fusion_pool.mojo",
    "tests/integration/test_telemetry.mojo",
    "tests/benchmark/bench_gpu_persistent.mojo",
    "docs/MANUAL-FUNCIONALIDADES-TUX-FRAMEWORK.md",
    "docs/CRYPTO-PERFORMANCE-REPORT.md",
    "docs/guides/crypto.md",
    "plugins/example/plugin.toml",
    "plugins/example/targets.mojo",
    "plugins/example/hooks.mojo",
    "plugins/example/csrc/driver_shim.c",
    "sdk/include/tux_framework/tux_framework_abi.h",
    "sdk/package.json",
    "sdk/README.md",
    "docs/diagrams/layers.mmd",
    "docs/diagrams/components.mmd",
    "docs/diagrams/dispatch.mmd",
    "docs/diagrams/lifecycle.mmd",
    "docs/diagrams/e2e.mmd",
    "docs/diagrams/crypto.mmd",
    "docs/guides/multiarch.md",
    "docs/guides/accelerators.md",
    "docs/guides/plugins.md",
    "scripts/build-release.sh",
    "scripts/package-sdk.sh",
)

# Raíces de inclusión del framework (cada una aporta sus paquetes).
MODULE_ROOTS = (
    ROOT / "src",
    ROOT / "src" / "tux_framework_common",
    ROOT / "src" / "tux_framework_gpu",
    ROOT,
)

# Paquetes importables propios (coincide con las raíces anteriores).
PACKAGE_PREFIXES = (
    "tux_framework_db",
    "tux_framework",
    "plugins",
    "contracts",
    "memory",
    "integrity",
    "runtime",
    "kernels",
    "operators",
    "inference",
    "facade",
)

IMPORT_RE = re.compile(
    r"^\s*(?:from|import)\s+((?:" + "|".join(PACKAGE_PREFIXES) + r")(?:\.\w+)*)"
)

LEGACY_PATTERNS = (
    re.compile(r"^\s*def\s+\w+\s*\([^)]*\)\s*->"),
    re.compile(r"\bfn\s+\w+\s*\("),
    re.compile(r"\bUnsafePointer\b"),
    re.compile(r"@always_inline"),
    re.compile(r"@noinline"),
    re.compile(r"@parameter\b"),
    re.compile(r"__del__"),
    re.compile(r"\bInlineArray\b"),
)
# El patrón 0 (def ->) es válido en Mojo; solo se sancionan los obsoletos reales.
LEGACY_FORBIDDEN = LEGACY_PATTERNS[1:]

# Aislamiento modular: dependencias prohibidas por dirección.
FORBIDDEN_DEPENDENCIES = (
    ("src/tux_framework", re.compile(r"^\s*(?:from|import)\s+max(?:\.|\s)"), "max.*"),
    ("src/tux_framework_common", re.compile(r"^\s*(?:from|import)\s+max(?:\.|\s)"), "max.*"),
    ("src/tux_framework_common", re.compile(r"^\s*(?:from|import)\s+tux_framework(?:\.|\s)"), "tux_framework"),
    ("src/tux_framework_gpu", re.compile(r"^\s*(?:from|import)\s+tux_framework(?:\.|\s)"), "tux_framework"),
    ("src/tux_framework_db", re.compile(r"^\s*(?:from|import)\s+max(?:\.|\s)"), "max.*"),
    ("src/tux_framework_db", re.compile(r"^\s*(?:from|import)\s+tux_framework_gpu(?:\.|\s)"), "tux_framework_gpu"),
    ("src/tux_framework_db", re.compile(r"^\s*(?:from|import)\s+threads(?:\.|\s)"), "threads (usar tux_framework.threads)"),
)

SCAN_ROOTS = (
    "src/tux_framework",
    "src/tux_framework_common",
    "src/tux_framework_gpu",
    "src/tux_framework_db",
    "examples",
    "tests",
    "plugins",
)

# Confinamiento y frontera de las primitivas de corrutinas (Mojo 1.3 y futuro).
COROUTINE_UNSTABLE = re.compile(r"\b(__async|__await)\b")
COROUTINE_STABLE = re.compile(r"\basync\s+def\b|\bawait\b")
COROUTINE_TOKENS = re.compile(
    r"\b(__async|__await|Coroutine)\b|\basync\s+def\b|\bawait\b"
)
COROUTINE_ALLOWED = {
    "src/tux_framework/exec/executor.mojo",
    "src/tux_framework/exec/coro_ops.mojo",
}
ASYNC_BOUNDARY_FILE = "src/tux_framework/exec/coro_ops.mojo"
ASYNC_EXECUTOR_FILE = "src/tux_framework/exec/executor.mojo"
ASYNC_BOUNDARY_MARKER = "[FRONTERA DE MIGRACIÓN]"


def code_only_lines(text: str) -> list[tuple[int, str]]:
    """Devuelve (línea, código) con docstrings, cadenas y comentarios vaciados."""
    out: list[str] = []
    n = len(text)
    i = 0
    while i < n:
        if text.startswith('"""', i) or text.startswith("'''", i):
            quote = text[i : i + 3]
            end = text.find(quote, i + 3)
            if end == -1:
                end = n - 3
            segment = text[i : end + 3]
            out.append("\n" * segment.count("\n"))
            i = end + 3
            continue
        ch = text[i]
        if ch == "#":
            end = text.find("\n", i)
            if end == -1:
                end = n
            out.append(" " * (end - i))
            i = end
            continue
        if ch in ('"', "'"):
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
            segment = text[i:j]
            out.append("".join("\n" if c == "\n" else " " for c in segment))
            i = j
            continue
        out.append(ch)
        i += 1
    return list(enumerate("".join(out).splitlines(), start=1))


def module_exists(module: str) -> bool:
    rel = module.replace(".", "/")
    for base in MODULE_ROOTS:
        if (base / f"{rel}.mojo").exists():
            return True
        if (base / rel / "__init__.mojo").exists():
            return True
        directory = base / rel
        if directory.is_dir() and any(directory.glob("*.mojo")):
            return True
    return False


def check_imports(errors: list[str]) -> None:
    for base in SCAN_ROOTS:
        root = ROOT / base
        if not root.exists():
            continue
        for path in sorted(root.rglob("*.mojo")):
            for lineno, line in enumerate(
                path.read_text(encoding="utf-8").splitlines(), start=1
            ):
                match = IMPORT_RE.match(line)
                if match and not module_exists(match.group(1)):
                    errors.append(
                        f"{path.relative_to(ROOT)}:{lineno}: import no resuelve {match.group(1)}"
                    )


def check_legacy(errors: list[str]) -> None:
    for base in SCAN_ROOTS:
        root = ROOT / base
        if not root.exists():
            continue
        for path in sorted(root.rglob("*.mojo")):
            text = path.read_text(encoding="utf-8")
            for lineno, line in enumerate(text.splitlines(), start=1):
                for pattern in LEGACY_FORBIDDEN:
                    if pattern.search(line):
                        errors.append(
                            f"{path.relative_to(ROOT)}:{lineno}: sintaxis obsoleta {pattern.pattern}"
                        )


def check_coroutine_confinement(errors: list[str]) -> None:
    for base in SCAN_ROOTS:
        root = ROOT / base
        if not root.exists():
            continue
        for path in sorted(root.rglob("*.mojo")):
            rel = path.relative_to(ROOT).as_posix()
            for lineno, line in code_only_lines(
                path.read_text(encoding="utf-8")
            ):
                if COROUTINE_TOKENS.search(line) and rel not in COROUTINE_ALLOWED:
                    errors.append(
                        f"{rel}:{lineno}: token de corrutina prohibido fuera de "
                        "src/tux_framework/exec/{executor,coro_ops}.mojo "
                        "(confina la migración a Structured Async)"
                    )


def check_async_boundary(errors: list[str]) -> None:
    """Valida la frontera única y la ausencia de sintaxis mixta."""
    boundary_path = ROOT / ASYNC_BOUNDARY_FILE
    if boundary_path.exists():
        text = boundary_path.read_text(encoding="utf-8")
        marker_line = 0
        for lineno, line in enumerate(text.splitlines(), start=1):
            if ASYNC_BOUNDARY_MARKER in line:
                marker_line = lineno
                break
        if marker_line == 0:
            errors.append(
                f"{ASYNC_BOUNDARY_FILE}: falta la marca "
                f"'{ASYNC_BOUNDARY_MARKER}' que delimita el bloque migrable"
            )
        unstable = 0
        stable = 0
        total = 0
        for lineno, code in code_only_lines(text):
            u = len(COROUTINE_UNSTABLE.findall(code))
            st = len(COROUTINE_STABLE.findall(code))
            unstable += u
            stable += st
            total += u + st
            if marker_line and (u or st) and lineno < marker_line:
                errors.append(
                    f"{ASYNC_BOUNDARY_FILE}:{lineno}: token de corrutina fuera "
                    f"del bloque posterior a '{ASYNC_BOUNDARY_MARKER}'"
                )
        if total == 0:
            errors.append(
                f"{ASYNC_BOUNDARY_FILE}: no se encontraron tokens de corrutina "
                "en la frontera declarada"
            )
        if unstable and stable:
            errors.append(
                f"{ASYNC_BOUNDARY_FILE}: mezcla de sintaxis inestable "
                f"(__async/__await={unstable}) y estable (async/await={stable}); "
                "use tools/ci/migrate_async_tokens.py"
            )

    executor_path = ROOT / ASYNC_EXECUTOR_FILE
    if executor_path.exists():
        for lineno, code in code_only_lines(
            executor_path.read_text(encoding="utf-8")
        ):
            if COROUTINE_TOKENS.search(code):
                errors.append(
                    f"{ASYNC_EXECUTOR_FILE}:{lineno}: executor.mojo debe consumir "
                    "la API de corrutinas sin declarar tokens de sintaxis "
                    "(solo coro_ops.mojo)"
                )


def check_modular(errors: list[str]) -> None:
    for base, pattern, forbidden in FORBIDDEN_DEPENDENCIES:
        root = ROOT / base
        if not root.exists():
            continue
        for path in sorted(root.rglob("*.mojo")):
            for lineno, line in enumerate(
                path.read_text(encoding="utf-8").splitlines(), start=1
            ):
                if pattern.match(line):
                    errors.append(
                        f"{path.relative_to(ROOT)}:{lineno}: dependencia prohibida "
                        f"'{forbidden}' en {base}"
                    )


def main() -> int:
    errors: list[str] = []

    for rel in REQUIRED_PATHS:
        if not (ROOT / rel).exists():
            errors.append(f"falta ruta requerida: {rel}")

    check_imports(errors)
    check_legacy(errors)
    check_modular(errors)
    check_coroutine_confinement(errors)
    check_async_boundary(errors)

    if errors:
        print("FAIL: trazabilidad rota:", file=sys.stderr)
        for err in errors:
            print(f"  - {err}", file=sys.stderr)
        return 1

    print(
        f"OK: {len(REQUIRED_PATHS)} rutas verificadas, imports, "
        "modularidad, sintaxis Mojo 1.3 y frontera de corrutinas preparada "
        "para Structured Async"
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
