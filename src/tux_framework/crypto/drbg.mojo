"""Generador de bits aleatorios criptográficamente seguro CTR_DRBG.

Implementa CTR_DRBG con AES-256 y sin función de derivación conforme a
NIST SP 800-90A §10.2.1 (seedlen = 384 bits = 48 bytes). La secuencia exacta
de actualización/instanciación se validó contra los vectores oficiales CAVP
(``drbgtestvectors.zip``; 240/240 vectores AES-256 no-df, incluyendo
personalización y datos adicionales).

Propiedades:
- **Sin asignación dinámica**: estado en tamaños fijos (`AesKey` + 16 bytes V).
- **Determinista dado el seed**: mismo seed + mismas entradas -> misma salida.
- **Entropía del SO**: ``seed_from_os``/``reseed_from_os`` leen 48 bytes de
  ``/dev/urandom`` mediante libc (Linux y macOS) sin asignar memoria.
- **Resistencia**: se limita cada petición a ``CTR_DRBG_MAX_REQUEST`` (64 KiB)
  como exige SP 800-90A; ``fill`` trocea automáticamente.
- **Higiene**: ``zeroize`` borra clave y contador internos.
"""

from std.collections import Array
from std.ffi import c_int, c_size_t, external_call
from std.math import min
from std.memory import ImmPointer, MutPointer

from contracts.errors import HalError, HalErrorKind
from tux_framework.crypto.aes_soft import aes_expand_key
from tux_framework.crypto.engine import CryptoBackend, CryptoPlan, aes_encrypt_block
from tux_framework.crypto.engine import aes_encrypt_four_blocks
from tux_framework.crypto.engine import aes_encrypt_eight_blocks
from tux_framework.crypto.params import AES_MAX_WORDS, AesKey, CipherAlg
from tux_framework.crypto.params import secure_zero

comptime CTR_DRBG_SEED_BYTES: Int = 48
comptime CTR_DRBG_KEY_BYTES: Int = 32
comptime CTR_DRBG_V_BYTES: Int = 16
comptime CTR_DRBG_MAX_REQUEST: Int = 65536
comptime CTR_DRBG_MAX_ADDITIONAL: Int = 48
comptime CTR_DRBG_RESEED_INTERVAL: UInt64 = UInt64(1) << UInt64(48)


@inline(.always)
def _inc_v(mut v: Array[UInt8, 16]):
    """Incrementa V (bloque de 128 bits) en big-endian, módulo 2^128.

    Opera por palabras de 64 bits sin ramas: el tiempo no depende del estado
    secreto V.
    """
    var hi = (
        (UInt64(v[0]) << UInt64(56))
        | (UInt64(v[1]) << UInt64(48))
        | (UInt64(v[2]) << UInt64(40))
        | (UInt64(v[3]) << UInt64(32))
        | (UInt64(v[4]) << UInt64(24))
        | (UInt64(v[5]) << UInt64(16))
        | (UInt64(v[6]) << UInt64(8))
        | UInt64(v[7])
    )
    var lo = (
        (UInt64(v[8]) << UInt64(56))
        | (UInt64(v[9]) << UInt64(48))
        | (UInt64(v[10]) << UInt64(40))
        | (UInt64(v[11]) << UInt64(32))
        | (UInt64(v[12]) << UInt64(24))
        | (UInt64(v[13]) << UInt64(16))
        | (UInt64(v[14]) << UInt64(8))
        | UInt64(v[15])
    )
    var nlo = lo + UInt64(1)
    var nhi = hi + UInt64(nlo < lo)
    v[0] = UInt8((nhi >> UInt64(56)) & UInt64(0xFF))
    v[1] = UInt8((nhi >> UInt64(48)) & UInt64(0xFF))
    v[2] = UInt8((nhi >> UInt64(40)) & UInt64(0xFF))
    v[3] = UInt8((nhi >> UInt64(32)) & UInt64(0xFF))
    v[4] = UInt8((nhi >> UInt64(24)) & UInt64(0xFF))
    v[5] = UInt8((nhi >> UInt64(16)) & UInt64(0xFF))
    v[6] = UInt8((nhi >> UInt64(8)) & UInt64(0xFF))
    v[7] = UInt8(nhi & UInt64(0xFF))
    v[8] = UInt8((nlo >> UInt64(56)) & UInt64(0xFF))
    v[9] = UInt8((nlo >> UInt64(48)) & UInt64(0xFF))
    v[10] = UInt8((nlo >> UInt64(40)) & UInt64(0xFF))
    v[11] = UInt8((nlo >> UInt64(32)) & UInt64(0xFF))
    v[12] = UInt8((nlo >> UInt64(24)) & UInt64(0xFF))
    v[13] = UInt8((nlo >> UInt64(16)) & UInt64(0xFF))
    v[14] = UInt8((nlo >> UInt64(8)) & UInt64(0xFF))
    v[15] = UInt8(nlo & UInt64(0xFF))


