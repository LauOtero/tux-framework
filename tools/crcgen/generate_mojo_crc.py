#!/usr/bin/env python3
"""Genera el catálogo Mojo de CRC y su suite KAT desde `crc_catalog.csv`.

Uso:
    python3 tools/crcgen/generate_mojo_crc.py

Salidas:
    src/tux_framework/crc/catalog.mojo
    tests/kat/test_crc_catalog_kat.mojo

El CSV contiene las variables del catálogo CRC RevEng:
    name,width,poly,init,refin,refout,xorout,check

Cada fila se valida contra el vector estándar "123456789" antes de emitir el
código; el script aborta si algún parámetro no reproduce su `check`.
"""

from __future__ import annotations

import csv
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
CSV_PATH = ROOT / "tools" / "crcgen" / "crc_catalog.csv"
CATALOG_PATH = ROOT / "src" / "tux_framework" / "crc" / "catalog.mojo"
TEST_PATH = ROOT / "tests" / "kat" / "test_crc_catalog_kat.mojo"

KAT_INPUT = b"123456789"

# Alias habituales que no son el nombre canónico del catálogo CRC RevEng.
ALIASES = {
    "CRC-32": "CRC-32/ISO-HDLC",
    "CRC-32C": "CRC-32/ISCSI",
    "CRC-32C/iSCSI": "CRC-32/ISCSI",
    "CRC-16/CCITT-FALSE": "CRC-16/IBM-3740",
    "CRC-16/Modbus": "CRC-16/MODBUS",
}


def reflect_bits(value: int, width: int) -> int:
    result = 0
    for i in range(width):
        if (value >> i) & 1:
            result |= 1 << (width - 1 - i)
    return result


def crc_bitwise(entry: dict[str, object], data: bytes) -> int:
    width = int(entry["width"])
    poly = int(entry["poly"], 0)
    init = int(entry["init"], 0)
    refin = bool(entry["refin"])
    refout = bool(entry["refout"])
    xorout = int(entry["xorout"], 0)
    mask = (1 << width) - 1 if width < 64 else 0xFFFFFFFFFFFFFFFF

    reg = init & mask
    for byte in data:
        if refin:
            byte = int(f"{byte:08b}"[::-1], 2)
        for bit in range(7, -1, -1):
            ibit = (byte >> bit) & 1
            top = (reg >> (width - 1)) & 1
            reg = (reg << 1) & mask
            if top ^ ibit:
                reg ^= poly
    if refout:
        reg = reflect_bits(reg, width)
    return (reg ^ xorout) & mask


def clmul_constants(poly: int, width: int) -> tuple[int, ...]:
    """Constantes de folding CLMUL para F^1..F^4 (x^(128k) y x^(128k+64) mod P)."""
    mask = (1 << width) - 1 if width < 64 else 0xFFFFFFFFFFFFFFFF

    def mul_x(v: int) -> int:
        top = (v >> (width - 1)) & 1
        return ((v << 1) & mask) ^ (poly if top else 0)

    out: list[int] = []
    v = 1
    # Genera x^64, x^128, ..., x^512, x^576 de forma secuencial.
    for step in range(1, 10):
        for _ in range(64):
            v = mul_x(v)
        if step >= 2:
            out.append(v)
    return tuple(out)


def fold_constants(poly: int, width: int) -> tuple[int, int]:
    """Constantes de folding CLMUL [x^128 mod P, x^192 mod P] en dominio W."""
    c = clmul_constants(poly, width)
    return c[0], c[1]


def k64_constant(poly: int, width: int) -> int:
    """Constante de plegado K64 = x^64 mod P para reducción rápida."""
    mask = (1 << width) - 1 if width < 64 else 0xFFFFFFFFFFFFFFFF
    v = 1
    for _ in range(64):
        top = (v >> (width - 1)) & 1
        v = ((v << 1) & mask) ^ (poly if top else 0)
    return v


def winit_shifted(init: int, poly: int, width: int) -> int:
    """Estado inicial en el dominio desplazado W0 = init * x^-w mod P."""
    mask = (1 << width) - 1 if width < 64 else 0xFFFFFFFFFFFFFFFF
    w = init & mask
    highbit = 1 << (width - 1)
    for _ in range(width):
        odd = w & 1
        w = ((w ^ (poly if odd else 0)) >> 1) | (highbit if odd else 0)
    return w


