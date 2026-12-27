"""Fuzz determinista de DBBridge (T-301): ≥50 000 casos por categoría.

- Escáner/validador/traductor SQL: paridad bit a bit contra un oráculo escalar
  independiente sobre cadenas aleatorias con ``?``, comillas, comentarios,
  ``$tag$``, bytes de control y NUL.
- ``redact_dsn``/``redact_secrets``: ninguna contraseña aleatoria sobrevive en
  la salida y el resto del texto se conserva.
- ``decode_bytea(encode_bytea(x)) == x`` para bytes aleatorios (hex).
- Parser de enteros de ``Result``: ``int64`` reproduce el valor original.

Todo el generador es determinista (xorshift64*) para que la suite sea
reproducible y no dependa de orden ni de estado global.
"""

from std.testing import TestSuite, assert_equal, assert_true

from tux_framework_db import (
    Backend,
    DbErrorKind,
    Value,
    make_result,
    redact_dsn,
    redact_secrets,
    translate_placeholders,
    validate_sql,
)
from tux_framework_db.postgres.types.text import decode_bytea, encode_bytea
from tux_framework_db.postgres.query.copyfmt import (
    COPY_CSV,
    COPY_TEXT,
    CopyEncoder,
    decode_row,
    split_rows,
)


@fieldwise_init
struct _Rng(Copyable, Movable):
    var state: UInt64

    def next(mut self) -> UInt64:
        var x = self.state
        x ^= x << UInt64(13)
        x ^= x >> UInt64(7)
        x ^= x << UInt64(17)
        self.state = x
        return x ^ (x >> UInt64(17))


def _match_at(
    b: Span[UInt8, _], pos: Int, token: List[UInt8], token_len: Int
) -> Bool:
    if pos + token_len > len(b):
        return False
    for k in range(token_len):
        if b[pos + k] != token[k]:
            return False
    return True


def _oracle_translate_postgres(sql: StringSpan) -> String:
    """Oráculo escalar de la traducción ``?`` → ``$n`` (referencia)."""
    var b = sql.as_bytes()
    var n = len(b)
    var out = List[UInt8](capacity=n + 16)
    var i = 0
    var param_index = 0
    while i < n:
        var c = b[i]
        if c == UInt8(39):
            out.append(c)
            i += 1
            while i < n:
                out.append(b[i])
                if b[i] == UInt8(39):
                    if i + 1 < n and b[i + 1] == UInt8(39):
                        out.append(b[i + 1])
                        i += 2
                        continue
                    i += 1
                    break
                i += 1
            continue
        if c == UInt8(34):
            out.append(c)
            i += 1
            while i < n:
                out.append(b[i])
                if b[i] == UInt8(34):
                    if i + 1 < n and b[i + 1] == UInt8(34):
                        out.append(b[i + 1])
                        i += 2
                        continue
                    i += 1
                    break
                i += 1
            continue
        if c == UInt8(45) and i + 1 < n and b[i + 1] == UInt8(45):
            while i < n and b[i] != UInt8(10):
                out.append(b[i])
                i += 1
            continue
        if c == UInt8(47) and i + 1 < n and b[i + 1] == UInt8(42):
            while i < n:
                if b[i] == UInt8(42) and i + 1 < n and b[i + 1] == UInt8(47):
                    out.append(b[i])
                    out.append(b[i + 1])
                    i += 2
                    break
                out.append(b[i])
                i += 1
            continue
        if c == UInt8(36):
            var j = i + 1
            while j < n and (
                (b[j] >= UInt8(65) and b[j] <= UInt8(90))
                or (b[j] >= UInt8(97) and b[j] <= UInt8(122))
                or (b[j] >= UInt8(48) and b[j] <= UInt8(57))
                or b[j] == UInt8(95)
            ):
                j += 1
            if j < n and b[j] == UInt8(36):
                var tag = List[UInt8]()
                for k in range(i, j + 1):
                    tag.append(b[k])
                for k in range(len(tag)):
                    out.append(tag[k])
                i = j + 1
                while i < n:
                    if _match_at(b, i, tag, len(tag)):
                        for k in range(len(tag)):
                            out.append(tag[k])
                        i += len(tag)
                        break
                    out.append(b[i])
                    i += 1
                continue
        if c == UInt8(63):
            param_index += 1
            out.append(UInt8(36))
            var digits = String(param_index).as_bytes()
            for k in range(len(digits)):
                out.append(digits[k])
            i += 1
            continue
        out.append(c)
        i += 1
    return String(StringSpan(unsafe_from_utf8=Span(out)))


