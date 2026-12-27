# Skills de tux-framework (`skills/`)

Las **14 skills específicas de tux-framework** viven en
`skills/mojo-tux-framework-*/SKILL.md` (formato `SKILL.md` con frontmatter `name` /
`description`). Describen el estado actual del framework (`0.1.0`, ABI de
plugins `1`, 4 componentes incl. `tux_framework_db`, 69 suites, 3 modos,
Linux/macOS × `x86_64`/`ARM64`/`RISC-V 64`/`LoongArch64`) y las prácticas
obligatorias de cada dominio. El componente de bases de datos (`tux_framework_db`,
DBBridge) se documenta en `.trae/rules/arquitectura-tuxhal.md` §2.4 y en
`docs/guides/dbbridge.md`.

| Skill | Funcionalidad |
|---|---|
| `mojo-tux-framework-overview` | Arquitectura de los 3 componentes (`tux_framework_common`, `tux-framework`, `tux_framework_gpu`), include paths, modos de uso, flujo `discover`→`diagnose`→ejecución, ubicación de código (incluye `net/raw_l2`, `storage/resilience`, `rt/tdma`), comandos y reglas |
| `mojo-tux-framework-api` | API pública Tier 0/1/2 (`api/hal.mojo`, `facade` y capas Tier 1 incl. `net`/`storage`), `Config`, `HalError`, degradación y frontera de corrutinas |
| `mojo-tux-framework-capabilities` | Modelo de capacidades (`contracts/capabilities`), grafos de dispositivos, sondas `cpuid`/`devicetree`/`hwcaps`/`topology`/`power` y cuarentena |
| `mojo-tux-framework-multiarch` | Portabilidad Linux/macOS y `x86_64`/`ARM64`/`RISC-V 64`/`LoongArch64`, puntos únicos por SO/ISA (incl. `raw_l2`, `tdma`, `resilience`), huella `RawL2Socket` 64 B y verificación de IR cruzado |
| `mojo-tux-framework-dispatch` | Tabla congelada, `OpId`/`Tier`, `CostModel`, cuarentena, KSC con `comptime match`, `fusion` y `KernelRegistry` |
| `mojo-tux-framework-memory` | `Buffer` type-state, `ArenaAllocator`, `BufferPool`, `PlacementPolicy`, zero-copy (DMA-BUF / Unified Apple) y `bpf_buf` perezoso de `net/raw_l2` |
| `mojo-tux-framework-async` | Motor asíncrono determinista: `Reactor`, `HalExecutor`, `coro_ops` confinadas y migración a Structured Async, `Event` atómico, `Stream`, `Task`, `CommandGraph`, `MpmcQueue` |
| `mojo-tux-framework-gpu-max` | Componente `tux_framework_gpu` (MAX 26.8): `GpuSession`, `GpuState`, kernels `DevicePassable`, `DeviceTensor`, inferencia AOT y ruta GPU nativa sin MAX (`tux_framework/gpu`) |
| `mojo-tux-framework-plugins` | Manifiesto, targets, hooks, loader, `PluginBridge`/`PluginBackend` y conformidad |
| `mojo-tux-framework-c23-abi` | `tux-frameworkDriverVTable`, `tux_framework_abi.h`, C23 estricto en Linux/macOS y versionado ABI |
| `mojo-tux-framework-testing` | `TestSuite`, 69 suites (incl. `test_raw_l2`, `test_tdma`, `test_storage_resilience`, `test_power_tuning`, `test_corert` y las suites DBBridge), modos, KAT, fixtures, tiempo constante, jitter y compuertas CI |
| `mojo-tux-framework-performance` | 7 benchmarks, WCET, KSC, `CostModel`, `RawL2Socket`/`SO_TXTIME`, TDMA O(1), motor asíncrono y tiempo real (`fastclock`, histograma, jitter) |
| `mojo-tux-framework-tooling` | Tareas Pixi, include paths, scripts, MCP, SDK, migración de tokens async y trazabilidad documental |
| `mojo-tux-framework-debugging` | `diagnose`, errores frecuentes de Mojo 1.3 (corrutinas, conflictos de firma FFI y DSE en `poll`), fallos de runtime (`raw_l2`, WAL/golden), aislamiento de backend y depuración |

La tabla de activación de skills en
`.trae/rules/project.md` (§Activación Obligatoria de Skills) enruta cada tarea
a su skill `mojo-tux-framework-*` prioritaria y a las skills genéricas `mojo-*` de
apoyo. Las reglas `.trae/rules/arquitectura-tux-framework.md` y `project.md` son la
referencia vinculante de arquitectura y calidad (checklist de máximo
aprovechamiento en `arquitectura-tux-framework.md` §3).