def safe_case_name(name: str, index: int) -> str:
    slug = re.sub(r"[^0-9a-zA-Z]+", "_", name).strip("_").lower()
    if not slug or not slug[0].isalpha():
        slug = f"crc_{index}_{slug}".strip("_")
    if not re.fullmatch(r"[a-z_][a-z0-9_]*", slug):
        raise ValueError(f"identificador inválido para {name!r}: {slug!r}")
    return slug


def load_entries() -> list[dict[str, object]]:
    if not CSV_PATH.is_file():
        raise FileNotFoundError(f"no existe {CSV_PATH}")
    entries: list[dict[str, object]] = []
    with CSV_PATH.open(encoding="utf-8", newline="") as handle:
        for row in csv.DictReader(handle):
            width = int(row["width"])
            if width < 1 or width > 64:
                raise ValueError(f"{row['name']}: ancho fuera de 1..64 ({width})")
            entry: dict[str, object] = {
                "name": row["name"].strip(),
                "width": width,
                "poly": row["poly"].strip(),
                "init": row["init"].strip(),
                "refin": row["refin"].strip().lower() == "true",
                "refout": row["refout"].strip().lower() == "true",
                "xorout": row["xorout"].strip(),
                "check": row["check"].strip(),
            }
            got = crc_bitwise(entry, KAT_INPUT)
            expected = int(entry["check"], 0)
            if got != expected:
                raise ValueError(
                    f"{entry['name']}: KAT inválido (calculado 0x{got:X}, CSV 0x{expected:X})"
                )
            entries.append(entry)
    if not entries:
        raise ValueError("catálogo vacío")
    names = [str(e["name"]) for e in entries]
    if len(names) != len(set(names)):
        raise ValueError("nombres duplicados en el catálogo")
    cases = [safe_case_name(str(e["name"]), i) for i, e in enumerate(entries)]
    if len(cases) != len(set(cases)):
        raise ValueError("identificadores de caso duplicados")
    return entries


