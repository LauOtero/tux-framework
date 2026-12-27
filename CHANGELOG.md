# Changelog

Todos los cambios notables en tux-framework se documentarán en este archivo.

## [v0.1.0] - 2026-12-27

### ✨ Novedades

- **Mojo 1.3.0**: Soporte completo para `@fieldwise_init`, `enum`, `union`, `guard`, `where`, `not Trait`
- **MAX 26.8.0**: Integración de inferencia y kernels GPU
- **DBBridge**: Implementación completa de PostgreSQL, MariaDB, SQLite con conexión pooling, retry policy, metrics
- **T-203**: Escáner SQL SIMD + fuzz determinista de 50,000 casos (SQL, COPY, bytea, parsers)
- **T-208**: Caché de sentencias preparadas en PostgreSQL y MariaDB con invalidación DDL y `prepare` portable
- **T-209/T-210**: `RowView` zero-copy, protocolo binario PostgreSQL con decodificación por OID, streaming COPY, `execute_many` portable
- **T-401 a T-503**: Fases completadas (estrés, multiarquitectura, docs, cutover final)
- **Cross-compile**: x86_64, ARM64 Linux/macOS, RISC-V 64, LoongArch64 (fallback portable)
- **Modos de consumo**: Mojo-only (5 tests), MAX-only (3 tests), Combinado (2 tests)

### 🚀 Rendimiento y Optimización

- **Zero allocations**: Rutas críticas sin asignación dinámica en caliente
- **SIMD**: AVX2, NEON, SVE, RISC-V vector intrinsics
- **CRC**: 112 variantes, HW/CLMUL/slicing8, `crc32_combine`
- **Crypto**: AES-NI/VAES/ARM/Zkne-Zknd, GHASH CLMUL/PMULL, SHA-NI, DRBG SP 800-90A
- **Dispatch**: KSC con `comptime match`, fusion, cost model, break-even
- **Executor**: `HalExecutor` con watchdog WCET, constant-time, NUMA, P-Core affinity
- **Reactor**: `io_uring` → `epoll` → `busy`, `kqueue` en macOS
- **Corrutinas**: `exec/coro_ops.mojo` (frontera de migración a Structured Async)

### 🔒 Resiliencia y Tiempo Real

- **Errores tipados**: `HalError`/`HalErrorKind`, `DbError`/`DbErrorKind` — nunca `abort`
- **Degradación segura**: HW → software, SO específico → portable, reactor → epoll/busy
- **Cuarentena**: `Runtime.quarantine_device`, watchdog WCET, FEC/CRC/KAT
- **Concurrencia**: `Atomic`, `Event` atómico, `MpmcQueue`, `SeqLock`, `CondVar.timed_wait`
- **RT determinista**: `rt/policy`, `plan_cores`, `RtMode`, `RtClass`, `bind_rt`, `bind_current`
- **TSC**: `TscClock`, `LatencyHistogram` (p50/p99/wcet), `Watchdog`, `mlock_all`

### 📦 Arquitectura

- **3 componentes**: `tux_framework_common`, `tux_framework`, `tux_framework_gpu`, `tux_framework_db`
- **ABI estable**: Versión 1, `check_abi_versions.py` verifica
- **Plugin system**: `tux_framework.plugin` con `OwnedDLHandle`, `PluginBridge`
- **IPC**: SHM v2.3, UDS con credenciales, Corert broker protocol v0.4
- **Networking**: Raw L2 sockets (`AF_PACKET`/`BPF`), TDMA, TokenBucket
- **Storage**: WAL, Golden image, resilience, `secure_zero`

### 🧪 Tests y Verificación

- **69 suites de tests**: unit (33), kat (6), integration (17), arch (6), constant_time (5), conformance (1), performance (1)
- **2 live DB suites**: PostgreSQL y MariaDB (omitidas por defecto, requieren `TUX_FRAMEWORK_DB_LIVE=1`)
- **4 compuertas CI**: `check_no_malloc`, `check_abi_versions`, `check_traceability`, `check_selective_compile`
- **3 modos de consumo**: Mojo-only, MAX-only, combinado
- **210 rutas verificadas**: Trazabilidad completa
- **Cross-compile IR**: Verificado en GitHub Actions para todas las arquitecturas

### 📚 Documentación

- **ESPECIFICACION**: Requisitos y arquitectura (Anexos A–D)
- **MANUAL-DESARROLLO**: Guía de programación y contribución
- **MANUAL-FUNCIONALIDADES**: Catálogo funcional completo y fichas
- **MODULARIZACION**: Separación en 3 componentes, auditoría, interfaces
- **GUÍAS**: multiarch, accelerators, plugins, crypto, dbbridge
- **INFORME-TECNICO-DBBRIDGE**: Análisis e implementación
- **TAREAS-IMPLEMENTACION-DBBRIDGE**: T-001 a T-503 con métricas M-*
- **SKILLS**: 10 skills de Mojo tux-framework

### 🛠️ Tooling

- **pixi**: 0.87.0, lockfile, workspaces
- **CI**: GitHub Actions con matrix x86_64/ARM64/RISC-V/LoongArch64
- **Benchmark**: Harness autoalojado, `bench_async.mojo`, `bench_crc.mojo`, `bench_crypto.mojo`
- **WCET**: Checker y validator
- **CRC**: Catalog generator, Mojo generator
- **Async migration**: `migrate_async_tokens.py`

### 📦 SDK

- **C23 ABI**: `tux_framework_abi.h` con `extern "C"`
- **CMake**: `tux_frameworkConfig.cmake`
- **Node.js**: `package.json` para N-API bindings

---

## [v0.0.0] - 2026-01-01

### 🚀 Lanzamiento inicial

- Mojo 1.2.x, MAX 26.7.x
- Estructura básica del proyecto
- Primeras implementaciones de CRC, crypto, threads
- Inicio de DBBridge

---

*Para releases futuros, ver RELEASE.md*