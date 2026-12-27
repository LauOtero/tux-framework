# Guía de integración criptográfica (AES, VAES, SHA y CSPRNG)

tux-framework incorpora un subsistema criptográfico multiplataforma (`src/tux_framework/crypto/`)
que selecciona automáticamente la ruta de ejecución más eficiente disponible
en la CPU detectada, mantiene compatibilidad binaria entre generaciones de
procesadores y degrada a implementaciones software de tiempo constante
endurecidas cuando no existe aceleración nativa.

## 1. Arquitectura

| Módulo | Responsabilidad |
|---|---|
| `sys/hwcaps.mojo` | Detección extendida Linux/macOS: predicados de compilación (`has_vaes`, `has_vpclmulqdq`, `has_sha_ni`) y sondeo (`/proc/cpuinfo`, `sysctl` vía FFI). |
| `crypto/params.mojo` | Tipos cerrados (`CipherAlg`, `CipherMode`), `AesKey` (claves de ronda), `aes_zeroize`, `secure_zero`. |
| `crypto/aes_soft.mojo` | AES software constante-tiempo: S-box **bitsliced sin tablas indexadas por secretos** (inverso GF(2⁸) + afin), MixColumns con `xtime`, horario de claves, cifrado/descifrado de bloque. |
| `crypto/aes_hw.mojo` | Backends nativos con compuerta de compilación: x86 **AES-NI** y **VAES 256** (2 bloques/instrucción, 4 cadenas), ARM64 **Cryptography Extensions**, RISC-V **Zkne/Zknd**. |
| `crypto/ghash.mojo` | GHASH en GF(2¹²⁸) con CLMUL/PMULL (x86 `PCLMULQDQ`, ARM `PMULL`) y respaldo software sin ramas. |
| `crypto/sha.mojo` | SHA-256/384/512 (FIPS 180-4) y HMAC (RFC 2104): software portable y SHA-256 **SHA-NI** (x86). |
| `crypto/drbg.mojo` | CSPRNG **CTR_DRBG AES-256** (NIST SP 800-90A §10.2.1, no-df) con entropía de `/dev/urandom`. |
| `crypto/engine.mojo` | `CryptoPlan`, despacho de bloque/multibloque, modos ECB/CTR/CBC/GCM, comparación de etiqueta en tiempo constante y autoprueba KAT (`crypto_self_test`). |
| `api/hal.mojo` | Fachada Tier 0: `aes_*`, `sha256/384/512`, `hmac_sha256/512`, `random_bytes`, `Csprng`, `crypto_backend`, `sha_backend`, `has_aes_hw`, `has_sha_hw`, `has_vaes`, `has_vpclmulqdq`, `crypto_self_test`. |

## 2. Detección y plan de ejecución

La detección se realiza **una sola vez** en `Runtime.discover()` y se congela
en `Runtime.crypto` (`CryptoPlan`) y `Runtime.sha` (`ShaPlan`):

| Plataforma | Detección de capacidad | Ruta hardware | Respaldo |
|---|---|---|---|
| x86_64 Linux | `/proc/cpuinfo` (`aes`, `vaes`, `vpclmulqdq`, `sha_ni`, `sha512`, `pclmulqdq`) | AES-NI/VAES, SHA-NI (`CapabilitySet.*`) | Software |
| x86_64 macOS | `sysctl machdep.cpu.features` y `leaf7_features` vía `sysctlbyname` (FFI) | AES-NI/VAES, SHA-NI | Software |
| ARM64 Linux | `/proc/cpuinfo` `Features: ... aes pmull sha2 sha512` + Device Tree | ARM Crypto (`aese/aesd/aesmc/aesimc`) | Software |
| Apple Silicon (macOS) | Regla DT `apple,` + `hw.optional.arm.FEAT_SHA512` vía `sysctl` | ARM Crypto | Software |
| RISC-V 64 | `isa`/`cpuinfo` con `zkne` **y** `zknd`, `zknh`, `rv64gcv` | `aes64es/aes64esm/aes64ds/aes64im` | Software |

`sys/hwcaps.mojo` extiende las bibliotecas de información del sistema con las
capacidades que `CompilationTarget` (Mojo 1.3) no reconoce: `VAES` (bit 21),
`VPCLMUL` (bit 23), `SHA512_HW` (bit 28), además de `AES_HW` (20) y `SHA_HW`
(22). Ofrece predicados con la misma forma que `CompilationTarget`:
`has_vaes()`, `has_vpclmulqdq()`, `has_sha_ni()`.

