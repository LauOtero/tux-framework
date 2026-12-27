"""Pruebas estadísticas del CSPRNG (estilo NIST SP 800-22).

Se genera un flujo de 2^19 bits (64 KiB) con CTR_DRBG AES-256 y una semilla
fija para que la prueba sea reproducible, y se comprueban:

1. Frecuencia de bits (monobit): |2·unos − N| < 5·√N.
2. Carreras (runs): transiciones dentro de ±6σ.
3. Frecuencia por bloques de 2048 bits: desviación máxima acotada.
4. Chi-cuadrado de uniformidad de bytes (256 categorías).
5. Chi-cuadrado de pares de bits adyacentes.
6. Coherencia software/hardware con la misma semilla y no repetición.
"""

from std.testing import TestSuite, assert_true

from tux_framework.crypto.drbg import CtrDrbg
from tux_framework.crypto.engine import CryptoPlan


def _seed_bytes() -> List[UInt8]:
    var ent = List[UInt8](length=48, fill=0)
    for i in range(48):
        ent[i] = UInt8((i * 7 + 3) & 0xFF)
    return ent^


def _generate(
    plan: CryptoPlan, entropy: List[UInt8], n: Int
) raises -> List[UInt8]:
    var d = CtrDrbg.init()
    var dummy = List[UInt8](length=1, fill=0)
    d.instantiate(plan, entropy.unsafe_ptr(), 48, dummy.unsafe_ptr(), 0)
    var buf = List[UInt8](length=n, fill=0)
    d.fill(plan, buf.unsafe_ptr(), n)
    return buf^


def test_monobit_and_runs() raises:
    var plan = CryptoPlan.hardware()
    var nbytes = 65536
    var buf = _generate(plan, _seed_bytes(), nbytes)
    var nbits = nbytes * 8
    var ones = 0
    var runs = 1
    var prev = 0
    for i in range(nbytes):
        var b = buf[i]
        for bitpos in range(8):
            var bit = Int((b >> UInt8(7 - bitpos)) & UInt8(1))
            ones += bit
            if i > 0 or bitpos > 0:
                if bit != prev:
                    runs += 1
            prev = bit
    # Monobit: (2*ones - N)^2 < 25*N (5 sigma).
    var dm = 2 * ones - nbits
    assert_true(dm * dm < 25 * nbits)
    # Runs: (2*runs - N)^2 < 36*N (6 sigma).
    var dr = 2 * runs - nbits
    assert_true(dr * dr < 36 * nbits)


def test_byte_and_pair_distributions() raises:
    var plan = CryptoPlan.hardware()
    var nbytes = 65536
    var buf = _generate(plan, _seed_bytes(), nbytes)

    # Chi-cuadrado de bytes: suma de (conteo - esperado)^2 acotada.
    var counts = List[Int](length=256, fill=0)
    for i in range(nbytes):
        counts[Int(buf[i])] += 1
    var expected = nbytes // 256
    var sum_sq = 0
    for v in range(256):
        var dev = counts[v] - expected
        sum_sq += dev * dev
    assert_true(sum_sq < 500 * expected)

    # Chi-cuadrado de pares de bits adyacentes (4 categorías, N-1 pares).
    var p00 = 0
    var p01 = 0
    var p10 = 0
    var p11 = 0
    var prev = Int((buf[0] >> UInt8(7)) & UInt8(1))
    for i in range(nbytes):
        var b = buf[i]
        for bitpos in range(8):
            if i == 0 and bitpos == 0:
                continue
            var bit = Int((b >> UInt8(7 - bitpos)) & UInt8(1))
            if prev == 0 and bit == 0:
                p00 += 1
            elif prev == 0 and bit == 1:
                p01 += 1
            elif prev == 1 and bit == 0:
                p10 += 1
            else:
                p11 += 1
            prev = bit
    var pairs = nbytes * 8 - 1
    var exp_pair = pairs // 4
    var pair_sq = 0
    for c in [p00, p01, p10, p11]:
        var dev2 = c - exp_pair
        pair_sq += dev2 * dev2
    # df=3: umbral muy holgado sobre 2^20 pares.
    assert_true(pair_sq < 60 * exp_pair)


def test_block_frequency() raises:
    var plan = CryptoPlan.hardware()
    var nbytes = 65536
    var buf = _generate(plan, _seed_bytes(), nbytes)
    # Bloques de 256 bytes = 2048 bits; media esperada 1024 unos.
    var block_bytes = 256
    var blocks = nbytes // block_bytes
    assert_true(blocks == 256)
    for blk in range(blocks):
        var ones = 0
        for i in range(block_bytes):
            var b = buf[blk * block_bytes + i]
            for bitpos in range(8):
                ones += Int((b >> UInt8(7 - bitpos)) & UInt8(1))
        var dev = ones - 1024
        assert_true(dev > -160 and dev < 160)


def test_cross_plan_determinism_and_uniqueness() raises:
    var ent = _seed_bytes()
    var soft = _generate(CryptoPlan.software(), ent, 256)
    var hw = _generate(CryptoPlan.hardware(), ent, 256)
    for i in range(256):
        assert_true(soft[i] == hw[i])
    # Dos bloques de 16 bytes consecutivos no deben repetirse.
    var repeats = 0
    for i in range(0, 240, 16):
        var same = True
        for k in range(16):
            if soft[i + k] != soft[i + 16 + k]:
                same = False
        if same:
            repeats += 1
    assert_true(repeats == 0)


def test_zero_and_os_seeded_smoke() raises:
    var plan = CryptoPlan.hardware()
    var d = CtrDrbg.init()
    d.seed_from_os(plan)
    var buf = List[UInt8](length=64, fill=0)
    d.fill(plan, buf.unsafe_ptr(), 64)
    var nonzero = 0
    for i in range(64):
        if buf[i] != UInt8(0):
            nonzero += 1
    assert_true(nonzero > 32)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
