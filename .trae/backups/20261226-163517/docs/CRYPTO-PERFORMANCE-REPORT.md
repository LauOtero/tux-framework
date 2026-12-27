# Informe de rendimiento criptográfico (AES/VAES, SHA-2, HMAC y CSPRNG)

Comparativa de las rutas **hardware** y **software** del subsistema
`src/tux_framework/crypto/` y de la detección extendida `src/tux_framework/sys/hwcaps.mojo`,
junto con la metodología de medida, la validación funcional, las pruebas
estadísticas del CSPRNG y el alcance multiplataforma. La criptografía vive en
el componente nativo `tux-framework` (no requiere `tux_framework_gpu`); la fachada Tier 0 se
expone en `src/tux_framework/api/hal.mojo` y el detalle funcional en
`docs/MANUAL-FUNCIONALIDADES-tux-framework.md` §22.65.

## 1. Entorno y metodología

- **Host de medida:** AMD Ryzen 7 4800H (Zen 2, AES-NI/PCLMUL/AVX2/SHA-NI),
  Linux x86_64, Mojo 1.3.0 / MAX 26.8. Host compartido (ruido de fondo y
  escalado de frecuencia variable).
- **Benchmark:** `tests/benchmark/bench_crypto.mojo`.
- **Muestra:** por operación se ejecutan `trials = 7..11` lotes de `reps`
  repeticiones; se reporta mínimo, mediana y p99. Los ciclos corresponden al
  contador TSC (`llvm.readcyclecounter`), por lo que la conversión a ciclos de
  núcleo puede variar con la frecuencia; se usan para comparación relativa y
  bytes/ciclo.
- **Rutas activas en el host:** `Runtime.discover()` detectó
  `CryptoBackend.x86_aesni`, `has_vaes = False`, `has_vpclmulqdq = False`
  (la CPU no declara VAES/VPCLMULQDQ). La ruta SHA-NI se midió en una segunda
  ejecución compilada con `-Dsha_ni=true --target-features=+sha`, que activa
  `ShaPath.sha_ni` (el host declara `sha_ni`).
- **Reproducción:**
  ```bash
  pixi run mojo run -I src/tux_framework_common -I src -I . tests/benchmark/bench_crypto.mojo
  pixi run mojo run -I src/tux_framework_common -I src -I . \
    -Dsha_ni=true --target-features=+sha \
    tests/benchmark/bench_crypto.mojo
  # o la matriz completa
  pixi run bench
  ```

## 2. Resultados medidos (mediana por operación)

Leyenda: `soft` = ruta software constante-tiempo; `hw` = AES-NI / SHA-NI;
`speedup` = `ns_med(soft) / ns_med(hw)`.

### 2.1. Bloque AES-128 (16 B)

| Operación | Ruta | ns/op | ciclos TSC/op | GB/s | B/ciclo | speedup |
|---|---|---:|---:|---:|---:|---:|
| `encrypt_block` | soft | 5 364,52 | 15 526,9 | 0,0030 | 0,0010 | — |
| `encrypt_block` | hw | **7,81** | **21,5** | 2,049 | 0,746 | **687×** |
| `decrypt_block` | soft | 5 338,27 | 15 445,1 | 0,0030 | 0,0010 | — |
| `decrypt_block` | hw | **7,11** | **19,4** | 2,250 | 0,823 | **751×** |

### 2.2. Modos de operación (AES-128, multibloque)

