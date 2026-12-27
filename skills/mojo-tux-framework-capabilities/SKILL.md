---
name: mojo-tux-framework-capabilities
description: Modelo de capacidades y descubrimiento de hardware de tux-framework con device descriptors, grafos y sondas x86, ARM, RISC-V y LoongArch. Usala al tocar deteccion, anadir un SoC o depurar capacidades.
---

# Capacidades y descubrimiento de hardware

## Tipos de dominio (`src/tux_framework_common/contracts/domain.mojo`)

Importables con `-I src/tux_framework_common` como `from contracts.domain import ...`.
Enums cerrados `Equatable, ImplicitlyCopyable, Writable`:

- `Arch`: `x86_64`, `arm64`, `riscv64`, `loongarch64`, `unknown`.
- `OS`: `linux`, `macos`, `other`.
- `DeviceKind`: `cpu`, `gpu`, `fpga`, `dsp`, `accelerator`.
- `Vendor`: `intel`, `amd`, `hygon`, `zhaoxin`, `apple`, `hisilicon`,
  `phytium`, `rockchip`, `allwinner`, `broadcom`, `nvidia`, `qualcomm`,
  `mediatek`, `samsung`, `ampere`, `nxp`, `ti`, `loongson`, `spacemit`,
  `sophgo`, `starfive`, `thead`, `unknown`.
- `MicroArch`, `BackendId`, `MemorySpace` (`host`, `device`, `managed`,
  `pinned`, `dmabuf`, `shared_virtual`).
- `MemorySpaceMask`: máscara de bits con `has`, `join`, `without` y constantes
  `HOST`, `DEVICE`, `MANAGED`, `PINNED`, `DMABUF`, `SHARED_VIRTUAL`.

## Capacidades y descriptores (`src/tux_framework_common/contracts/capabilities.mojo`)

```mojo
from contracts.capabilities import CapabilitySet, DeviceGraph, empty_device
from contracts.domain import DeviceKind

var caps = CapabilitySet(0)
caps = caps.add(CapabilitySet.AVX2).add(CapabilitySet.AVX512)
print(caps.has(CapabilitySet.AVX512))          # True
var joined = caps.join(CapabilitySet(CapabilitySet.NEON))
```

Bits de `CapabilitySet` (64 bits, `var bits: UInt64`):

- ISA: `AVX`, `AVX2`, `AVX512`, `AVX10`, `AMX`, `NEON`, `SVE`, `SVE2`, `SME`,
  `RVV`, `LSX`, `LASX`, `FP64`.
- Aceleradores: `GPU_COMPUTE`, `NPU`, `FPGA`, `DSP`.
- Aceleración de datos: `CRC32_HW`, `PCLMUL`, `PMULL`, `AES_HW`, `VAES`,
  `SHA_HW`, `VPCLMUL`, `SHA512_HW`, `DOTPROD`, `SHA3`, `ZBC`, `ZVBC`.
- Sistema: `DMA_BUF`, `UNIFIED_MEM`, `IO_URING`, `HYBRID_CORES`.

`DeviceDescriptor` (`@fieldwise_init @align(64)`): `id`, `kind`, `arch`,
`vendor`, `uarch`, `backend`, `caps`, `simd_bytes`, `cache_line`, `mem_spaces`,
`memory_bytes`, `mem_bandwidth_gbps`, `compute_gflops`, `numa_node`,
`l1/l2/l3_cache_bytes`, `numa_nodes`, `healthy`; método
`optimal_width[dtype]()` = `max(simd_bytes // size_of[dtype](), 1)`.

`DeviceGraph` fija (`MAX_DEVICES = 8`): `add`, `len`, `get`, `has_kind`,
`preferred`, `first_cpu`, `first_accelerator`. `add` satura sin asignar
memoria. `empty_device()` es el descriptor neutro (`healthy = False`).

## Flujo de `Runtime.discover()`

`src/tux_framework/core/runtime.mojo`:

1. `_discover_cpu()` crea el descriptor CPU y elige sonda con
   `comptime if CompilationTarget.is_x86()/is_macos()/is_arm()/is_riscv()/...`;
   amplía capacidades con `sys/hwcaps.mojo` (VAES/VPCLMUL/SHA-NI/ARM/RISC-V/
   LoongArch y `crc32_hw`/`pclmul`).
2. `sys/topology.mojo` (`Topology.probe()`) aporta cachés L1/L2/L3, memoria,
   NUMA, híbridos P/E y VRAM; `sys/power.mojo` aporta kernel/governor y
   `sys/tuning.mojo` el ajuste dinámico Linux (cgroup `cpuset`, IRQ, C-states,
   THP, RT throttling, workqueue).
3. `ZeroCopyInfo.probe()` (`tux_framework/memory/zerocopy.mojo`) añade `DMA_BUF`/
   `UNIFIED_MEM`; se comprueba `IO_URING` operativo.
4. `_probe_accelerators()` detecta GPU (NVIDIA/AMD/DRM/macOS), NPU
   (`/dev/davinci0`, `/dev/bm-tpu0`, `/dev/accel/accel0`), FPGA
   (`/sys/class/fpga*`) y DSP (`/dev/fastrpc-*`); la ruta GPU nativa sin MAX
   está en `tux_framework/gpu/hw.mojo`.