def emit_catalog(entries: list[dict[str, object]]) -> str:
    name_to_case = {
        str(e["name"]): safe_case_name(str(e["name"]), i)
        for i, e in enumerate(entries)
    }
    for alias, target in ALIASES.items():
        if target not in name_to_case:
            raise ValueError(f"alias {alias!r} apunta a nombre inexistente {target!r}")

    lines: list[str] = []
    lines.append(
        '"""Catálogo generado de variantes CRC estándar (catálogo CRC RevEng).'
    )
    lines.append("")
    lines.append(
        "Fuente: tools/crcgen/crc_catalog.csv (CRC RevEng, actualizado 2024-12-11)."
    )
    lines.append(
        "Cubre los 112 algoritmos con ancho de 3 a 64 bits; CRC-82/DARC se excluye"
    )
    lines.append(
        "porque el registro del motor es UInt64. Generado por:"
    )
    lines.append(
        "tools/crcgen/generate_mojo_crc.py; no editar a mano."
    )
    lines.append('"""')
    lines.append("")
    lines.append("from std.collections import Array")
    lines.append("from std.memory import ImmPointer")
    lines.append("")
    lines.append("from tux_framework.core.errors import HalError, HalErrorKind")
    lines.append("from tux_framework.crc.engine import crc_compute_auto, crc_compute_table")
    lines.append("from tux_framework.crc.params import CrcParams")
    lines.append("")
    lines.append(f"comptime CRC_COUNT = {len(entries)}")
    lines.append("")
    lines.append("")
    lines.append("enum CrcAlgorithm(Equatable, ImplicitlyCopyable):")
    for entry in entries:
        lines.append(f"    case {name_to_case[str(entry['name'])]}")
    lines.append("")
    lines.append("")
    lines.append(
        "def all_crc_algorithms() -> Array[CrcAlgorithm, CRC_COUNT]:"
    )
    lines.append('    """Devuelve todas las variantes registradas en orden del catálogo."""')
    lines.append("    return [")
    for entry in entries:
        lines.append(f"        CrcAlgorithm.{name_to_case[str(entry['name'])]},")
    lines.append("    ]")
    lines.append("")
    lines.append("")
    lines.append("def crc_name(alg: CrcAlgorithm) -> StaticString:")
    lines.append('    """Nombre canónico de la variante (según CRC RevEng)."""')
    lines.append("    match alg:")
    for entry in entries:
        case = name_to_case[str(entry["name"])]
        lines.append(f"        case .{case}:")
        lines.append(f'            return "{entry["name"]}"')
    lines.append("")
    lines.append("")
    lines.append("def crc_params(alg: CrcAlgorithm) -> CrcParams:")
    lines.append('    """Parámetros oficiales (poly, init, refin, refout, xorout, check)."""')
    lines.append("    match alg:")
    for entry in entries:
        case = name_to_case[str(entry["name"])]
        refin = "True" if entry["refin"] else "False"
        refout = "True" if entry["refout"] else "False"
        lines.append(f"        case .{case}:")
        lines.append(
            "            return CrcParams("
            f"{entry['width']}, UInt64({entry['poly']}), UInt64({entry['init']}), "
            f"{refin}, {refout}, UInt64({entry['xorout']}), UInt64({entry['check']}))"
        )
    lines.append("")
    lines.append("")
    lines.append("def crc_clmul_constants(alg: CrcAlgorithm) -> SIMD[DType.uint64, 8]:")
    lines.append(
        '    """Constantes CLMUL F^1..F^4: [x^128, x^192, ..., x^512, x^576] mod P."""'
    )
    lines.append("    match alg:")
    for entry in entries:
        case = name_to_case[str(entry["name"])]
        poly = int(entry["poly"], 0)
        consts = clmul_constants(poly, int(entry["width"]))
        lines.append(f"        case .{case}:")
        lines.append(
            "            return SIMD[DType.uint64, 8]("
            + ", ".join(f"UInt64({c:#x})" for c in consts)
            + ")"
        )
    lines.append("")
    lines.append("")
    lines.append("def crc_fold_constants(alg: CrcAlgorithm) -> SIMD[DType.uint64, 2]:")
    lines.append(
        '    """Constantes precomputadas de folding CLMUL: [x^128 mod P, x^192 mod P]."""'
    )
    lines.append("    var c = crc_clmul_constants(alg)")
    lines.append("    return SIMD[DType.uint64, 2](c[0], c[1])")
    lines.append("")
    lines.append("")
    lines.append("def crc_k64(alg: CrcAlgorithm) -> UInt64:")
    lines.append(
        '    """Constante de reducción K64 = x^64 mod P para folding CLMUL."""'
    )
    lines.append("    match alg:")
    for entry in entries:
        case = name_to_case[str(entry["name"])]
        k64 = k64_constant(int(entry["poly"], 0), int(entry["width"]))
        lines.append(f"        case .{case}:")
        lines.append(f"            return UInt64({k64:#x})")
    lines.append("")
    lines.append("")
    lines.append("def crc_winit(alg: CrcAlgorithm) -> UInt64:")
    lines.append(
        '    """Estado inicial en dominio desplazado W0 = init * x^-w mod P (CLMUL)."""'
    )
    lines.append("    match alg:")
    for entry in entries:
        case = name_to_case[str(entry["name"])]
        w0 = winit_shifted(
            int(entry["init"], 0), int(entry["poly"], 0), int(entry["width"])
        )
        lines.append(f"        case .{case}:")
        lines.append(f"            return UInt64({w0:#x})")
    lines.append("")
    lines.append("")
    lines.append(
        "def crc_compute_alg(alg: CrcAlgorithm, src: ImmPointer[UInt8, _], n: Int) -> UInt64:"
    )
    lines.append('    """Calcula el CRC con la ruta software optimizada de la variante."""')
    lines.append("    return crc_compute_auto(crc_params(alg), src, n)")
    lines.append("")
    lines.append("")
    lines.append(
        "def crc_compute_alg_table(alg: CrcAlgorithm, src: ImmPointer[UInt8, _], n: Int) -> UInt64:"
    )
    lines.append('    """Calcula el CRC con la ruta de tabla de 256 entradas."""')
    lines.append("    return crc_compute_table(crc_params(alg), src, n)")
    lines.append("")
    lines.append("")
    lines.append("def crc_find(name: String) raises HalError -> CrcAlgorithm:")
    lines.append(
        '    """Busca una variante por nombre canónico o alias estándar."""'
    )
    aliases = list(ALIASES.items())
    for alias, target in aliases:
        case = name_to_case[target]
        lines.append(
            f'    if name == "{alias}":\n        return CrcAlgorithm.{case}'
        )
    lines.append("    var algorithms = all_crc_algorithms()")
    lines.append("    for i in range(len(algorithms)):")
    lines.append("        var alg = algorithms[i]")
    lines.append("        if String(crc_name(alg)) == name:")
    lines.append("            return alg")
    lines.append("    raise HalError(")
    lines.append("        kind=HalErrorKind.not_found,")
    lines.append('        detail="variante CRC no encontrada: " + name,')
    lines.append("        device=-1,")
    lines.append("    )")
    lines.append("")
    lines.append("")
    lines.append(
        "def crc_compute_named(name: String, src: ImmPointer[UInt8, _], n: Int) raises HalError -> UInt64:"
    )
    lines.append('    """Resuelve la variante por nombre y calcula el CRC."""')
    lines.append("    return crc_compute_alg(crc_find(name), src, n)")
    lines.append("")
    return "\n".join(lines)


