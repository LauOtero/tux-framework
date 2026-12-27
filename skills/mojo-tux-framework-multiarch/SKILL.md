---
name: mojo-tux-framework-multiarch
description: Guia de portabilidad multi-arquitectura y multi-SO en tux-framework para x86_64, ARM64, RISC-V 64, LoongArch64, Linux y macOS. Usala al portar codigo, anadir una arquitectura o aislar diferencias de plataforma.
---

# Portabilidad multi-arquitectura y multi-SO

**Obligatorio:** toda funcionalidad nueva o modificada de tux-framework debe
diseñarse para **Linux y macOS** y para **todas las arquitecturas soportadas**:
`x86_64`, `ARM64` (Linux y Apple Silicon), `RISC-V 64` y `LoongArch64`, más
la ruta GPU MAX `nvidia`/`amd`/`apple` (y GPU nativa `tux_framework/gpu`). No se
acepta un cambio que omita un SO o ISA soportado ni una ruta sin fallback
(ver `arquitectura-tux-framework.md` §3 y `project.md` §«Máximo Aprovechamiento del
Framework»).

Objetivo: el código de usuario no contiene ramas de ISA ni de sistema
operativo. La fachada Tier 0 (`hal.scale_f32`, `hal.reduce_f32`, `hal.crc32c`,
`hal.sha256`...) se escribe una vez y funciona en todas las plataformas.

## Puntos únicos de especialización

| Variabilidad | Único punto permitido |
|---|---|
| Detección de arquitectura/capacidades | `tux_framework/sys/{cpuid,devicetree,hwcaps,topology,power}.mojo` |
| Selección de sonda por objetivo | `tux_framework/core/runtime.mojo` (`comptime if CompilationTarget.is_*`) |
| Ancho SIMD de kernels | `tux_framework/dispatch/specialization.mojo` (`comptime match width`) |
| Implementación CPU | `tux_framework/backend/cpu_simd.mojo` |
| Intrínsecos de ciclo/espera y reactor | `tux_framework/exec/reactor.mojo` (`comptime if` + `readcyclecounter`, `pause`/`yield`/`zihintpause`; `io_uring`/`epoll`/`kqueue`/`busy`) |
| Alineación de anillo/pool | `tux_framework/exec/executor.mojo` (`SLOT_ALIGN`), `tux_framework/memory/pool.mojo` (`POOL_ALIGN`) |
| Zero-copy y UMA | `tux_framework/memory/zerocopy.mojo` (DMA-BUF Linux / Unified Apple macOS) |
| CRC/cripto acelerados | `tux_framework/crc/{hw,clmul}.mojo`, `tux_framework/crypto/{aes_hw,ghash,sha}.mojo` |
| Tiempo real y afinidad | `tux_framework/rt/{policy,sched,fastclock}.mojo` |
| GPU MAX / inferencia | `tux_framework_gpu/kernels/arch/{nvidia,amd,apple}.mojo`, `runtime/state.mojo` |
| GPU nativa sin MAX | `tux_framework/gpu/{hw,driver,init,kernels}.mojo` |
| L2 crudo (`AF_PACKET` Linux / BPF macOS) | `tux_framework/net/raw_l2.mojo` (`comptime if` por SO; `bpf_buf` `List` perezosa solo macOS) |
| Almacenamiento WAL/golden | `tux_framework/storage/resilience.mojo` (banderas de `open` por SO con `comptime if`) |
| Sistema operativo | `contracts/domain.mojo` (`OS`) y ramas en `runtime.mojo`, `reactor`, `policy`, `zerocopy`, `raw_l2`, `resilience` |

No añadas `CompilationTarget` ni comprobaciones de arquitectura diseminadas en
`api/`, `memory/` (salvo pool/zerocopy), `exec/` (salvo reactor/executor),
`dispatch/` (salvo specialization) ni en ejemplos.

## Patrones de compilación

