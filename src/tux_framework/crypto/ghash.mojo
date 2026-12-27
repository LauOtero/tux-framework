"""GHASH (GF(2^128)) para AES-GCM y multiplicación carry-less de 64x64.

GHASH opera en GF(2^128) con el polinomio `x^128 + x^7 + x^2 + x + 1`
(NIST SP 800-38D). Para multiplicar se convierte cada bloque de 16 bytes a la
representación polinómica de NIST (bit i = coeficiente de x^i, que equivale a
invertir los bits dentro de cada byte), se hace un producto carry-less de
128x128 en 256 bits con cuatro multiplicaciones 64x64 y se reduce en dos
pasos: primero `high * R` (R = 0x87) y luego la cola de 7 bits sobre x^128.

La multiplicación 64x64 usa:
- x86_64: `PCLMULQDQ` (`llvm.x86.pclmulqdq`) si el objetivo tiene SSE4+AVX.
- ARM64: `PMULL` (`llvm.aarch64.neon.pmull64`).
- Respaldo software: bucle de 64 bits con máscara aritmética, sin ramas ni
  accesos dependientes de datos (tiempo constante).

La ruta hardware se activa además en runtime solo si la CPU declara
`CapabilitySet.PCLMUL`/`PMULL`, evitando `SIGILL` en ARM sin cripto.
"""

from std.collections import Array
from std.memory import ImmPointer
from std.sys.info import CompilationTarget
from std.sys.intrinsics import llvm_intrinsic

comptime IS_X86 = CompilationTarget.is_x86()
comptime IS_ARM = CompilationTarget.is_arm()
comptime X86_CLMUL_COMPILED = (
    IS_X86 and CompilationTarget.has_sse4() and CompilationTarget.has_avx()
)
comptime ARM_PMULL_COMPILED = IS_ARM
comptime CLMUL_HW_COMPILED = X86_CLMUL_COMPILED or ARM_PMULL_COMPILED


@fieldwise_init
struct U128(Copyable, ImplicitlyCopyable, Movable):
    """Entero/polinomio de 128 bits como dos medias palabras."""

    var lo: UInt64
    var hi: UInt64


@inline(.always)
def clmul_hw_compiled() -> Bool:
    """Indica si el binario contiene CLMUL/PMULL hardware."""
    return CLMUL_HW_COMPILED


@inline(.always)
def _clmul64_hw(a: UInt64, b: UInt64) -> U128:
    """Producto carry-less 64x64 -> 128 bits con PCLMUL/PMULL."""
    comptime if X86_CLMUL_COMPILED:
        var va = SIMD[DType.uint64, 2](a, UInt64(0))
        var vb = SIMD[DType.uint64, 2](b, UInt64(0))
        var v = llvm_intrinsic[
            "llvm.x86.pclmulqdq",
            SIMD[DType.uint64, 2],
            SIMD[DType.uint64, 2],
            SIMD[DType.uint64, 2],
            UInt8,
        ](va, vb, UInt8(0))
        return U128(v[0], v[1])
    elif ARM_PMULL_COMPILED:
        var raw = llvm_intrinsic[
            "llvm.aarch64.neon.pmull64", SIMD[DType.uint8, 16], UInt64, UInt64
        ](a, b)
        var v = SIMD[DType.uint64, 2].from_bytes(raw.as_bytes())
        return U128(v[0], v[1])
    else:
        return U128(UInt64(0), UInt64(0))


@inline(.always)
def _clmul64_soft(a: UInt64, b: UInt64) -> U128:
    """Producto carry-less 64x64 -> 128 bits en tiempo constante."""
    var rlo = UInt64(0)
    var rhi = UInt64(0)
    var alo = a
    var ahi = UInt64(0)
    var bb = b
    for _ in range(64):
        var mask = UInt64(0) - (bb & UInt64(1))
        rlo = rlo ^ (alo & mask)
        rhi = rhi ^ (ahi & mask)
        ahi = (ahi << UInt64(1)) | (alo >> UInt64(63))
        alo = alo << UInt64(1)
        bb = bb >> UInt64(1)
    return U128(rlo, rhi)


@inline(.always)
def _clmul64(a: UInt64, b: UInt64, use_hw: Bool) -> U128:
    """Producto carry-less con selección hardware/software en runtime."""
    comptime if CLMUL_HW_COMPILED:
        if use_hw:
            return _clmul64_hw(a, b)
    return _clmul64_soft(a, b)