| Operación / n | Ruta | ns/op | GB/s | B/ciclo | speedup |
|---|---|---:|---:|---:|---:|
| CTR / 64 B | soft | 20 463,77 | 0,0031 | 0,0011 | — |
| CTR / 64 B | hw | **120,08** | 0,533 | 0,184 | **170×** |
| CBC enc / 64 B | soft | 20 440,35 | 0,0031 | 0,0011 | — |
| CBC enc / 64 B | hw | **145,14** | 0,441 | 0,152 | **141×** |
| GCM enc / 64 B | soft | 33 203,11 | 0,0019 | 0,0007 | — |
| GCM enc / 64 B | hw | **681,13** | 0,094 | 0,032 | **49×** |
| GCM dec / 64 B | soft | 36 122,62 | 0,0018 | 0,0006 | — |
| GCM dec / 64 B | hw | **572,73** | 0,112 | 0,039 | **63×** |
| CTR / 1 024 B | soft | 327 204,34 | 0,0031 | 0,0011 | — |
| CTR / 1 024 B | hw | **1 351,27** | 0,758 | 0,262 | **242×** |
| CBC enc / 1 024 B | soft | 325 181,67 | 0,0031 | 0,0011 | — |
| CBC enc / 1 024 B | hw | **2 011,41** | 0,509 | 0,176 | **162×** |
| GCM enc / 1 024 B | soft | 360 012,95 | 0,0028 | 0,0010 | — |
| GCM enc / 1 024 B | hw | **3 254,98** | 0,315 | 0,109 | **111×** |
| GCM dec / 1 024 B | soft | 401 432,83 | 0,0025 | 0,0009 | — |
| GCM dec / 1 024 B | hw | **3 013,44** | 0,340 | 0,117 | **133×** |
| CTR / 16 KiB | soft | 5 204 530,00 | 0,0031 | 0,0011 | — |
| CTR / 16 KiB | hw | **21 380,00** | **0,766** | 0,265 | **243×** |
| CBC enc / 16 KiB | soft | 5 206 393,00 | 0,0031 | 0,0011 | — |
| CBC enc / 16 KiB | hw | **31 900,00** | 0,514 | 0,178 | **163×** |
| GCM enc / 16 KiB | soft | 5 541 819,00 | 0,0030 | 0,0010 | — |
| GCM enc / 16 KiB | hw | **42 239,00** | **0,388** | 0,134 | **131×** |
| GCM dec / 16 KiB | soft | 6 210 269,00 | 0,0026 | 0,0009 | — |
| GCM dec / 16 KiB | hw | **41 979,00** | **0,390** | 0,135 | **148×** |
| AES-256 GCM enc / 1 024 B | soft | 521 520,06 | 0,0020 | 0,0007 | — |
| AES-256 GCM enc / 1 024 B | hw | **3 344,53** | 0,306 | 0,106 | **156×** |

### 2.3. SHA-2, HMAC y CSPRNG (16 KiB / 1 KiB)

| Operación | Ruta | ns/op | GB/s | B/ciclo | speedup |
|---|---|---:|---:|---:|---:|
| SHA-256 (16 KiB) | soft | 76 673,25 | 0,214 | 0,074 | — |
| SHA-256 (16 KiB) | **SHA-NI** | **11 539,00** | **1,420** | **0,491** | **6,64×** |
| SHA-384 (16 KiB) | soft | 48 663,25 | 0,337 | 0,116 | — |
| SHA-512 (16 KiB) | soft | 48 728,50 | 0,336 | 0,116 | — |
| HMAC-SHA256 (16 KiB) | soft | 77 893,00 | 0,211 | 0,073 | — |
| HMAC-SHA256 (16 KiB) | **SHA-NI** | **11 864,50** | **1,381** | **0,478** | **6,57×** |
| CSPRNG CTR_DRBG (1 024 B) | soft | 558 153,63 | 0,0018 | 0,0006 | — |
| CSPRNG CTR_DRBG (1 024 B) | **AES-NI** | **7 021,88** | **0,146** | **0,050** | **79,5×** |

Notas:

- **SHA-NI** ejecuta 64 rondas por bloque mediante `sha256rnds2/msg1/msg2`. La
  carga del bloque usa `PSHUFB` de 128 bits en lugar de YMM de 256 bits: mezclar
  AVX-256 con instrucciones SHA-NI (solo SSE) provocaba una penalización de
  transición de estado que reducía el rendimiento >10× en builds con AVX2.
- **SHA-384/512** solo tienen ruta software; ~0,336 GB/s en este host.
- **CTR_DRBG** realiza dos `CTR_DRBG_Update` (3 bloques AES-256 cada uno) por
  petición además de generar los bloques de salida; de ahí que su throughput
  (0,146 GB/s) sea menor que AES-CTR puro.
