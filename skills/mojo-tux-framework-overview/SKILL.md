---
name: mojo-tux-framework-overview
description: Mapa y arquitectura de tux-framework 0.1.0 (componentes tux-framework, tux_framework_common, tux_framework_gpu), modos de uso, flujo discover-diagnose-execute y ubicacion de codigo. Usala al orientarte, ubicar archivos o entender el proyecto.
---

# tux-framework — Arquitectura y mapa del proyecto

tux-framework es la capa de abstracción de hardware heterogéneo del subsistema
`tux-framework`: Mojo 1.3 + MAX 26.8, Linux/macOS, arquitecturas `x86_64`, `ARM64`
(Linux y Apple Silicon), `RISC-V 64` y `LoongArch64` (+ GPU MAX
`nvidia`/`amd`/`apple`). Está separado en **tres componentes con dependencias
acíclicas**.

## Componentes, raíces e include paths

| Componente | Carpeta | `-I` | Paquetes importables | Dependencias |
|---|---|---|---|---|
| Común (runtime-agnóstico) | `src/tux_framework_common/` | `-I src/tux_framework_common` | `contracts`, `memory`, `integrity` | solo `std.*` |
| HAL Mojo nativo | `src/tux_framework/` | `-I src` | `tux-framework.*` | `tux_framework_common` |
| MAX/GPU/inferencia | `src/tux_framework_gpu/` | `-I src/tux_framework_gpu` | `runtime`, `kernels`, `operators`, `inference`, `facade` | `max.*`, `tux_framework_common` |

- `tux_framework_gpu` **nunca** importa `tux-framework`; `tux-framework`/`tux_framework_common` **nunca**
  importan `max.*`.
- Cada componente tiene `BUILD.toml` (manifiesto de paquetes) y `__init__.mojo`
  (solo re-exports).
- Modos de uso:
  - **Mojo-only:** `-I src/tux_framework_common -I src` (sin MAX).
  - **MAX-only:** `-I src/tux_framework_common -I src/tux_framework_gpu` (sin `tux-framework`).
  - **Combinado:** `-I src/tux_framework_common -I src/tux_framework_gpu -I src -I .`
    (`GpuSession` inyectada en `tux_framework.api.hal`; `-I .` para `plugins/`).
- `pixi run test-modes` valida estáticamente la dirección de dependencias y los
  tres modos con `tests/modes/test_{mojo_only,max_only,combined}.mojo`.

## Mapa de capas y módulos

### `src/tux_framework_common/`

| Ruta | Contenido |
|---|---|
| `contracts/` | `domain`, `errors`, `capabilities`, `config`, `placement`, `tensor`, `gpu_iface`, `logging` |
| `memory/` | `buffer` (`Buffer[dtype, space]`), `arena` (`Allocator`, `ArenaAllocator`) |
| `integrity/fec/` | `gf256` (GF(2⁸), AVX2 + escalar), `reed_solomon` (RS Cauchy) |

### `src/tux_framework/` (`tux-framework.*`)