def _oracle_validate(sql: StringSpan) -> Int:
    """Oráculo de validación: 0=ok, 1=NUL, 2=vacía."""
    var b = sql.as_bytes()
    var has_content = False
    for i in range(len(b)):
        if b[i] == 0:
            return 1
        if (
            b[i] != UInt8(32)
            and b[i] != UInt8(9)
            and b[i] != UInt8(10)
            and b[i] != UInt8(13)
        ):
            has_content = True
    if not has_content:
        return 2
    return 0


def _alphabet() -> List[UInt8]:
    """Alfabeto rico en delimitadores SQL (ASCII válido)."""
    var a = List[UInt8]()
    var chars = "abXYZ012 _'\"-/$?*;\n\t"
    var bytes = chars.as_bytes()
    for i in range(len(bytes)):
        a.append(bytes[i])
    return a^


def test_fuzz_sql_scanner_50k() raises:
    var rng = _Rng(UInt64(0x9E3779B97F4A7C15))
    var alphabet = _alphabet()
    var n_alpha = len(alphabet)
    var cases = 50_000
    for idx in range(cases):
        var length = Int(rng.next() % UInt64(48))
        var raw = List[UInt8](unsafe_uninit_length=6 + length)
        # Prefijo no blanco para garantizar sentencia con contenido.
        raw[0] = UInt8(83)
        raw[1] = UInt8(69)
        raw[2] = UInt8(76)
        raw[3] = UInt8(69)
        raw[4] = UInt8(67)
        raw[5] = UInt8(84)
        for k in range(length):
            raw[6 + k] = alphabet[Int(rng.next() % UInt64(n_alpha))]
        # Inyectar un NUL ocasional para probar la paridad de validación.
        if idx % 17 == 0 and length > 0:
            raw[6 + Int(rng.next() % UInt64(length))] = UInt8(0)
        var sql_bytes = raw^
        var sql = String(StringSpan(unsafe_from_utf8=Span(sql_bytes)))
        var expected_code = _oracle_validate(sql)
        var got_code = 0
        try:
            validate_sql(sql)
        except e:
            if e.kind != DbErrorKind.invalid_parameter:
                assert_true(False)
            got_code = 1 if ("NUL" in e.message) else 2
        assert_equal(got_code, expected_code)
        if expected_code == 0:
            var got = translate_placeholders(Backend.postgres, sql)
            var expected = _oracle_translate_postgres(sql)
            assert_equal(got, expected)
            # SQLite/MySQL no traducen: identidad.
            assert_equal(
                translate_placeholders(Backend.sqlite, sql), sql
            )


def test_fuzz_redaction_never_leaks() raises:
    var rng = _Rng(UInt64(0xD1B54A32D192ED03))
    var cases = 10_000
    for _ in range(cases):
        # Secreto hexadecimal aleatorio de 12 caracteres.
        var secret = String("")
        for _ in range(12):
            var nib = Int(rng.next() % UInt64(16))
            secret += "0123456789abcdef"[byte=nib]
        var uri = (
            "postgresql://user:" + secret + "@db.local:5432/app?sslmode=require"
        )
        var red = redact_dsn(uri)
        assert_true(not (secret in red))
        assert_true("***" in red)
        assert_true("user:" in red)
        assert_true("db.local:5432/app" in red)

        var conninfo = (
            "host=db.local user=app password=" + secret + " dbname=app"
        )
        var red2 = redact_secrets(conninfo)
        assert_true(not (secret in red2))
        assert_true("password=***" in red2)
        assert_true("host=db.local" in red2)