- **VAES 256**: el host no declara `vaes`, por lo que no hay medida de
  ejecución. La compilación con `--target-cpu=x86-64-v3 --target-features=+vaes
  -Dvaes=true` emite `vaesenc/vaesenclast/vaesdec/vaesdeclast` sobre `%ymm`
  (24 instrucciones en el programa de prueba, 4 cadenas de 2 bloques) y las
  pruebas de compuerta verifican que `CryptoPlan` no selecciona `x86_vaes` si
  `CapabilitySet.VAES` no está presente.

### 2.4. Observaciones

- **Aceleración hardware AES:** 49×–751× sobre la ruta software. CTR converge
  a ~0,77 GB/s en 16 KiB con 4 bloques en vuelo (4 cadenas AES-NI que reutilizan
  cada clave de ronda por grupo); con VAES se procesan 8 bloques en 4 cadenas de
  256 bits (2 bloques por instrucción).
- **CBC:** la dependencia serial `C_{i+1}=E(C_i⊕P_{i+1})` impide paralelizar el
  cifrado; ~0,51 GB/s es el límite del escalonamiento por bloque con AES-NI.
  El descifrado CBC procesa 4 bloques en paralelo.
- **GCM:** el coste añade GHASH (CLMUL hardware). A 16 KiB, GCM ≈ 0,39 GB/s
  frente a 0,77 GB/s de CTR; GHASH es dominante en mensajes largos.
- **Tamaños pequeños:** el coste fijo de GHASH (cálculo de H, J0, etiqueta)
  explica que GCM a 64 B sea ~0,10 GB/s.
- **Ruta software AES:** ~5,3 µs por bloque y ~3 MB/s en modos. Es el precio de
  una S-box bitsliced **sin tablas dependientes de secretos**; está pensada para
  CPUs sin aceleración nativa y como referencia endurecida.
- **p99:** en el host compartido se observaron picos aislados (p. ej. CTR 16 KiB
  med 21,38 µs, p99 35,96 µs). En SHA-NI 16 KiB: min 11,54 µs / med 11,54 µs /
  p99 14,22 µs. Los mínimos y medianas son estables.

## 3. Determinismo temporal (canal lateral)

Medido con `tests/constant_time/test_crypto_ct.mojo` (dos contenidos alternados
por ronda para eliminar sesgos de frecuencia/caché):

| Prueba | min (patrón A / B) | mediana (A / B) | Resultado |
|---|---|---|---|
| AES software (S-box bitsliced) | 105 727 / 105 717 ns | 106 569 / 106 559 ns | Diferencia < 0,03 % |
| AES-GCM fallo de tag en byte 0 vs byte 15 | 89 256 / 89 256 ns | 89 537 / 89 567 ns | Diferencia < 0,05 % |
| SHA-256 software (contenido nulo vs pseudoaleatorio) | 5 299 / 5 300 ns | 5 310 / 5 310 ns | Diferencia < 0,02 % |

En entorno aislado (`taskset -c 0`, prioridad en tiempo real) el criterio
estricto `p99 − p50 < 1 %` es aplicable; en host compartido la prueba valida la
independencia del contenido por mínimo/mediana y reporta p99.

Los contadores CTR/GCM (`_inc_ctr128`, `_inc32`) y el estado secreto V del
CTR_DRBG (`_inc_v`) se incrementan por palabras de 64 bits **sin ramas ni
salida temprana**. La comparación de etiquetas GCM recorre siempre `tag_len`
bytes. No se usan tablas indexadas por secretos en ninguna ruta software.

## 4. Validación funcional y estadística

