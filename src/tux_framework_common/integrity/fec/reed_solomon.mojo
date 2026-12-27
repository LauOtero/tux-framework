"""Reed-Solomon sistemático sobre GF(2⁸) con matriz de Cauchy (compartido).

- Polinomio GF(2⁸) 0x11D (ver `gf256.mojo`).
- Matriz Cauchy `C[j][m] = 1 / ((k + j) XOR m)`.
- Código sistemático: los `k` primeros bloques son datos y los `n - k`
  restantes son paridad.
- Modos FEC predefinidos: `FEC_MODE_LIGHT` = RS(10,8) (k=8, n=10, 25 % de
  sobrecarga) y `FEC_MODE_ROBUST` = RS(16,8) (k=8, n=16, 100 % de sobrecarga);
  cualquier `(k, n)` válido puede usarse directamente con `rs_encode`/`rs_decode`.

Optimizaciones:
- Matrices Cauchy de RS(10,8) y RS(16,8) precomputadas en `.rodata`
  (`global_constant`), 0 inicialización en runtime.
- `gf8_muladd_vec` (AVX2 `vpshufb` en x86_64; rutas portables en el resto) para
  la codificación y reconstrucción, en tiles de `RS_TILE` (256 B) sobre pila.
- `RS_DECODE_VERIFY`: tras reconstruir se recalcula la paridad y se compara,
  detectando corrupción o reconstrucción inconsistente.
"""

from std.builtin.globals import global_constant
from std.collections import Array
from std.memory import ImmPointer, MutPointer

from integrity.fec.gf256 import gf8_inv, gf8_mul, gf8_muladd_vec

comptime RS_MAX_N: Int = 64
"""Máximo `n` soportado."""

comptime RS_MAX_K: Int = 64
"""Máximo `k` soportado (bloques de datos por codeword)."""

comptime RS_MAX_D: Int = 32
comptime RS_AUG_WIDTH: Int = 128
"""Ancho de la matriz aumentada `[A | I]` (2·k, con `k ≤ 64`)."""

comptime RS_AUG_BYTES: Int = RS_MAX_K * RS_AUG_WIDTH

comptime RS_TILE: Int = 256
"""Granularidad de trabajo vectorial."""

comptime RS_DECODE_VERIFY: Bool = True
"""Verifica la paridad tras `rs_decode`."""

comptime FEC_MODE_OFF: Int = 0
comptime FEC_MODE_LIGHT: Int = 1
comptime FEC_MODE_ROBUST: Int = 2


def cauchy_coeff(k: Int, j: Int, m: Int) -> UInt8:
    """Coeficiente Cauchy `C[j][m] = inv((k + j) XOR m)` en GF(2⁸)."""
    return gf8_inv(UInt8((k + j) ^ m))


def _build_cauchy_light() -> Array[UInt8, 16]:
    """Matriz Cauchy de RS(10,8): 2 filas de paridad × 8 columnas."""
    var t = Array[UInt8, 16](fill=UInt8(0))
    for j in range(2):
        for m in range(8):
            t[j * 8 + m] = gf8_inv(UInt8((8 + j) ^ m))
    return t^


def _build_cauchy_robust() -> Array[UInt8, 64]:
    """Matriz Cauchy de RS(16,8): 8 filas de paridad × 8 columnas."""
    var t = Array[UInt8, 64](fill=UInt8(0))
    for j in range(8):
        for m in range(8):
            t[j * 8 + m] = gf8_inv(UInt8((8 + j) ^ m))
    return t^


comptime RS_CAUCHY_LIGHT: Array[UInt8, 16] = _build_cauchy_light()
comptime RS_CAUCHY_ROBUST: Array[UInt8, 64] = _build_cauchy_robust()


@inline(.always)
def cauchy_table_get(k: Int, n: Int, j: Int, m: Int) -> UInt8:
    """Coeficiente Cauchy usando las tablas `.rodata` de los modos predefinidos."""
    if k == 8 and n == 10:
        ref t = global_constant[RS_CAUCHY_LIGHT]()
        return t[j * 8 + m]
    if k == 8 and n == 16:
        ref t = global_constant[RS_CAUCHY_ROBUST]()
        return t[j * 8 + m]
    return cauchy_coeff(k, j, m)


def rs_valid(k: Int, n: Int) -> Bool:
    """Valida parámetros RS: `0 < k < n ≤ RS_MAX_N`, `k ≤ RS_MAX_K`."""
    return k > 0 and n > k and n <= RS_MAX_N and k <= RS_MAX_K