```mojo
from std.sys.info import CompilationTarget, simd_width_of, size_of

def ejemplo():
    comptime if CompilationTarget.is_x86():
        # código específico x86
        pass
    elif CompilationTarget.is_arm():
        pass
    elif CompilationTarget.is_riscv():
        pass
    var width = simd_width_of[DType.float32]()
    print(width)
```

- API `CompilationTarget`: `is_x86()`, `is_arm()`, `is_riscv()`, `is_rv64()`,
  `is_linux()`, `is_macos()`, `is_apple_silicon()`, `has_avx2()`,
  `has_neon()`, `has_riscv_extension(...)`.
- No existe `is_aarch64()` ni `is_apple()`.
- `size_of[dtype]()` sustituye a `dtype.sizeof()`.
- Los anchos SIMD se pasan como parámetros de compilación; nunca se ramifica
  por ancho en runtime.
- Los intrínsecos de ISA se seleccionan en compilación (`comptime if`),
  nunca en caliente.
- `loongarch64-unknown-linux-gnu` no está soportado por el toolchain actual:
  su ruta cae al fallback portable (`readcyclecounter`, escalar).

## Diferencias Linux vs macOS ya resueltas

- **macOS / Apple Silicon:** `_discover_cpu()` fija `Arch.arm64`,
  `Vendor.apple`, `MicroArch.apple_m_series`, `BackendId.metal`,
  `CapabilitySet.NEON | UNIFIED_MEM`, `cache_line = 128`; `probe_arm` aplica
  la regla Apple (`metal`, `UNIFIED_MEM`, `GPU_COMPUTE`, `NPU`,
  `HYBRID_CORES`) validable con `tests/fixtures/compatible_apple.txt`.
  `pin_to_cpu`/`pin_to_cpus` lanzan `not_supported` y `mlock_all` devuelve `-1`
  (el RT duro no existe: `bind_rt` aplica QoS `USER_INTERACTIVE` y degrada a `soft`).
  Reactor: `kqueue` (`EVFILT_USER`) o `busy`. Alineación de ranuras y pool:
  128 B.
- **Linux:** sondas sobre `/proc/cpuinfo`, Device Tree, sysfs; `ZeroCopyInfo`
  detecta DMA-BUF (`/dev/dma_heap`, `/sys/kernel/dmabuf`); reactor
  `io_uring` (SQPOLL opcional) → `epoll`+`eventfd` → `busy`; RT duro solo con
  kernel `PREEMPT_RT` + plan de núcleos + `SCHED_FIFO` + afinidad + `mlockall`
  (si falla, degrada a `soft` con `degraded=True`).
- **x86_64:** CPUID (`sys/cpuid.mojo`) + `/proc/cpuinfo`; AES-NI/VAES/SHA-NI
  con compilación condicional (`-Dvaes=true`, `-Dsha_ni=true`,
  `--target-features`); CRC `PCLMULQDQ`.
- **ARM64:** Device Tree + `/proc/cpuinfo`, `getauxval`, `sysctl`; NEON/SVE/
  CRYPTO/PMULL; QoS en macOS.
- **RISC-V 64:** `/proc/cpuinfo` + `riscv_hwprobe`; RVV, Zkne/Zknd, `Zbc`/
  `Zvbc`; `RDCYCLE`/`Zihintpause`.
- **LoongArch64:** `/proc/cpuinfo`; `LSX`/`LASX`; fallback portable.
- **L2 crudo (`net/raw_l2.mojo`):** en Linux `AF_PACKET`/`SOCK_RAW` con
  `sockaddr_ll`, `PACKET_QDISC_BYPASS`, `SO_PRIORITY`, `SO_RCVBUF` y
  `SO_TXTIME` (`send_at` degrada a envío inmediato si el kernel lo rechaza);
  en macOS `/dev/bpf*` con `openat`, `BIOCSBLEN`/`BIOCSETIF`/`BIOCGDLT`
  (`DLT_EN10MB`), filtro EtherType y `bpf_hdr` alineado a palabra. `bpf_buf`
  es `List[UInt8]` perezosa: en Linux el struct `RawL2Socket` mide 64 B (sin
  32 KiB embebidos); solo se asignan 32 KiB al abrir BPF en macOS. `recv`
  usa `poll(2)` no bloqueante y reloj monótono; errores de permisos o
  interfaz se degradan con `HalError` (`not_found`/`device_fault`/`not_supported`).