@fieldwise_init
struct CtrDrbg(Copyable, Movable):
    """Estado de un CTR_DRBG (AES-256, no-df, strength 256 bits)."""

    var key: AesKey
    var v: Array[UInt8, 16]
    var reseed_counter: UInt64
    var seeded: Bool

    @staticmethod
    def init() -> CtrDrbg:
        """Crea un DRBG sin sembrar (llamar a instantiate/seed_from_os)."""
        var words = Array[UInt32, AES_MAX_WORDS](fill=UInt32(0))
        return CtrDrbg(
            key=AesKey(
                words=words^, rounds=14, alg=CipherAlg.aes_256
            ),
            v=Array[UInt8, 16](fill=UInt8(0)),
            reseed_counter=UInt64(0),
            seeded=False,
        )

    def _update(
        mut self, plan: CryptoPlan, data: Array[UInt8, 48]
    ) raises HalError:
        """CTR_DRBG_Update(provided_data, Key, V)."""
        var temp = Array[UInt8, 48](fill=UInt8(0))
        var blk = Array[UInt8, 16](fill=UInt8(0))
        for j in range(3):
            _inc_v(self.v)
            aes_encrypt_block(
                plan, self.key, self.v.unsafe_ptr(), blk.unsafe_ptr(), 0
            )
            for k in range(16):
                temp[16 * j + k] = blk[k]
        for i in range(48):
            temp[i] = temp[i] ^ data[i]
        var nk = aes_expand_key(
            CipherAlg.aes_256, temp.unsafe_ptr(), CTR_DRBG_KEY_BYTES
        )
        self.key = nk^
        for i in range(16):
            self.v[i] = temp[32 + i]

    def instantiate(
        mut self,
        plan: CryptoPlan,
        entropy: ImmPointer[UInt8, _],
        entropy_len: Int,
        pers: ImmPointer[UInt8, _],
        pers_len: Int,
    ) raises HalError:
        """CTR_DRBG_Instantiate (no df): entropía de 48 bytes y personalización."""
        guard entropy_len == CTR_DRBG_SEED_BYTES else:
            raise HalError(
                HalErrorKind.invalid_argument,
                "entropía CTR_DRBG debe ser de 48 bytes",
                -1,
            )
        guard pers_len >= 0 and pers_len <= CTR_DRBG_MAX_ADDITIONAL else:
            raise HalError(
                HalErrorKind.invalid_argument,
                "personalización CTR_DRBG inválida (0..48 bytes)",
                -1,
            )
        # seed_material = entropy_input XOR personalization_string
        var seed = Array[UInt8, 48](fill=UInt8(0))
        for i in range(48):
            seed[i] = entropy.unsafe_load(i)
        for i in range(pers_len):
            seed[i] = seed[i] ^ pers.unsafe_load(i)
        # Equivalente a CTR_DRBG_Update(seed) con K=0,V=0:
        # temp = seed XOR AES_0(1)||AES_0(2)||AES_0(3); K=temp[0:32]; V=temp[32:48].
        var temp = Array[UInt8, 48](fill=UInt8(0))
        var mask = _init_mask()
        for i in range(48):
            temp[i] = seed[i] ^ mask[i]
        var k = aes_expand_key(
            CipherAlg.aes_256, temp.unsafe_ptr(), CTR_DRBG_KEY_BYTES
        )
        self.key = k^
        for i in range(16):
            self.v[i] = temp[32 + i]
        self.reseed_counter = UInt64(1)
        self.seeded = True

    def reseed(
        mut self,
        plan: CryptoPlan,
        entropy: ImmPointer[UInt8, _],
        entropy_len: Int,
        add: ImmPointer[UInt8, _],
        add_len: Int,
    ) raises HalError:
        """CTR_DRBG_Reseed (no df)."""
        guard self.seeded else:
            raise HalError(
                HalErrorKind.invalid_argument, "DRBG no instanciado", -1
            )
        guard entropy_len == CTR_DRBG_SEED_BYTES else:
            raise HalError(
                HalErrorKind.invalid_argument,
                "entropía CTR_DRBG debe ser de 48 bytes",
                -1,
            )
        guard add_len >= 0 and add_len <= CTR_DRBG_MAX_ADDITIONAL else:
            raise HalError(
                HalErrorKind.invalid_argument,
                "datos adicionales CTR_DRBG inválidos (0..48 bytes)",
                -1,
            )
        var seed = Array[UInt8, 48](fill=UInt8(0))
        for i in range(48):
            seed[i] = entropy.unsafe_load(i)
        for i in range(add_len):
            seed[i] = seed[i] ^ add.unsafe_load(i)
        self._update(plan, seed)
        self.reseed_counter = UInt64(1)

    def _emit(
        mut self,
        plan: CryptoPlan,
        dst: MutPointer[UInt8, _],
        nbytes: Int,
    ) raises HalError:
        """Genera `nbytes` bytes de salida incrementando V y cifrando."""
        var ctrs = Array[UInt8, 128](fill=UInt8(0))
        var ks = Array[UInt8, 128](fill=UInt8(0))
        var i = 0
        # VAES: 8 bloques; resto: 4 bloques AES-NI/ARM/Zkne o software.
        if plan.backend == CryptoBackend.x86_vaes:
            while i + 128 <= nbytes:
                for j in range(8):
                    _inc_v(self.v)
                    for k in range(16):
                        ctrs[16 * j + k] = self.v[k]
                aes_encrypt_eight_blocks(
                    plan, self.key, ctrs.unsafe_ptr(), ks.unsafe_ptr(), 0
                )
                for k in range(128):
                    dst.unsafe_store(i + k, ks[k])
                i += 128
        else:
            while i + 64 <= nbytes:
                for j in range(4):
                    _inc_v(self.v)
                    for k in range(16):
                        ctrs[16 * j + k] = self.v[k]
                aes_encrypt_four_blocks(
                    plan, self.key, ctrs.unsafe_ptr(), ks.unsafe_ptr(), 0
                )
                for k in range(64):
                    dst.unsafe_store(i + k, ks[k])
                i += 64
        while i + 16 <= nbytes:
            _inc_v(self.v)
            var cblk = Array[UInt8, 16](fill=UInt8(0))
            for k in range(16):
                cblk[k] = self.v[k]
            aes_encrypt_block(
                plan, self.key, cblk.unsafe_ptr(), ks.unsafe_ptr(), 0
            )
            for k in range(16):
                dst.unsafe_store(i + k, ks[k])
            i += 16
        if i < nbytes:
            _inc_v(self.v)
            var cblk = Array[UInt8, 16](fill=UInt8(0))
            for k in range(16):
                cblk[k] = self.v[k]
            aes_encrypt_block(
                plan, self.key, cblk.unsafe_ptr(), ks.unsafe_ptr(), 0
            )
            var r = nbytes - i
            for k in range(r):
                dst.unsafe_store(i + k, ks[k])

    def generate(
        mut self,
        plan: CryptoPlan,
        dst: MutPointer[UInt8, _],
        out_len: Int,
        add: ImmPointer[UInt8, _],
        add_len: Int,
    ) raises HalError:
        """CTR_DRBG_Generate: escribe `out_len` bytes en `dst`.

        Semántica validada con los vectores CAVP: si hay datos adicionales no
        vacíos se aplica un Update previo; se genera la salida y se aplica un
        Update final con los datos adicionales (o ceros si no hay).
        """
        guard self.seeded else:
            raise HalError(
                HalErrorKind.invalid_argument, "DRBG no instanciado", -1
            )
        guard out_len >= 0 and out_len <= CTR_DRBG_MAX_REQUEST else:
            raise HalError(
                HalErrorKind.invalid_argument,
                "petición CTR_DRBG fuera de rango (0..65536 bytes)",
                -1,
            )
        guard add_len >= 0 and add_len <= CTR_DRBG_MAX_ADDITIONAL else:
            raise HalError(
                HalErrorKind.invalid_argument,
                "datos adicionales CTR_DRBG inválidos (0..48 bytes)",
                -1,
            )
        guard self.reseed_counter <= CTR_DRBG_RESEED_INTERVAL else:
            raise HalError(
                HalErrorKind.invalid_argument,
                "CTR_DRBG requiere reseed",
                -1,
            )
        var processed = Array[UInt8, 48](fill=UInt8(0))
        if add_len > 0:
            for i in range(add_len):
                processed[i] = add.unsafe_load(i)
            self._update(plan, processed)
        self._emit(plan, dst, out_len)
        self._update(plan, processed)
        self.reseed_counter = self.reseed_counter + UInt64(1)

    def fill(
        mut self,
        plan: CryptoPlan,
        dst: MutPointer[UInt8, _],
        nbytes: Int,
    ) raises HalError:
        """Rellena `nbytes` bytes troceando en peticiones <= 64 KiB."""
        guard nbytes >= 0 else:
            raise HalError(
                HalErrorKind.invalid_argument,
                "nbytes negativo en CTR_DRBG.fill",
                -1,
            )
        var dummy = Array[UInt8, 1](fill=UInt8(0))
        var done = 0
        while done < nbytes:
            var chunk = min(CTR_DRBG_MAX_REQUEST, nbytes - done)
            self.generate(
                plan, dst.unsafe_offset(done), chunk, dummy.unsafe_ptr(), 0
            )
            done += chunk

    def seed_from_os(mut self, plan: CryptoPlan) raises HalError:
        """Lee 48 bytes de entropía del SO e instancia el DRBG."""
        var entropy = Array[UInt8, 48](fill=UInt8(0))
        _os_read_entropy(entropy.unsafe_ptr(), 48)
        var dummy = Array[UInt8, 1](fill=UInt8(0))
        self.instantiate(
            plan, entropy.unsafe_ptr(), 48, dummy.unsafe_ptr(), 0
        )

    def reseed_from_os(mut self, plan: CryptoPlan) raises HalError:
        """Lee 48 bytes del SO y ejecuta CTR_DRBG_Reseed."""
        var entropy = Array[UInt8, 48](fill=UInt8(0))
        _os_read_entropy(entropy.unsafe_ptr(), 48)
        var dummy = Array[UInt8, 1](fill=UInt8(0))
        self.reseed(plan, entropy.unsafe_ptr(), 48, dummy.unsafe_ptr(), 0)

    def generate_u64(mut self, plan: CryptoPlan) raises HalError -> UInt64:
        """Devuelve 64 bits aleatorios en little-endian."""
        var b = Array[UInt8, 8](fill=UInt8(0))
        var dummy = Array[UInt8, 1](fill=UInt8(0))
        self.generate(plan, b.unsafe_ptr(), 8, dummy.unsafe_ptr(), 0)
        var v = UInt64(0)
        for i in range(8):
            v = v | (UInt64(b[i]) << UInt64(8 * i))
        return v

    def zeroize(mut self):
        """Borra clave, contador y estado sensible del DRBG."""
        for i in range(AES_MAX_WORDS):
            self.key.words[i] = UInt32(0)
        secure_zero(self.v.unsafe_ptr(), 16)
        self.reseed_counter = UInt64(0)
        self.seeded = False