5. `_build_table()` crea y congela la `DispatchTable` y el `CostModel`.
6. `Runtime.quarantine_device(dev_id)` marca un dispositivo `healthy = False` y
   el dispatch deja de seleccionar sus slots.

`Runtime.discover(calibrate=True)` calibra el `CostModel`; `refresh()` y
`diagnose()` no se llaman en caliente.

## Sondas

| Sonda | Archivo | Entrada real | Notas |
|---|---|---|---|
| `probe_x86(mut desc)` / `probe_x86_native` | `sys/cpuid.mojo` | CPUID + `/proc/cpuinfo` | vendor, familia/modelo, AVX/AVX2/AVX512/AVX10/AMX |
| `probe_arm(mut desc, compat, cpuinfo)` | `sys/devicetree.mojo` | Device Tree + `/proc/cpuinfo` | `DT_RULES` con `comptime for`, SVE/SVE2 |
| `probe_riscv(mut desc, cpuinfo)` | `sys/devicetree.mojo` | `/proc/cpuinfo` | vendor, `rvv`, reglas `DT_RULES` |
| `probe_loongarch(mut desc, cpuinfo)` | `sys/devicetree.mojo` | `/proc/cpuinfo` | `LSX`/`LASX` |
| `detect_cpu_caps()` + `parse_*` | `sys/hwcaps.mojo` | `getauxval`, `riscv_hwprobe`, `sysctl`, `/proc/cpuinfo` | VAES/VPCLMUL/SHA-NI, ARM, RISC-V, LoongArch |
| `Topology.probe()` | `sys/topology.mojo` | `/sys/devices/system/cpu`, `/proc/meminfo`, sysfs GPU | cachés, NUMA, P/E, VRAM |
| `kernel_probe()`, `cpu_governor()`, `turbo_disabled()` | `sys/power.mojo` | `/proc/version`, `/sys/...cpufreq` | RT y determinismo |
| `path_exists`, `read_text_or_empty` | `sys/fs.mojo` | sistema de archivos | helpers sin excepciones |

Las sondas ARM/RISC-V/LoongArch y los parsers de `hwcaps`/`topology`/`power`
son puros sobre cadenas: pruébalos con fixtures en `tests/fixtures/`
(`compatible_apple.txt`, `compatible_rk3588.txt`, `cpuinfo_arm_rk3588.txt`,
`cpuinfo_riscv_spacemit.txt`, `cpuinfo_riscv_zkne.txt`,
`cpuinfo_loongarch.txt`, `cpuinfo_x86_sse42.txt`, `cpuinfo_x86_aes.txt`) sin
hardware real.

```mojo
from std.pathlib import Path
from contracts.capabilities import empty_device
from tux_framework.sys.devicetree import probe_arm

def main() raises:
    var compat = Path("tests/fixtures/compatible_rk3588.txt").read_text()
    var cpuinfo = Path("tests/fixtures/cpuinfo_arm_rk3588.txt").read_text()
    var desc = empty_device()
    probe_arm(desc, compat, cpuinfo)
    print(desc.vendor, desc.uarch, desc.backend)  # rockchip rk3588 rkmpp
```

## Añadir detección para un SoC o acelerador

1. Añade el caso en `Vendor`/`MicroArch`/`BackendId` si falta
   (`src/tux_framework_common/contracts/domain.mojo`).
2. Si es una capacidad nueva, reserva un bit en `CapabilitySet`
   (`contracts/capabilities.mojo`), documéntalo y actualiza la sonda
   correspondiente (`sys/cpuid`, `sys/devicetree`, `sys/hwcaps`).
3. Para ARM/RISC-V/LoongArch: agrega `DtRule` en `DT_RULES` (`pat`, `arch`,
   `vendor`, `uarch`, `backend`, `caps`).
4. Para un nodo de dispositivo nuevo: amplía `_probe_accelerators()` con
   `path_exists(...)` y `_make_accel(...)`; si hay GPU nativa, amplía
   `tux_framework/gpu/hw.mojo`.
5. Añade fixture en `tests/fixtures/` y test en `tests/arch/`; actualiza
   `tests/unit/test_capabilities.mojo`, `test_hwcaps.mojo` o
   `test_topology.mojo` si cambia el modelo.
6. Si la capacidad afecta al dispatch, añade el slot en `_build_table()`
   (skill `mojo-tux-framework-dispatch`) y documenta en `arquitectura-tux-framework.md`.

Reglas:

- No simules capacidades: la sonda debe leer una fuente real del sistema o un
  fixture de test.
- La detección corre una sola vez en `discover()`; no la llames en caliente.
- `comptime if` debe eliminar del binario las sondas de plataformas no
  objetivo; degradación segura en toda ISA/SO (ver skill
  `mojo-tux-framework-multiarch`).
- No uses `dtype.sizeof()`: usa `size_of[dtype]()` de `std.sys.info`.
- Las tablas `comptime` se recorren con `comptime for` (evita materializar
  `Array` en runtime).
- `enum` para dominios cerrados; no añadas constantes sueltas nuevas.