def rs_mode_dims(mode: Int) -> Tuple[Int, Int]:
    """Dimensiones `(k, n)` de un modo FEC; `(0, 0)` si OFF."""
    if mode == FEC_MODE_LIGHT:
        return (8, 10)
    if mode == FEC_MODE_ROBUST:
        return (8, 16)
    return (0, 0)


def fec_overhead_percent(k: Int, n: Int) -> Int:
    """Sobrecarga porcentual `(n-k)*100/k`; 0 si `k == 0`."""
    if k == 0:
        return 0
    return ((n - k) * 100) // k


def rs_encode(
    k: Int,
    n: Int,
    data: ImmPointer[UInt8, _],
    parity: MutPointer[UInt8, _],
    block_len: Int,
) -> Int:
    """Codifica `k` bloques de datos en `n - k` bloques de paridad.

    - `data`: `k * block_len` bytes en layout bloque-mayor (bloque `m` en
      `m * block_len`).
    - `parity`: `(n - k) * block_len` bytes (bloque `j` en `j * block_len`).

    Devuelve 0 en éxito y -1 si los argumentos son inválidos.
    """
    if not rs_valid(k, n) or block_len < 0:
        return -1
    var d = n - k
    for j in range(d):
        var row = parity.unsafe_offset(j * block_len)
        for i in range(block_len):
            row.unsafe_store(i, UInt8(0))
        for m in range(k):
            gf8_muladd_vec(
                cauchy_table_get(k, n, j, m),
                data.unsafe_offset(m * block_len),
                row,
                block_len,
            )
    return 0


def rs_verify(
    k: Int,
    n: Int,
    data: ImmPointer[UInt8, _],
    parity: ImmPointer[UInt8, _],
    block_len: Int,
) -> Bool:
    """Verifica que `parity` es la codificación RS de `data` (tiles de 256 B)."""
    if not rs_valid(k, n) or block_len < 0:
        return False
    var d = n - k
    var tmp = Array[UInt8, RS_TILE](fill=UInt8(0))
    var t = 0
    while t < block_len:
        var tl = block_len - t
        if tl > RS_TILE:
            tl = RS_TILE
        for j in range(d):
            for i in range(tl):
                tmp[i] = UInt8(0)
            for m in range(k):
                gf8_muladd_vec(
                    cauchy_table_get(k, n, j, m),
                    data.unsafe_offset(m * block_len + t),
                    tmp.unsafe_ptr(),
                    tl,
                )
            var prow = parity.unsafe_offset(j * block_len + t)
            for i in range(tl):
                if tmp[i] != prow.unsafe_load(i):
                    return False
        t += tl
    return True