def emit_tests(entries: list[dict[str, object]]) -> str:
    lines: list[str] = []
    lines.append(
        '"""Known Answer Tests generados para todas las variantes CRC del catálogo.'
    )
    lines.append("")
    lines.append("Cada variante verifica el vector estándar \"123456789\" contra su")
    lines.append("valor `check` oficial (CRC RevEng). Generado por")
    lines.append("tools/crcgen/generate_mojo_crc.py; no editar a mano.")
    lines.append('"""')
    lines.append("")
    lines.append("from std.testing import TestSuite, assert_equal, assert_true")
    lines.append("")
    lines.append("from tux_framework.core.errors import HalError, HalErrorKind")
    lines.append("from tux_framework.crc.catalog import CRC_COUNT, CrcAlgorithm, all_crc_algorithms")
    lines.append("from tux_framework.crc.catalog import crc_compute_alg, crc_compute_alg_table")
    lines.append("from tux_framework.crc.catalog import crc_compute_named, crc_find, crc_name, crc_params")
    lines.append("from tux_framework.crc.engine import crc_compute, crc_compute_table")
    lines.append("")
    lines.append("")
    lines.append("def _kat_input() -> List[UInt8]:")
    lines.append('    """Entrada estándar de los KAT CRC: bytes ASCII de \"123456789\"."""')
    lines.append("    return [49, 50, 51, 52, 53, 54, 55, 56, 57]")
    lines.append("")
    lines.append("")
    for i, entry in enumerate(entries):
        case = safe_case_name(str(entry["name"]), i)
        lines.append(f"def test_crc_{case.removeprefix('crc_')}() raises:")
        lines.append("    var data = _kat_input()")
        lines.append(
            f"    assert_equal(crc_compute_alg(CrcAlgorithm.{case}, data.unsafe_ptr(), len(data)), UInt64({entry['check']}))"
        )
        lines.append("")
    lines.append("def test_crc_catalog_metadata() raises:")
    lines.append("    assert_equal(CRC_COUNT, 112)")
    lines.append("    var algorithms = all_crc_algorithms()")
    lines.append("    assert_equal(len(algorithms), CRC_COUNT)")
    lines.append("    for i in range(len(algorithms)):")
    lines.append("        var alg = algorithms[i]")
    lines.append('        assert_true(String(crc_name(alg)).startswith("CRC-"))')
    lines.append("        var params = crc_params(alg)")
    lines.append("        assert_true(params.width >= 1 and params.width <= 64)")
    lines.append("")
    lines.append("")
    lines.append("def test_crc_table_path_matches_bitwise() raises:")
    lines.append("    var data = _kat_input()")
    lines.append("    var algorithms = all_crc_algorithms()")
    lines.append("    var aligned = 0")
    lines.append("    for i in range(len(algorithms)):")
    lines.append("        var alg = algorithms[i]")
    lines.append("        var params = crc_params(alg)")
    lines.append(
        "        if params.width >= 8 and (params.width % 8) == 0:"
    )
    lines.append("            aligned += 1")
    lines.append(
        "            assert_equal(crc_compute_table(params, data.unsafe_ptr(), len(data)), params.check)"
    )
    lines.append(
        "            assert_equal(crc_compute_alg_table(alg, data.unsafe_ptr(), len(data)), params.check)"
    )
    lines.append("    assert_true(aligned >= 70)")
    lines.append("")
    lines.append("")
    lines.append("def test_crc_find_and_compute_named() raises:")
    lines.append("    var data = _kat_input()")
    lines.append(
        '    assert_true(crc_find("CRC-32/ISO-HDLC") == CrcAlgorithm.crc_32_iso_hdlc)'
    )
    lines.append(
        '    assert_true(crc_find("CRC-32C") == CrcAlgorithm.crc_32_iscsi)'
    )
    lines.append(
        '    assert_true(crc_find("CRC-16/CCITT-FALSE") == CrcAlgorithm.crc_16_ibm_3740)'
    )
    lines.append(
        '    assert_equal(crc_compute_named("CRC-32/ISO-HDLC", data.unsafe_ptr(), len(data)), UInt64(0xCBF43926))'
    )
    lines.append(
        '    assert_equal(crc_compute_named("CRC-16/MODBUS", data.unsafe_ptr(), len(data)), UInt64(0x4B37))'
    )
    lines.append(
        '    assert_equal(crc_compute_named("CRC-24/OPENPGP", data.unsafe_ptr(), len(data)), UInt64(0x21CF02))'
    )
    lines.append("    var raised = False")
    lines.append("    try:")
    lines.append('        _ = crc_find("CRC-99/INEXISTENTE")')
    lines.append("    except HalError as error:")
    lines.append("        raised = error.kind == HalErrorKind.not_found")
    lines.append("    assert_true(raised)")
    lines.append("")
    lines.append("")
    lines.append("def test_crc_empty_input_all_variants() raises:")
    lines.append("    var empty: List[UInt8] = []")
    lines.append("    var algorithms = all_crc_algorithms()")
    lines.append("    for i in range(len(algorithms)):")
    lines.append("        var alg = algorithms[i]")
    lines.append("        var params = crc_params(alg)")
    lines.append("        var mask = params.mask()")
    lines.append("        var expected = params.init & mask")
    lines.append("        var got = crc_compute_alg(alg, empty.unsafe_ptr(), 0)")
    lines.append("        # La entrada vacía no procesa bits, pero sí aplica refout y xorout.")
    lines.append("        if params.refout:")
    lines.append("            var rev = UInt64(0)")
    lines.append("            for b in range(params.width):")
    lines.append("                if ((expected >> UInt64(b)) & UInt64(1)) != 0:")
    lines.append("                    rev = rev | (UInt64(1) << UInt64(params.width - 1 - b))")
    lines.append("            expected = rev")
    lines.append("        expected = (expected ^ params.xorout) & mask")
    lines.append("        assert_equal(got, expected)")
    lines.append("")
    lines.append("")
    lines.append("def test_crc32_existing_backend_matches_catalog() raises:")
    lines.append("    var data = _kat_input()")
    lines.append("    var got = crc_compute_alg(CrcAlgorithm.crc_32_iscsi, data.unsafe_ptr(), len(data))")
    lines.append("    assert_equal(got, UInt64(0xE3069283))")
    lines.append("    assert_equal(got, crc_params(CrcAlgorithm.crc_32_iscsi).check)")
    lines.append("")
    lines.append("")
    lines.append("def main() raises:")
    lines.append("    TestSuite.discover_tests[__functions_in_module()]().run()")
    lines.append("")
    return "\n".join(lines)


def main() -> int:
    entries = load_entries()
    CATALOG_PATH.parent.mkdir(parents=True, exist_ok=True)
    TEST_PATH.parent.mkdir(parents=True, exist_ok=True)
    CATALOG_PATH.write_text(emit_catalog(entries), encoding="utf-8")
    TEST_PATH.write_text(emit_tests(entries), encoding="utf-8")
    print(f"OK: {len(entries)} variantes CRC generadas en {CATALOG_PATH.relative_to(ROOT)}")
    print(f"OK: suite KAT generada en {TEST_PATH.relative_to(ROOT)}")
    return 0


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except Exception as exc:  # noqa: BLE001
        print(f"ERROR: {exc}", file=sys.stderr)
        raise SystemExit(1)