**Compuerta doble.** Las instrucciones nativas se emiten solo si se cumplen
dos condiciones: la característica está en el objetivo LLVM
(`--target-features=+vaes`, `+sha`, ...) y se activa el define
(`-Dvaes=true`, `-Dsha_ni=true`). En runtime, `CryptoPlan.from_caps`/`ShaPlan`
solo eligen la ruta hardware si `CapabilitySet.VAES`/`SHA_HW` está presente y
el binario la compiló. Un mismo binario funciona en CPUs modernas (ruta
hardware) y antiguas (ruta software).

Compilación cruzada y flags:

```bash
# x86 con SHA-NI (ejecuta la ruta hardware si la CPU declara sha_ni)
mojo run -I src -Dsha_ni=true --target-features=+sha programa.mojo
# x86 con VAES 256 bits (requiere AVX2 en el objetivo)
mojo build -I src --target-cpu=x86-64-v3 --target-features=+vaes \
  -Dvaes=true --emit asm -o out.s programa.mojo
# ARM64 con extensión crypto
mojo build -I src --target-triple=aarch64-unknown-linux-gnu \
  --target-features=+aes --emit asm -o out.s programa.mojo
# Apple Silicon
mojo build -I src --target-triple=arm64-apple-macos14 \
  --target-features=+aes --emit asm -o out.s programa.mojo
# RISC-V 64 con Zkne/Zknd
mojo build -I src --target-triple=riscv64-unknown-linux-gnu \
  --target-features=+zkne,+zknd --emit asm -o out.s programa.mojo
# x86 genérico (fallback software, sin AES-NI/SHA-NI/VAES)
mojo build -I src --target-cpu=x86-64 --emit llvm -o out.ll programa.mojo
```

Los builds genéricos (`--target-cpu=x86-64`, `aarch64` sin `+aes`, `riscv64`
sin `+zkne/+zknd`) eliminan la ruta hardware en compilación y compilan solo la
ruta software. Sin `-Dvaes=true`/`-Dsha_ni=true` los intrínsecos `.256`/SHA-NI
no se materializan aunque el objetivo los soporte.

Nota de rendimiento: en x86 con AVX2 y SHA-NI, la carga de mensaje de SHA-256
usa `PSHUFB` de 128 bits (no YMM de 256 bits) para evitar la penalización de
transición AVX-256 ↔ SSE de las instrucciones `sha256rnds2`.

## 3. API Tier 0

```mojo
import tux_framework.api.hal as hal
from tux_framework.crypto.params import CipherAlg, aes_zeroize, secure_zero

var rt = hal.discover()                    # detecta y congela los planes
print(hal.crypto_backend(rt))              # soft | x86_aesni | x86_vaes | arm_crypto | riscv_zkne
print(hal.has_aes_hw(rt))                  # True si usa hardware AES
print(hal.has_vaes(rt))                    # True si la CPU declara VAES
print(hal.has_vpclmulqdq(rt))              # True si la CPU declara VPCLMULQDQ
print(hal.sha_backend(rt))                 # ShaPath.software | ShaPath.sha_ni
print(hal.has_sha_hw(rt))                  # True si usa SHA-NI
_ = hal.crypto_self_test(rt)               # POST/KAT de arranque
```

### 3.1. Clave expandida

```mojo
var key_bytes: List[UInt8] = [...]         # 16, 24 o 32 bytes
var key = hal.aes_key(CipherAlg.aes_128, key_bytes.unsafe_ptr(), 16)
```

`aes_key` valida la longitud (lanza `HalError(invalid_argument)` si no
coincide) y aplica el horario de claves en tiempo constante. `AesKey` se
reutiliza en todas las operaciones; al terminar:

```mojo
aes_zeroize(key)                           # sobrescribe las claves de ronda
secure_zero(key_bytes.unsafe_ptr(), 16)    # pone a cero búferes sensibles
```

### 3.2. Modos de operación