def _rs_solve_data(
    k: Int,
    n: Int,
    blocks: MutPointer[UInt8, _],
    present: ImmPointer[UInt8, _],
    block_len: Int,
) -> Int:
    """Recupera símbolos ausentes resolviendo `A·x = b` por Gauss-Jordan.

    `blocks` contiene `n * block_len` bytes sistémicos; `present` marca bloques
    disponibles. Devuelve 0 en éxito y -1 si el sistema es singular o inválido.
    """
    var aug = Array[UInt8, RS_AUG_BYTES](fill=UInt8(0))
    var src_idx = Array[Int, RS_MAX_K](fill=0)
    var width = 2 * k

    # Construir [A | I] con una fila por bloque presente (se necesitan k).
    # Ecuación de un bloque de datos m:   x_m = bloque[m]
    # Ecuación de un bloque de paridad j: Σ_m C[j][m]·x_m = paridad[j]
    var row = 0
    for r in range(n):
        if row >= k:
            break
        if present.unsafe_load(r) == 0:
            continue
        if r < k:
            aug[row * RS_AUG_WIDTH + r] = UInt8(1)
        else:
            var j = r - k
            for m in range(k):
                aug[row * RS_AUG_WIDTH + m] = cauchy_table_get(k, n, j, m)
        aug[row * RS_AUG_WIDTH + k + row] = UInt8(1)
        src_idx[row] = r
        row += 1
    if row < k:
        return -1

    # Gauss-Jordan sobre GF(2⁸): deja A^{-1} en las columnas [k, 2k).
    for col in range(k):
        var piv = col
        while piv < k and aug[piv * RS_AUG_WIDTH + col] == 0:
            piv += 1
        if piv == k:
            return -1
        if piv != col:
            for c in range(width):
                var tmp = aug[col * RS_AUG_WIDTH + c]
                aug[col * RS_AUG_WIDTH + c] = aug[piv * RS_AUG_WIDTH + c]
                aug[piv * RS_AUG_WIDTH + c] = tmp
        var inv = gf8_inv(aug[col * RS_AUG_WIDTH + col])
        if inv != 1:
            for c in range(width):
                aug[col * RS_AUG_WIDTH + c] = gf8_mul(
                    aug[col * RS_AUG_WIDTH + c], inv
                )
        for r2 in range(k):
            if r2 == col:
                continue
            var factor = aug[r2 * RS_AUG_WIDTH + col]
            if factor == 0:
                continue
            for c in range(width):
                aug[r2 * RS_AUG_WIDTH + c] ^= gf8_mul(
                    factor, aug[col * RS_AUG_WIDTH + c]
                )

    # Aplicar la solución por tiles con kernel vectorial.
    var t = 0
    while t < block_len:
        var tl = block_len - t
        if tl > RS_TILE:
            tl = RS_TILE
        # Reconstruir bloques de datos ausentes.
        for m in range(k):
            if present.unsafe_load(m) != 0:
                continue
            var xs = Array[UInt8, RS_TILE](fill=UInt8(0))
            for r2 in range(k):
                var coeff = aug[m * RS_AUG_WIDTH + k + r2]
                gf8_muladd_vec(
                    coeff,
                    blocks.unsafe_offset(src_idx[r2] * block_len + t),
                    xs.unsafe_ptr(),
                    tl,
                )
            var dst = blocks.unsafe_offset(m * block_len + t)
            for i in range(tl):
                dst.unsafe_store(i, xs[i])
        # Recomponer paridad ausente a partir de los datos ya reconstruidos.
        for j in range(n - k):
            var r = k + j
            if present.unsafe_load(r) != 0:
                continue
            var xs = Array[UInt8, RS_TILE](fill=UInt8(0))
            for m in range(k):
                gf8_muladd_vec(
                    cauchy_table_get(k, n, j, m),
                    blocks.unsafe_offset(m * block_len + t),
                    xs.unsafe_ptr(),
                    tl,
                )
            var dst = blocks.unsafe_offset(r * block_len + t)
            for i in range(tl):
                dst.unsafe_store(i, xs[i])
        t += tl

    return 0


def _rs_verify_rows(
    k: Int,
    n: Int,
    blocks: MutPointer[UInt8, _],
    block_len: Int,
) -> Bool:
    """Recalcula la paridad (bloque mayor) y la compara con `blocks[k..n)`."""
    var tmp = Array[UInt8, RS_TILE](fill=UInt8(0))
    var t = 0
    while t < block_len:
        var tl = block_len - t
        if tl > RS_TILE:
            tl = RS_TILE
        for j in range(n - k):
            for i in range(tl):
                tmp[i] = UInt8(0)
            for m in range(k):
                gf8_muladd_vec(
                    cauchy_table_get(k, n, j, m),
                    blocks.unsafe_offset(m * block_len + t),
                    tmp.unsafe_ptr(),
                    tl,
                )
            var prow = blocks.unsafe_offset((k + j) * block_len + t)
            for i in range(tl):
                if tmp[i] != prow.unsafe_load(i):
                    return False
        t += tl
    return True


def rs_decode(
    k: Int,
    n: Int,
    blocks: MutPointer[UInt8, _],
    present: ImmPointer[UInt8, _],
    block_len: Int,
) -> Int:
    """Reconstruye bloques ausentes (borrados) sobre `blocks[0..n)`.

    `blocks` tiene `n * block_len` bytes en layout sistémico (datos `0..k-1`,
    paridad `k..n-1`). `present[r]` indica si el bloque `r` está disponible.
    Puede recuperar hasta `n - k` bloques ausentes.

    Devuelve 0 en éxito y -1 si faltan bloques, el sistema es singular o la
    verificación de paridad (`RS_DECODE_VERIFY`) falla.
    """
    if not rs_valid(k, n) or block_len < 0:
        return -1
    var present_count = 0
    for r in range(n):
        if present.unsafe_load(r) != 0:
            present_count += 1
    if present_count < k:
        return -1
    if present_count == n:
        return 0
    if (n - present_count) > (n - k):
        return -1
    var rc = _rs_solve_data(k, n, blocks, present, block_len)
    if rc != 0:
        return rc
    comptime if RS_DECODE_VERIFY:
        if not _rs_verify_rows(k, n, blocks, block_len):
            return -1
    return 0