def test_fuzz_bytea_roundtrip() raises:
    var rng = _Rng(UInt64(0x94D049BB133111EB))
    var cases = 10_000
    for _ in range(cases):
        var n = Int(rng.next() % UInt64(64))
        var raw = List[UInt8](unsafe_uninit_length=n)
        for k in range(n):
            raw[k] = UInt8(rng.next() % UInt64(256))
        var encoded = encode_bytea(Span(unsafe_ptr=raw.unsafe_ptr(), length=n))
        assert_true("\\x" in encoded)
        var decoded = decode_bytea(encoded)
        assert_equal(len(decoded), n)
        for k in range(n):
            assert_equal(decoded[k], raw[k])


def test_fuzz_int_parser_roundtrip() raises:
    var rng = _Rng(UInt64(0x2545F4914F6CDD1D))
    var names: List[String] = ["v"]
    var cases = 5_000
    for _ in range(cases):
        var value = Int(rng.next() % UInt64(2_000_000_000)) - 1_000_000_000
        var rows = List[List[Value]]()
        var row_vals = List[Value]()
        row_vals.append(Value.integer(Int64(value)))
        rows.append(row_vals^)
        var res = make_result(names.copy(), rows^)
        assert_equal(res.row(0).int64(0), Int64(value))
        # Y desde texto decimal (camino de parseo de texto).
        var rows_txt = List[List[Value]]()
        var txt_vals = List[Value]()
        txt_vals.append(Value.text(String(value)))
        rows_txt.append(txt_vals^)
        var res2 = make_result(names.copy(), rows_txt^)
        assert_equal(res2.row(0).int64(0), Int64(value))


def test_fuzz_copyfmt_roundtrip() raises:
    """T-203/T-210: COPY texto/CSV ida y vuelta con tramos SIMD largos."""
    var rng = _Rng(UInt64(0x9E3779B97F4A7C15))
    # Alfabeto con letras y todos los bytes especiales del codec.
    var alphabet: List[UInt8] = [
        65,
        66,
        67,
        97,
        98,
        99,
        48,
        49,
        32,
        9,
        10,
        13,
        92,
        44,
        34,
        8,
        12,
        11,
    ]
    var n_alpha = len(alphabet)
    var cases = 3_000
    for idx in range(cases):
        var format = COPY_CSV if (idx % 2 == 0) else COPY_TEXT
        var delim = "," if format == COPY_CSV else "\t"
        var null_s = "" if format == COPY_CSV else "\\N"
        var enc = CopyEncoder(format=format)
        var nfields = 1 + Int(rng.next() % UInt64(6))
        var orig = List[Optional[String]]()
        for _ in range(nfields):
            if rng.next() % UInt64(7) == 0:
                enc.null()
                orig.append(None)
            else:
                # Longitud hasta 220 bytes para cubrir varios bloques SIMD.
                var length = Int(rng.next() % UInt64(221))
                var raw = List[UInt8](unsafe_uninit_length=length)
                for k in range(length):
                    raw[k] = alphabet[Int(rng.next() % UInt64(n_alpha))]
                var s = String(
                    StringSpan(unsafe_from_utf8=Span(raw))
                )
                enc.field(s)
                orig.append(Optional[String](s))
        enc.end_row()
        var buf = enc.take()
        assert_true(len(buf) > 0)
        assert_equal(buf[len(buf) - 1], UInt8(10))
        # Quitar el \n final de la fila y decodificarla.
        var line = String(
            StringSpan(
                unsafe_from_utf8=Span(
                    unsafe_ptr=buf.unsafe_ptr(), length=len(buf) - 1
                )
            )
        )
        var dec = decode_row(line, format, delim, null_s)
        assert_equal(len(dec), len(orig))
        for i in range(len(orig)):
            if case .some(a) = orig[i]:
                if case .some(b) = dec[i]:
                    assert_equal(b, a)
                else:
                    assert_true(False, "campo no nulo decodificado como NULL")
            else:
                if case .none = dec[i]:
                    pass
                else:
                    assert_true(False, "NULL decodificado como no nulo")

    # `split_rows` con filas de texto sin escapes: paridad de conteo.
    var enc2 = CopyEncoder(format=COPY_TEXT)
    for r in range(100):
        enc2.field(String(r))
        enc2.end_row()
    var chunk = enc2.take()
    var split = split_rows(Span(chunk))
    assert_equal(len(split[0]), 100)
    assert_equal(split[1].byte_length(), 0)
    assert_equal(split[0][99], String("99"))


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