```mojo
# Cifrado de un bloque (16 B)
hal.aes_encrypt_block(rt, key, src.unsafe_ptr(), dst.unsafe_ptr())
hal.aes_decrypt_block(rt, key, src.unsafe_ptr(), dst.unsafe_ptr())

# ECB (n múltiplo de 16)
hal.aes_ecb_encrypt(rt, key, src.unsafe_ptr(), dst.unsafe_ptr(), 64)
hal.aes_ecb_decrypt(rt, key, src.unsafe_ptr(), dst.unsafe_ptr(), 64)

# CTR (cualquier n; iv = contador inicial de 16 B)
hal.aes_ctr(rt, key, iv.unsafe_ptr(), src.unsafe_ptr(), dst.unsafe_ptr(), n)

# CBC (n múltiplo de 16; iv de 16 B)
hal.aes_cbc_encrypt(rt, key, iv.unsafe_ptr(), src.unsafe_ptr(), dst.unsafe_ptr(), n)
hal.aes_cbc_decrypt(rt, key, iv.unsafe_ptr(), src.unsafe_ptr(), dst.unsafe_ptr(), n)
```

### 3.3. AES-GCM (cifrado autenticado, SP 800-38D)

```mojo
var tag = List[UInt8](length=16, fill=0)
hal.aes_gcm_encrypt(
    rt, key,
    iv.unsafe_ptr(), iv_len,          # IV de 12 B (ruta rápida J0) o general
    aad.unsafe_ptr(), aad_len,        # datos autenticados no cifrados
    pt.unsafe_ptr(), pt_len,
    ct.unsafe_ptr(),
    tag.unsafe_ptr(), 16,             # longitud de etiqueta 4..16 B
)

var ok = hal.aes_gcm_decrypt(
    rt, key,
    iv.unsafe_ptr(), iv_len,
    aad.unsafe_ptr(), aad_len,
    ct.unsafe_ptr(), ct_len,
    pt_out.unsafe_ptr(),
    tag.unsafe_ptr(), 16,
)                                      # False si la etiqueta no es válida
```

`aes_gcm_decrypt` **verifica la etiqueta antes de escribir `dst`**; si falla,
devuelve `False` sin liberar texto plano no autenticado. La comparación recorre
siempre `tag_len` bytes (sin cortocircuito).

### 3.4. SHA-2 y HMAC

```mojo
var msg = List[UInt8](length=n, fill=0)
var digest = List[UInt8](length=64, fill=0)

hal.sha256(rt, msg.unsafe_ptr(), n, digest.unsafe_ptr())   # 32 bytes
hal.sha384(rt, msg.unsafe_ptr(), n, digest.unsafe_ptr())   # 48 bytes
hal.sha512(rt, msg.unsafe_ptr(), n, digest.unsafe_ptr())   # 64 bytes

var key = List[UInt8](length=32, fill=0)
hal.hmac_sha256(rt, key.unsafe_ptr(), 32,
                msg.unsafe_ptr(), n, digest.unsafe_ptr())   # 32 bytes
hal.hmac_sha512(rt, key.unsafe_ptr(), 32,
                msg.unsafe_ptr(), n, digest.unsafe_ptr())   # 64 bytes
```

- SHA-256 usa SHA-NI cuando el binario se compila con `-Dsha_ni=true
  --target-features=+sha` y la CPU declara `CapabilitySet.SHA_HW`; en otro caso
  usa la ruta software portable.
- SHA-384/512 solo tienen ruta software optimizada (sin tablas dependientes de
  datos); sus KAT están validados contra FIPS 180-4.
- Para datos incrementales en la API Tier 1: `Sha256.init()` / `update(plan, src, n)`
  / `finish(plan, dst)` y `Sha512.init()` / `init_384()` / `update(src, n)` /
  `finish(dst)`.

### 3.5. CSPRNG (CTR_DRBG AES-256, SP 800-90A)

```mojo
var rnd = List[UInt8](length=32, fill=0)
hal.random_bytes(rt, rnd.unsafe_ptr(), 32)   # siembra del SO en cada llamada

var rng = hal.Csprng.init(rt)                # generador reutilizable
var buf = List[UInt8](length=256, fill=0)
rng.fill(rt, buf.unsafe_ptr(), 256)
var u = rng.next_u64(rt)
rng.reseed(rt)                               # renueva entropía del SO
rng.fill(rt, buf.unsafe_ptr(), 16)
rng.zeroize()                                # borra clave y estado
```

- Implementa CTR_DRBG con AES-256 y **sin función de derivación** (seedlen
  48 bytes), validado contra los vectores CAVP (240/240 AES-256 no-df).
- La entropía se lee de `/dev/urandom` mediante libc (`open/read/close`), sin
  asignación dinámica; cada petición se limita a 64 KiB y `fill` trocea.