- **TDMA (`rt/tdma.mojo`):** aritmética entera `UInt128`/sin división en
  caliente, idéntica en todas las ISA y SO (sin FPU). **Almacenamiento
  (`storage/resilience.mojo`):** `O_*` y `fsync` seleccionados con `comptime
  if is_linux()/is_macos()`; CRC-32C reutiliza `tux_framework/crc`.

## Verificación cruzada obligatoria

```bash
# Emisión de IR para los objetivos soportados (sin enlazado cruzado)
pixi run mojo build --emit llvm --target-triple aarch64-unknown-linux-gnu probe.mojo
pixi run mojo build --emit llvm --target-triple arm64-apple-macos14 probe.mojo
pixi run mojo build --emit llvm --target-triple riscv64-unknown-linux-gnu probe.mojo

# Guardas por SO/ISA en pruebas: comptime if CompilationTarget.is_*()
pixi run test        # 54 suites
pixi run test-modes  # Mojo-only / MAX-only / combinado
pixi run check       # sin malloc, ABI y trazabilidad (160 rutas)
```

El enlazador cruzado no está instalado: se verifica la **emisión de IR**
(`--emit llvm`), no el `mojo build` completo con `--target-triple`.

## Añadir una arquitectura nueva

1. Amplía `Arch` y, si procede, `Vendor`/`MicroArch`/`BackendId` en
   `src/tux_framework_common/contracts/domain.mojo`.
2. Crea o amplía una sonda en `src/tux_framework/sys/` que lea datos reales
   (`/proc/cpuinfo`, sysfs, Device Tree, auxv, etc.) y, si aporta
   capacidades, amplía `sys/hwcaps.mojo`.
3. Engancha la sonda en `_discover_cpu()` con `comptime if`.
4. Añade fixture en `tests/fixtures/` y suite en `tests/arch/` (modeladas en
   `test_arm.mojo`, `test_riscv.mojo`, `test_topology.mojo`).
5. Si introduce ancho SIMD nuevo, añade el brazo en `scale_f32_dispatch()`
   (`case 16/8/4/_`).
6. Verifica la emisión de IR cruzada del probe o test representativo.
7. Actualiza `docs/guides/multiarch.md`, `docs/MANUAL-DESARROLLO-tux-framework.md`,
   `docs/MANUAL-FUNCIONALIDADES-tux-framework.md` y `.trae/rules/arquitectura-tux-framework.md`.

## Portar una operación o kernel

1. Escribe la referencia escalar portable en `backend/cpu_simd.mojo`.
2. Usa `vectorize` (`std.algorithm.functional`) con closures y `comptime` para
   el ancho; `scale_impl` es el modelo (closure captura punteros como `imm`).
3. Si hay aceleración HW/ISA, aísla la vía rápida con `comptime if` y manten
   el fallback portable equivalente bit a bit.
4. Registra el kernel y su WCET en `KernelRegistry` y el slot en
   `_build_table()` (skill `mojo-tux-framework-dispatch`).
5. Verifica con KAT (`tests/kat/`), integración y benchmark
   (`tests/benchmark/`); documenta rutas y fallbacks.
6. Comprueba que el binario no contiene código de plataformas no objetivo
   (`comptime if`).

## Reglas

- No uses rutas absolutas de máquina en imports; usa `from contracts...`,
  `from tux-framework...` o `from facade...` (y `-I` correctos).
- Nunca simules capacidades de una arquitectura en código de producción; los
  fixtures sintéticos viven solo en tests.
- Una plataforma sin vectorización debe seguir funcionando: `simd_bytes = 16`,
  `BackendId.software` y fallback universal.
- Ninguna degradación puede provocar `abort`: devuelve `Bool`/`Optional` o
  lanza `HalError` tipado.
- Documenta cualquier diferencia de plataforma en la guía y en los manuales.