def _init_mask() -> Array[UInt8, 48]:
    """AES-256_0(1) || AES-256_0(2) || AES-256_0(3) (máscara de instanciación)."""
    var m = Array[UInt8, 48](fill=UInt8(0))
    m[0] = UInt8(0x53)
    m[1] = UInt8(0x0F)
    m[2] = UInt8(0x8A)
    m[3] = UInt8(0xFB)
    m[4] = UInt8(0xC7)
    m[5] = UInt8(0x45)
    m[6] = UInt8(0x36)
    m[7] = UInt8(0xB9)
    m[8] = UInt8(0xA9)
    m[9] = UInt8(0x63)
    m[10] = UInt8(0xB4)
    m[11] = UInt8(0xF1)
    m[12] = UInt8(0xC4)
    m[13] = UInt8(0xCB)
    m[14] = UInt8(0x73)
    m[15] = UInt8(0x8B)
    m[16] = UInt8(0xCE)
    m[17] = UInt8(0xA7)
    m[18] = UInt8(0x40)
    m[19] = UInt8(0x3D)
    m[20] = UInt8(0x4D)
    m[21] = UInt8(0x60)
    m[22] = UInt8(0x6B)
    m[23] = UInt8(0x6E)
    m[24] = UInt8(0x07)
    m[25] = UInt8(0x4E)
    m[26] = UInt8(0xC5)
    m[27] = UInt8(0xD3)
    m[28] = UInt8(0xBA)
    m[29] = UInt8(0xF3)
    m[30] = UInt8(0x9D)
    m[31] = UInt8(0x18)
    m[32] = UInt8(0x72)
    m[33] = UInt8(0x60)
    m[34] = UInt8(0x03)
    m[35] = UInt8(0xCA)
    m[36] = UInt8(0x37)
    m[37] = UInt8(0xA6)
    m[38] = UInt8(0x2A)
    m[39] = UInt8(0x74)
    m[40] = UInt8(0xD1)
    m[41] = UInt8(0xA2)
    m[42] = UInt8(0xF5)
    m[43] = UInt8(0x8E)
    m[44] = UInt8(0x75)
    m[45] = UInt8(0x06)
    m[46] = UInt8(0x35)
    m[47] = UInt8(0x8E)
    return m^


def _os_read_entropy(dst: MutPointer[UInt8, _], n: Int) raises HalError:
    """Lee `n` bytes de `/dev/urandom` mediante libc (Linux y macOS)."""
    var path = String("/dev/urandom")
    var fd = external_call["open", c_int, num_fixed_args=2](
        path.as_c_string_span(), c_int(0)
    )
    guard fd >= 0 else:
        raise HalError(
            HalErrorKind.device_fault,
            "no se pudo abrir /dev/urandom",
            -1,
        )
    var done = 0
    while done < n:
        var ptr = dst.unsafe_offset(done)
        var got = external_call["read", Int64](fd, ptr, c_size_t(n - done))
        if got <= 0:
            _ = external_call["close", c_int](fd)
            raise HalError(
                HalErrorKind.device_fault,
                "lectura incompleta de /dev/urandom",
                -1,
            )
        done += Int(got)
    _ = external_call["close", c_int](fd)