- La variación de V es por palabras de 64 bits sin ramas (tiempo independiente
  del estado secreto).

### 3.6. Errores

Todas las operaciones lanzan `HalError`:

| `HalErrorKind` | Causa |
|---|---|
| `invalid_argument` | Longitud de clave incorrecta, `n` no múltiplo de 16 en ECB/CBC, `n`/`aad_len`/`key_len`/`msg_len` negativos, `iv_len == 0`, `tag_len` fuera de 4..16, petición DRBG > 64 KiB o sin instanciar. |
| `kat_failed` | Fallo de la autoprueba `crypto_self_test(rt)`. |

## 4. Autoprueba de integridad (estilo POST FIPS)

`hal.crypto_self_test(rt)` verifica al arranque:

1. S-box bitsliced en valores conocidos (`0x00`, `0x53`, `0xFF`).
2. Vector FIPS-197 AES-128 completo (cifrado y descifrado software).
3. KAT SP 800-38D Test Case 1 de AES-GCM.
4. Si `rt` eligió ruta hardware, valida el vector FIPS-197 en esa ruta.

Ante cualquier discrepancia lanza `HalError(kat_failed)`. Se recomienda
invocarlo una vez al inicio de la aplicación si va a usar criptografía.

## 5. Protección de canal lateral y gestión de claves

- **Software:** la S-box se evalúa algebraicamente sobre 8 planos de bits
  (inverso GF(2⁸) + afin) sin tablas indexadas por secretos ni ramas
  dependientes del dato; `MixColumns`/`InvMixColumns` usan `xtime` con
  máscaras aritméticas.
- **Hardware:** AES-NI, VAES, ARM Crypto, RISC-V Zkne/Zknd y SHA-NI tienen
  latencia independiente del dato (recomendación arquitectónica).
- **SHA software:** rondas sin ramas y agenda circular de 16 palabras; no hay
  tablas indexadas por mensaje/clave.
- **DRBG:** incremento de V por palabras de 64 bits sin ramas; clave y V se
  borran con `zeroize()`.
- **GHASH:** la multiplicación GF(2¹²⁸) es fija (CLMUL/PMULL o bucle de 64 bits
  con máscaras), sin ramas por contenido.
- **Etiquetas:** comparación en tiempo constante; `secure_zero`/`aes_zeroize`
  para higiene de secretos.
- **Ejecución especulativa:** no existe en Mojo una barrera de especulación
  (`lfence`/`ifence`) selectiva por dato; las rutas evitan tablas dependientes
  de secretos (mitigación principal de canal de caché) y se documenta esta
  limitación residual.

## 6. Alcance respecto a FIPS 140-3

La implementación sigue los algoritmos aprobados de FIPS-197 (AES), NIST SP
800-38A/38D (modos y GCM), incluye KAT de arranque y protección de canal
lateral. **Conformidad de diseño** no equivale a **certificación formal FIPS
140-3**, que requiere validación por un laboratorio acreditado (CMVP) y
procedimientos operativos fuera del alcance de una biblioteca.

## 7. Pruebas y rendimiento

```bash
pixi run mojo run -I src -I . tests/kat/test_aes_kat.mojo
pixi run mojo run -I src -I . tests/kat/test_sha_kat.mojo
pixi run mojo run -I src -I . tests/kat/test_drbg_kat.mojo
pixi run mojo run -I src -I . tests/unit/test_crypto_engine.mojo
pixi run mojo run -I src -I . tests/unit/test_hwcaps.mojo
pixi run mojo run -I src -I . tests/unit/test_csprng_stats.mojo
pixi run mojo run -I src -I . tests/constant_time/test_crypto_ct.mojo
pixi run mojo run -I src -I . tests/integration/test_crypto_api.mojo
pixi run mojo run -I src -I . tests/integration/test_crypto_ext_api.mojo
pixi run mojo run -I src -I . tests/benchmark/bench_crypto.mojo
# Rutas hardware SHA-NI (requiere CPU con sha_ni)
pixi run mojo run -I src -I . -Dsha_ni=true --target-features=+sha \
  tests/kat/test_sha_kat.mojo
pixi run mojo run -I src -I . -Dsha_ni=true --target-features=+sha \
  tests/benchmark/bench_crypto.mojo
```

Resultados comparativos en [docs/CRYPTO-PERFORMANCE-REPORT.md](../CRYPTO-PERFORMANCE-REPORT.md).