| Capa | Módulos y responsabilidad |
|---|---|
| `core/` | `runtime` (detección, tabla congelada, cuarentena), `telemetry` |
| `sys/` | `cpuid` (x86 CPUID), `devicetree` (ARM/RISC-V/LoongArch), `hwcaps` (VAES/VPCLMUL/SHA-NI, ARM, RISC-V), `topology` (cachés, NUMA, P/E, VRAM), `power` (kernel, governor, RT), `fs`, `datapath` (`simd_hash`) |
| `memory/` | `pool` (`BufferPool` 64/128 B LIFO, `prefault`), `zerocopy` (DMA-BUF, Unified Apple) |
| `exec/` | `stream`, `event` (inline/atómico), `task`, `graph` (32 nodos), `queue` (`MpmcQueue`, `SeqLock`, `SnapshotAB`), `reactor` (`io_uring`/`epoll`/`kqueue`/`busy`), `executor` (`HalExecutor` 64 ranuras, WCET, `constant_time`), `coro_ops` (corrutinas confinadas + fachadas estables) |
| `dispatch/` | `table` (congelada), `cost` (`CostModel`), `specialization` (KSC SIMD), `fusion`, `registry` |
| `plugin/` | `driver_abi` (`tux_framework_ABI_VERSION=1`), `hooks`, `loader` |
| `backend/` | `cpu_simd`, `plugin_bridge` (`PluginBridge`, `PluginBackend`) |
| `crc/` | `params`, `software`, `engine`, `hw`, `clmul`, `catalog` (112 variantes, `crc32_combine`) |
| `crypto/` | `params`, `aes_soft`, `aes_hw`, `ghash`, `sha`, `drbg`, `engine` (AES-GCM/CTR/CBC/ECB, SHA-2, HMAC, `CtrDrbg`, `crypto_self_test`) |
| `ipc/` | `shm_channel` (ABI SHM `0x000230`), `uds_client` (`SCM_RIGHTS`), `corert` (broker TuxCoreRT v0.1: POD 704 B + `CorertClient`) |
| `net/` | `raw_l2` (Ethernet L2 crudo portable: `RawL2Socket`, Linux `AF_PACKET` / macOS `/dev/bpf*`, `SO_TXTIME`, `bpf_buf` perezoso solo macOS; `RawL2Socket` = 64 B en Linux) |
| `storage/` | `resilience` (`record_crc` CRC-32C, `WalWriter`/`wal_replay_count`, `golden_save`/`golden_load` con `tmp`+`fsync`+`rename`) |
| `wire/` | `pdu_codec` (LE sin copias + CRC de dos segmentos) |
| `rt/` | `fastclock` (`TscClock`, `LatencyHistogram`, `Watchdog`, `mlock_all`, `pin_to_cpu`, `pin_to_cpus`), `sched` (CPUs, FIFO), `policy` (RT duro/blando, plan de núcleos), `tdma` (`TokenBucket` con `UInt128`, `TdmaCycle` sin división), `corert` (`CorertSession`: lease aislado, SMT, `bind_rt`) |
| `gpu/` | Ruta GPU nativa sin MAX: `driver`, `hw`, `init`, `kernels` (`native_*`) |
| `api/` | `hal.mojo` — fachada pública Tier 0 |

### `src/tux_framework_gpu/` (MAX)

| Ruta | Contenido |
|---|---|
| `runtime/` | `state` (`GpuState`, `BLOCK_SIZE`, `gpu_profile_name`), `session` (`GpuSession`), `calibrate` |
| `kernels/` | `generic`, `arch/{nvidia,amd,apple}` (`active_vendor`, `active_profile`, `active_block_size`) |
| `operators/` | `general`, `plan` (`LaunchPlan`), `buffer` (`DeviceTensor`) |
| `inference/` | `engine` (`MaxModel`, `load_model`, `infer`, `engine_status`) |
| `facade/` | `api`, `__init__` (API pública Tier 0 del componente MAX) |

## Flujo operativo

```mojo
import tux_framework.api.hal as hal

def main() raises:
    var rt = hal.discover()        # sondea hardware y congela la DispatchTable
    print(hal.diagnose(rt))        # vista determinista
    var src: List[Float32] = [1.0, 2.0, 3.0, 4.0]
    var dst = List[Float32](length=len(src), fill=0.0)
    hal.scale_f32(rt, src.unsafe_ptr(), dst.unsafe_ptr(), len(src), 2.0)
    var data: List[UInt8] = [49, 50, 51, 52, 53, 54, 55, 56, 57]
    print(hal.crc32c(rt, data.unsafe_ptr(), len(data)))   # 0xE3069283
```

Ciclo de vida: `discover()` (o `discover_with_gpu(gpu)`) → `diagnose()` →
ejecución → `rt.refresh()` solo fuera de rutas críticas. La detección se hace
**una sola vez**; el dispatch se congela antes de devolver el `Runtime`.

## Comandos del proyecto

```bash
pixi run check       # check_no_malloc + check_abi_versions + check_traceability (160 rutas) + check_selective_compile (-O3)
pixi run test        # ./scripts/run-tests.sh (54 suites TestSuite)
pixi run test-modes  # ./scripts/run-modes.sh (Mojo-only / MAX-only / combinado)
pixi run build       # examples/ + driver C23 del plugin (Linux .so / macOS .dylib)
pixi run sdk         # empaqueta sdk/ (requiere build)
pixi run bench       # matriz de benchmarks (tools/bench/run_matrix.py)
pixi run format      # mojo format src/tux_framework src/tux_framework_common src/tux_framework_gpu examples tests plugins/example
pixi run mojo run -I src/tux_framework_common -I src/tux_framework_gpu -I src -I . archivo.mojo
```

Include paths mínimos según lo que importes: `contracts.*`/`memory.*`/
`integrity.*` → `-I src/tux_framework_common`; `tux-framework.*` → `-I src` (más
`tux_framework_common`); `facade.*`/`runtime.*`/`operators.*` → `-I src/tux_framework_gpu`
(más `tux_framework_common`); `plugins.*` en tests → `-I .`.