| Suite | Cobertura | Resultado |
|---|---|---|
| `tests/kat/test_aes_kat.mojo` | S-box/InvS-box (256 valores), AES-128/192/256 FIPS-197, SP 800-38A CTR/CBC, SP 800-38D GCM TC1..TC4, GHASH, autoprueba | 11/11 |
| `tests/kat/test_sha_kat.mojo` | SHA-256/384/512 FIPS 180-4, HMAC-SHA256/512 RFC 4231 (incl. clave > bloque), streaming; planes software y SHA-NI | 5/5 |
| `tests/kat/test_drbg_kat.mojo` | CTR_DRBG AES-256 no-df: vectores CAVP KAT1/KAT2/KAT3 (plans soft/hw), semilla del SO, troceado >64 KiB, errores y zeroize | 4/4 |
| `tests/unit/test_crypto_engine.mojo` | Validación, fronteras, diferencial soft vs hw (incl. ruta de 2/4/8 bloques), manipulación tag/ct/AAD, IV general, AES-192/256, higiene | 12/12 |
| `tests/unit/test_hwcaps.mojo` | Parsers x86/macOS/ARM/RISC-V con aislamiento de tokens, coherencia de compuertas `-Dvaes`/`-Dsha_ni`, bits distintos | 7/7 |
| `tests/unit/test_csprng_stats.mojo` | Monobit, runs, frecuencia por bloques, chi-cuadrado de bytes y pares, determinismo soft/hw y unicidad | 5/5 |
| `tests/constant_time/test_crypto_ct.mojo` | Independencia de contenido AES software, SHA-256 software y comparación de tags | 3/3 |
| `tests/integration/test_crypto_api.mojo` | Fachada Tier 0 AES, plan congelado, self-test, diagnóstico | 5/5 |
| `tests/integration/test_crypto_ext_api.mojo` | Fachada SHA/HMAC/CSPRNG, `Csprng`, errores de longitud, `has_vaes`/`has_sha_hw`, línea `sha=` | 4/4 |

**Pruebas estadísticas del CSPRNG** (flujo de 2¹⁹ bits = 64 KiB con semilla fija
para reproducibilidad, más arranque desde `/dev/urandom`):

- Frecuencia de bits (monobit): |2·unos − N| < 5·√N.
- Carreras (runs): transiciones dentro de ±6σ.
- Frecuencia por bloques de 2048 bits: desviación máxima acotada.
- Chi-cuadrado de uniformidad de 256 bytes y de pares de bits adyacentes.
- Coherencia bit a bit entre los planes software y hardware con la misma
  semilla (valida AES software vs AES-NI a través del DRBG).

## 5. Alcance multiplataforma

Validado en este entorno (x86_64 Linux con AES-NI/SHA-NI) mediante ejecución
real de todas las suites y benchmarks (53 suites en verde). Para las demás
arquitecturas objetivo se verificó la **emisión de instrucciones** con
compilación cruzada (`--emit asm`/`--emit llvm`) sobre `t_cross.mojo`:

| Objetivo / flags | Instrucciones emitidas | Resultado |
|---|---|---|
| `x86-64` genérico | sin `aesni`/`vaes`/`sha256rnds2` (0 refs) | Fallback software |
| x86 `+sha -Dsha_ni=true` | 32 `sha256rnds2` | Ruta SHA-NI |
| x86 `x86-64-v3 +vaes -Dvaes=true` | 24 `vaesenc/vaesdec/...` sobre `%ymm` | Ruta VAES 256 |
| `aarch64-unknown-linux-gnu +aes` | `aese/aesd` + `pmull` | ARM Crypto |
| `arm64-apple-macos14 +aes` | `aese/aesd` + `pmull` | ARM Crypto (macOS) |
| `riscv64-unknown-linux-gnu +zkne,+zknd` | `aes64es/aes64ds/im` | Zkne/Zknd |

La detección en macOS x86 se implementa con `sysctlbyname`
(`machdep.cpu.features` y `machdep.cpu.leaf7_features`); en Apple Silicon se
combinan las extensiones estándar del SoC con `hw.optional.arm.FEAT_SHA512`.
Los parsers puros se validan con fixtures e insumos sintéticos (tokens en
mayúsculas para `sysctl`).

Se recomienda ejecutar las suites `kat`, `unit` y `benchmark` en hardware
ARM64/RISC-V/VAES real para obtener métricas propias de cada microarquitectura.

## 6. Límites conocidos y decisiones

- **VAES (256 bits):** Mojo 1.3 no expone un predicado de característica para
  `vaes`; se usa la doble compuerta `-Dvaes=true` + `--target-features=+vaes`
  y `CapabilitySet.VAES`. `Runtime.discover()` solo selecciona
  `CryptoBackend.x86_vaes` si el binario lo compiló y la CPU lo declara. No hay
  medida en este host (sin VAES); la emisión y la compuerta están verificadas.