@inline(.always)
def ghash_mul(x: U128, h: U128, use_hw: Bool) -> U128:
    """Multiplica dos elementos de GF(2^128) módulo x^128+x^7+x^2+x+1."""
    var p00 = _clmul64(x.lo, h.lo, use_hw)
    var p11 = _clmul64(x.hi, h.hi, use_hw)
    var x1a = _clmul64(x.lo, h.hi, use_hw)
    var x1b = _clmul64(x.hi, h.lo, use_hw)
    var x1 = U128(x1a.lo ^ x1b.lo, x1a.hi ^ x1b.hi)

    # Producto de 256 bits en cuatro limbs (w0..w3).
    var w0 = p00.lo
    var w1 = p00.hi ^ x1.lo
    var w2 = x1.hi ^ p11.lo
    var w3 = p11.hi

    # Reducción del bloque alto (w2,w3) con R = 0x87.
    var hlo = w2
    var hhi = w3
    var t_lo = (
        (hlo << UInt64(7)) ^ (hlo << UInt64(2)) ^ (hlo << UInt64(1)) ^ hlo
    )
    var t_hi = (
        ((hhi << UInt64(7)) | (hlo >> UInt64(57)))
        ^ ((hhi << UInt64(2)) | (hlo >> UInt64(62)))
        ^ ((hhi << UInt64(1)) | (hlo >> UInt64(63)))
        ^ hhi
    )
    var overflow = (
        (hhi >> UInt64(57)) ^ (hhi >> UInt64(62)) ^ (hhi >> UInt64(63))
    )
    var red = (
        (overflow << UInt64(7))
        ^ (overflow << UInt64(2))
        ^ (overflow << UInt64(1))
        ^ overflow
    )
    return U128(lo=w0 ^ t_lo ^ red, hi=w1 ^ t_hi)


@inline(.always)
def _rev8(x: UInt8) -> UInt8:
    """Invierte los 8 bits de un byte (SWAR)."""
    var v = x
    v = ((v & UInt8(0x55)) << UInt8(1)) | ((v >> UInt8(1)) & UInt8(0x55))
    v = ((v & UInt8(0x33)) << UInt8(2)) | ((v >> UInt8(2)) & UInt8(0x33))
    v = ((v & UInt8(0x0F)) << UInt8(4)) | ((v >> UInt8(4)) & UInt8(0x0F))
    return v


def block_to_poly(block: Array[UInt8, 16]) -> U128:
    """Convierte un bloque de 16 bytes a la representación polinómica de GHASH.
    """
    var lo = UInt64(0)
    var hi = UInt64(0)
    for j in range(8):
        lo = lo | (UInt64(_rev8(block[j])) << UInt64(8 * j))
        hi = hi | (UInt64(_rev8(block[8 + j])) << UInt64(8 * j))
    return U128(lo, hi)


def poly_to_block(v: U128) -> Array[UInt8, 16]:
    """Inversa de `block_to_poly` (involución por byte)."""
    var out = Array[UInt8, 16](fill=UInt8(0))
    for j in range(8):
        out[j] = _rev8(UInt8((v.lo >> UInt64(8 * j)) & UInt64(0xFF)))
        out[8 + j] = _rev8(UInt8((v.hi >> UInt64(8 * j)) & UInt64(0xFF)))
    return out^


@fieldwise_init
struct GHash(Copyable, ImplicitlyCopyable, Movable):
    """Acumulador GHASH con clave H ya en representación polinómica."""

    var y: U128
    var h: U128
    var use_hw: Bool

    @staticmethod
    def init(h_block: Array[UInt8, 16], use_hw: Bool) -> GHash:
        return GHash(
            y=U128(UInt64(0), UInt64(0)),
            h=block_to_poly(h_block),
            use_hw=use_hw,
        )

    @inline(.always)
    def update_block(mut self, block: Array[UInt8, 16]):
        var x = block_to_poly(block)
        var xr = U128(lo=self.y.lo ^ x.lo, hi=self.y.hi ^ x.hi)
        self.y = ghash_mul(xr, self.h, self.use_hw)

    def update_bytes(mut self, data: ImmPointer[UInt8, _], n: Int):
        """Procesa `n` bytes; el último bloque parcial se rellena con ceros."""
        var i = 0
        while i + 16 <= n:
            var blk = Array[UInt8, 16](fill=UInt8(0))
            for k in range(16):
                blk[k] = data.unsafe_load(i + k)
            self.update_block(blk)
            i += 16
        if i < n:
            var blk = Array[UInt8, 16](fill=UInt8(0))
            var r = n - i
            for k in range(r):
                blk[k] = data.unsafe_load(i + k)
            self.update_block(blk)

    def update_lengths(mut self, aad_bytes: Int, data_bytes: Int):
        """Incorpora el bloque de longitudes [len(A)]_64 || [len(C)]_64."""
        var blk = Array[UInt8, 16](fill=UInt8(0))
        var abits = UInt64(aad_bytes) * UInt64(8)
        var dbits = UInt64(data_bytes) * UInt64(8)
        for k in range(8):
            blk[k] = UInt8((abits >> UInt64(8 * (7 - k))) & UInt64(0xFF))
            blk[8 + k] = UInt8((dbits >> UInt64(8 * (7 - k))) & UInt64(0xFF))
        self.update_block(blk)

    def result(self) -> Array[UInt8, 16]:
        return poly_to_block(self.y)