## Dónde colocar cada cambio

1. Tipo de dominio/contrato/memoria genérica/FEC → `src/tux_framework_common/<capa>/`.
2. Detección/sistema, algoritmo, IPC, L2 crudo (`net`), almacenamiento (`storage`),
   RT/TDMA, wire, exec, dispatch, plugin, backend, GPU nativo
   → `src/tux_framework/<capa>/<nombre>.mojo`.
3. `max.*`, kernels MAX, inferencia → `src/tux_framework_gpu/<capa>/`.
4. Registrar en el `BUILD.toml` del componente y re-exportar en su
   `__init__.mojo` (solo re-exports).
5. Test en `tests/<categoría>/test_<módulo>.mojo`; datos en `tests/fixtures/`.
6. Ejemplo en `examples/<caso>.mojo` (solo API pública).
7. Plugin en `plugins/<nombre>/` (`plugin.toml`, `targets.mojo`, `hooks.mojo`,
   `csrc/`); C del plugin en `plugins/<nombre>/csrc/`; cabeceras ABI en
   `sdk/include/tux-framework/`. `sdk/` solo contiene artefactos y cabeceras.
8. Documentación en el mismo cambio: `arquitectura-tux-framework.md` (obligatorio),
   `docs/MANUAL-*`, `ESPECIFICACION`, `MODULARIZACION-tux-framework.md`,
   `docs/guides/*`, y fuentes Mermaid en `docs/diagrams/`.

## Reglas que nunca se negocian

- **Portabilidad obligatoria:** Linux y macOS × `x86_64`, `ARM64` (Linux/Apple
  Silicon), `RISC-V 64` y `LoongArch64` (más GPU MAX `nvidia`/`amd`/`apple`).
  No se acepta una funcionalidad que omita un SO/ISA soportado.
- **Máximo aprovechamiento:** reutilizar las capacidades canónicas (CRC/crypto
  HW, SIMD/KSC, `DispatchTable` + `CostModel`, zero-copy, `BufferPool`,
  `reactor`/`HalExecutor`, `rt/*`, `net/raw_l2`, `rt/tdma`,
  `storage/resilience`), rendimiento extremo, resiliencia y RT
  determinista cuando aplique (checklist en `arquitectura-tux-framework.md` §3 y
  `project.md` §«Máximo Aprovechamiento del Framework»).
- Cero asignación dinámica en runtime (Mojo y C); CI lo verifica.
- Dispatch determinista: tabla congelada en `discover()`; sin sistema de
  archivos ni ramas de ISA en caliente.
- Errores tipados `HalError`; los adaptadores degradan sin abortar.
- Alineación de caché: 64 B (128 B en Apple Silicon) en buffers/descriptores.
- Preferir `enum` para dominios cerrados frente a constantes `comptime` sueltas.
- Framework universal: prohibido nombrar consumidores concretos en `src/` y
  `tests/`.
- Todo cambio indica su impacto en determinismo, alineación y WCET.
- C23 limpio con `-std=c23 -Wall -Wextra -Werror -Wpedantic`.
- Reglas del repositorio: `.trae/rules/arquitectura-tux-framework.md` (mapa rápido),
  `.trae/rules/project.md`, `.trae/rules/karpathy-guidelines.md`,
  `.trae/rules/reestructuracion-segura.md`.
- Skills `mojo-tux-framework-*` (en `skills/`) describen prácticas del repositorio;
  las genéricas `mojo-*` cubren sintaxis, tooling y plataforma.

## Flujo recomendado al recibir una tarea

1. Consulta `.trae/rules/arquitectura-tux-framework.md` y elige la capa/componente.
2. Carga la skill `mojo-tux-framework-*` correspondiente (`async`, `dispatch`,
   `memory`, `api`, `capabilities`, `multiarch`, `gpu-max`, `plugins`,
   `c23-abi`, `testing`, `performance`, `tooling`, `debugging`).
3. Inventaría en las tres raíces antes de crear nada; reutiliza o amplía.
4. Implementa y añade/actualiza tests (`unit`/`kat`/`integration`/
   `constant_time`/`conformance`/`arch`/`performance`) y benchmarks si toca
   rendimiento.
5. Ejecuta `pixi run check`, `pixi run test`, `pixi run test-modes`; si tocas
   C/ABI/ejemplos, `pixi run build && pixi run sdk`.
6. Actualiza documentación y `arquitectura-tux-framework.md` en el mismo cambio.