- **SHA-NI + AVX2:** las instrucciones SHA-NI son SSE legacy; si LLVM genera
  operaciones YMM de 256 bits en la misma función, la penalización de transición
  degrada el rendimiento. Por eso `_load_be_vec4` usa `PSHUFB` de 128 bits.
- **VPCLMULQDQ:** se detecta (`CapabilitySet.VPCLMUL`, bit 23) y se expone
  `has_vpclmulqdq(rt)`; GHASH mantiene la ruta `PCLMULQDQ`/`PMULL` de 128 bits
  y el respaldo software. No se usa `pclmulqdq.256` porque el host de desarrollo
  no permite validar su semántica en ejecución.
- **ARM/RISC-V:** la ruta hardware requiere compilar con `--target-features=+aes`
  (ARM) o `+zkne,+zknd` (RISC-V). En CPUs ARM sin extensión crypto (p. ej.
  BCM2711), la sonda no declara `AES_HW` y se ejecuta software sin `SIGILL`.
- **Ejecución especulativa:** no existe en Mojo una barrera selectiva por dato
  (`lfence`/`ifence`); las rutas evitan tablas dependientes de secretos.
- **Certificación FIPS 140-3:** la implementación cumple el diseño y los KAT de
  los algoritmos aprobados (FIPS-197, FIPS 180-4, SP 800-38A/38D, SP 800-90A),
  pero no es una certificación formal (requiere laboratorio acreditado CMVP).

## 7. Preparación para Structured Async y modo `constant_time`

La criptografía (`src/tux_framework/crypto/`, `tux_framework/crc/`, `tux_framework/sys/hwcaps.mojo`)
no usa corrutinas ni tokens de `async`/`await`; el motor asíncrono determinista
vive confinado en `src/tux_framework/exec/`:

- **Aislamiento de tiempo constante:** `HalExecutor.set_constant_time(True)`
  desactiva la reordenación por prioridad y el park del reactor (FIFO
  determinista por ranura) para pipelines sensibles a canal lateral;
  `tests/constant_time/test_executor_jitter.mojo` valida la estabilidad de
  latencia (`p50`/`p99`/`wcet` con `LatencyHistogram`). Las rutas AES/SHA/
  DRBG/CRC existentes mantienen su independencia de contenido (`test_crypto_ct`,
  `test_crc_engine_ct`, `test_constant_time`).
- **Frontera de estabilidad:** `__async`/`__await` (Mojo 1.3, inestables) solo
  existen en código en `src/tux_framework/exec/coro_ops.mojo` (marcado
  `[FRONTERA DE MIGRACIÓN]`); `exec/executor.mojo` sólo documenta y consume la
  API. `tools/ci/check_traceability.py` (160 rutas) escanea código real
  (ignora docstrings/cadenas/comentarios), bloquea `__async`, `__await`,
  `Coroutine` y los futuros tokens estables `async`/`await` fuera de esos dos
  archivos, exige todos los tokens de `coro_ops.mojo` en/tras la marca de
  frontera, prohíbe sintaxis mixta y rechaza tokens en código de
  `executor.mojo`.
- **Migración futura sin impacto criptográfico:** la herramienta
  `python3 tools/ci/migrate_async_tokens.py --to-stable` sustituye
  `__async`→`async` y `__await`→`await` únicamente en código (admite
  `--to-unstable`, `--check --to-stable`, `--dry-run` y `--root` para pruebas;
  ida/vuelta verificada). Cuando `async`/`await` sean estables bastará
  ejecutarla (y, si el ABI lo permite, retirar la codificación escalar
  `event_word`/`Int`), actualizar la allowlist de `check_traceability.py` y
  revalidar las 53 suites, los 3 modos, el cross-compile y `bench_async`.
  Ninguna API de AES/VAES/GHASH/SHA/HMAC/DRBG/CRC cambia; `test_executor`,
  `test_async`, `test_executor_jitter` y `bench_async` son el contrato de
  regresión.
