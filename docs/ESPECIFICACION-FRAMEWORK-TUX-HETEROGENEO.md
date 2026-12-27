# Especificación Técnica: Framework de Abstracción de Hardware Heterogéneo para Mojo 1.3 y MAX 26.8

**Nombre en clave:** **tux-framework** — *Heterogeneous Hardware Abstraction Layer for the TuxedoRT Ecosystem*
**Ámbito:** x86_64 · ARM64 (Linux / Apple Silicon) · RISC-V 64 · LoongArch64 · GPU · FPGA · DSP · Aceleradores dedicados
**Base lingüística:** Mojo 1.3 · **Plataforma:** MAX 26.8 · **Horizonte:** 2026–2027
**Fecha:** 2026-12-24 (actualizado 2026-12-25)
**Estado:** Especificación arquitectónica implementada en tres componentes (`tux_framework_common`, `tux-framework`, `tux_framework_gpu`) · versión `0.1.0`
**Clasificación:** Especificación de arquitectura · Subsistema de abstracción de hardware de TuxedoRT

---

## Resumen ejecutivo

El presente informe consolida tres líneas de trabajo:

1. **Análisis del estado de partida** del subsistema de abstracción de hardware del proyecto, que constituye el embrión de la abstracción.
2. **Investigación del estado del arte 2025–2026** en frameworks de programación heterogénea, aceleración de hardware, dispatch dinámico y gestión de memoria unificada.
3. **Especificación completa** de **tux-framework**, un framework en **Mojo 1.3 + MAX 26.8** que ofrece programación transparente sobre múltiples arquitecturas de CPU y múltiples clases de acelerador (GPU, FPGA, DSP y ASIC dedicados).

### Hallazgos clave

| # | Hallazgo | Impacto | Acción en esta especificación |
|---|---|---|---|
| 1 | El prototipo de partida contiene un modelo de capacidades sólido (`Arch`, `Vendor`, `Backend`, `MicroArch`, `HWCap`, `HardwareTarget`) pero **no es compilable de forma aislada** | Medio | Se formaliza su modelo de datos y se repara su estructura (§3, §6, §7) |
| 2 | La lógica de detección está **fragmentada** entre sondas x86 y de Device Tree, sin `HWCAP`/`riscv_hwprobe` ni modelo de coste | Alto | Se define un subsistema de descubrimiento unificado (§8) |
| 3 | La transformación paralela usa un umbral fijo (`16384`) y **no gestiona colas de SIMD** | Alto | Se introduce un modelo de coste medido en `init` (§9) |
| 4 | Faltan por completo **memoria heterogénea, asincronía, plugin ABI y tipos de error** | Crítico | Se especifican los cinco subsistemas (§10–§12) |
| 5 | La documentación previa declaraba componentes implementados (catálogo CRC, inicialización, backends, scripts de compilación) que **no existían en el repositorio** | Alto | Se separa explícitamente el estado documental del estado real (§2.1) |
| 6 | Discrepancias de KAT entre especificaciones y pruebas (`CRC-32/AUTOSAR`: `0x1697D06A` vs `0x3068650A`; `CRC-64/ECMA-182`: dos esperados distintos) | Alto | Se propone un **Single Source of Truth** para KATs (§13.4) |
| 7 | MAX 26.8 introduce un **sistema de plugins de hardware** (`targets` + `hooks` + compilador + driver C `M_driver_*` con `dlopen`) | Oportunidad | Se adopta como **modelo de ABI de plugins** de tux-framework (§12) |
| 8 | Mojo 1.3 aporta `enum`, `union`, `guard`, `match` y `except` tipado | Oportunidad | El API público se diseña sobre tipos suma cerrados y dispatch exhaustivo (§7) |
| 9 | Mojo 1.3 y MAX 26.8 aportan decoradores, `comptime`, traits, `vectorize`/`parallelize` y tooling integrado | Oportunidad | Se integran como base idiomática del API y de la optimización (§7.5–§7.8) |
| 10 | La programación multi-arquitectura y multi-SO exige aislar ISA y kernel-space en puntos únicos | Oportunidad | Se especifican guías por arquitectura y por SO (§8.5–§8.6, §13.3) |
| 11 | GPU, NPU, FPGA, DSP y aceleradores vectoriales presentan interfaces dispares | Crítico | Se define una interfaz uniforme y guías por clase (§12.5–§12.8) |

### Resultado

Se entrega una especificación **implementable**, con interfaces Mojo 1.3 enriquecidas con decoradores y metaprogramación (`comptime`, `comptime match`, `@inline`, `@fieldwise_init`, `@align(64)`, `@export`, closures con captura y traits), modelo de detección por arquitectura y sistema operativo, estrategia de dispatch libre de jitter, gestión de memoria heterogénea con aritmética de arenas y zero-copy, modelo de ejecución asíncrono por *streams/events/graphs*, interfaces uniformes para GPU, NPU, FPGA, DSP y aceleradores vectoriales, requisitos no funcionales cuantificados, casos de uso objetivo y un **plan de implantación en 7 fases (F0–F6)** con criterios de salida verificables.

---

## Índice detallado

<a id="toc"></a>

1. [Objetivos, alcance y método](#s1)
2. [Análisis del estado de partida](#s2)
   - 2.1. [Artefactos de partida y estado](#s2-1)
   - 2.2. [Dominio y estructura del prototipo de partida](#s2-2)
   - 2.3. [Fortalezas](#s2-3)
   - 2.4. [Defectos y brechas](#s2-4)
   - 2.5. [Matriz de trazabilidad requisito → brecha](#s2-5)
3. [Estado del arte y alternativas](#s3)
   - 3.1. [Modelos de programación heterogénea](#s3-1)
   - 3.2. [Dispatch dinámico y multiversión](#s3-2)
   - 3.3. [Gestión de memoria heterogénea](#s3-3)
   - 3.4. [Modelos de extensibilidad](#s3-4)
   - 3.5. [Tabla comparativa de alternativas](#s3-5)
   - 3.6. [Lecciones adoptadas](#s3-6)
4. [Visión y principios de diseño](#s4)
5. [Arquitectura propuesta](#s5)
   - 5.1. [Diagrama de capas](#s5-1)
   - 5.2. [Diagrama de componentes](#s5-2)
   - 5.3. [Ciclo de vida de un dispositivo](#s5-3)
   - 5.4. [Flujo de extremo a extremo](#s5-4)
6. [Modelo de capacidades y tipos base](#s6)
7. [Interfaces y contratos del API](#s7)
   - 7.1. [API pública (Tier 0 — fricción mínima)](#s7-1)
   - 7.2. [API explícita (Tier 1 — control)](#s7-2)
   - 7.3. [Contratos internos (Tier 2 — traits)](#s7-3)
   - 7.4. [Tipos de error y semántica](#s7-4)
   - 7.5. [Decoradores, metaprogramación y especialización](#s7-5)
   - 7.6. [Patrones de diseño nativos](#s7-6)
   - 7.7. [Funcionalidades avanzadas de MAX 26.8](#s7-7)
   - 7.8. [Herramientas integradas y flujo de trabajo](#s7-8)
   - 7.9. [Funcionalidades innovadoras habilitadas por Mojo 1.3 y MAX 26.8](#s7-9)
8. [Detección automática de hardware](#s8)
   - 8.1. [Sondas por arquitectura y familia](#s8-1)
   - 8.2. [Descubrimiento de aceleradores](#s8-2)
   - 8.3. [Árbol de decisión](#s8-3)
   - 8.4. [Formato del informe de capacidades](#s8-4)
   - 8.5. [Simplificación multi-arquitectura (x86, ARM, RISC-V, LoongArch)](#s8-5)
   - 8.6. [Sistemas operativos Linux y Apple](#s8-6)
9. [Dispatch dinámico y selección de kernel](#s9)
   - 9.1. [Especialización en compilación (`comptime`)](#s9-1)
   - 9.2. [Tabla de dispatch congelada en `init`](#s9-2)
   - 9.3. [Modelo de coste y umbral de rentabilidad](#s9-3)
   - 9.4. [Escalera de fallback y compuerta KAT](#s9-4)
10. [Gestión de memoria heterogénea](#s10)
    - 10.1. [Espacios de memoria](#s10-1)
    - 10.2. [Modelo de propiedad y ciclo de vida](#s10-2)
    - 10.3. [Políticas de colocación y migración](#s10-3)
    - 10.4. [Zero-copy y DMA-BUF](#s10-4)
    - 10.5. [Arenas y presupuesto de memoria](#s10-5)
11. [Modelo de ejecución asincrónica](#s11)
    - 11.1. [Colas, streams y eventos](#s11-1)
    - 11.2. [Tareas y composición](#s11-2)
    - 11.3. [Grafos de comandos](#s11-3)
    - 11.4. [Secuencia de ejecución](#s11-4)
    - 11.5. [Determinismo, backpressure y cancelación](#s11-5)
12. [Modelo de plugins y backends](#s12)
    - 12.1. [Las cuatro piezas de un plugin](#s12-1)
    - 12.2. [ABI C del driver](#s12-2)
    - 12.3. [Hooks de compilación](#s12-3)
    - 12.4. [Conformidad de plugin](#s12-4)
   - 12.5. [Interfaz uniforme de aceleradores](#s12-5)
   - 12.6. [Guía de aceleración GPU y NPU](#s12-6)
   - 12.7. [Guía de aceleración FPGA, DSP y ASIC](#s12-7)
   - 12.8. [Aceleradores vectoriales y matriz de decisión](#s12-8)
13. [Requisitos del framework](#s13)
    - 13.1. [Compatibilidad](#s13-1)
    - 13.2. [Rendimiento](#s13-2)
    - 13.3. [Portabilidad](#s13-3)
    - 13.4. [Mantenibilidad](#s13-4)
    - 13.5. [Determinismo, tiempo real y resiliencia](#s13-5)
14. [Casos de uso objetivo](#s14)
15. [Criterios de rendimiento esperados](#s15)
16. [Plan de implementación por fases](#s16)
17. [Riesgos y mitigaciones](#s17)
18. [Registro de decisiones de diseño (ADR)](#s18)
19. [Referencias](#s19)
20. [Anexos](#s20)

---

<a id="s1"></a>
## 1. Objetivos, alcance y método

### 1.1. Objetivo

Definir una arquitectura y una especificación técnica completa de un framework que permita **escribir una sola vez** una operación computacional en Mojo 1.3 y ejecutarla de forma **transparente** en:

- CPU de 64 bits: **x86_64**, **ARM64**, **RISC-V 64** (y **LoongArch64** como extensión).
- Aceleradores **heterogéneos**: **GPU**, **FPGA**, **DSP** y **ASIC/NPU dedicados**.

El framework debe **minimizar la fricción** para quien programa: una API simple e intuitiva por defecto, con escapes explícitos cuando se requiera control.

### 1.2. Alcance

| Dentro del alcance | Fuera del alcance (v1) |
|---|---|
| Descubrimiento de capacidades de CPU y aceleradores | Compilación de HDL para FPGA (se delega al toolchain del vendor) |
| Dispatch en compilación y en ejecución | Sistemas operativos de tiempo real sin `mmap`/`dlopen` |
| Memoria heterogénea (host, device, unified, DMA-BUF) | Gráficos / rasterización |
| Modelo asíncrono (streams, events, graphs) | Almacenamiento distribuido o multi-nodo |
| ABI de plugins y conformidad | Programación de microcontroladores (MCU), excluidos de esta edición |
| Decoradores, metaprogramación y optimización con Mojo/MAX | Modelos de lenguaje (se integran vía MAX `InferenceSession`) |
| Interfaces uniformes para GPU, NPU, FPGA, DSP y vectoriales | Entrenamiento de modelos |
| Guías específicas por arquitectura (x86/ARM/RISC-V/LoongArch) y SO (Linux/Apple) | Hipervisores o bare-metal sin `dlopen` |
| Requisitos, casos de uso y plan por fases | — |

### 1.3. Método

```mermaid
flowchart LR
    A[Análisis del estado de partida] --> B[Inventario y hallazgos]
    A --> C[Extracción de fortalezas y defectos]
    D[Investigación web 2025-2026] --> E[Estado del arte y comparativas]
    B --> F[Síntesis de requisitos]
    C --> F
    E --> F
    F --> G[Arquitectura tux-framework]
    G --> H[Interfaces Mojo 1.3 y decoradores]
    G --> I[Subsistemas: detección, dispatch, memoria, async, plugins]
    G --> J[Requisitos no funcionales y fases]
    G --> L[Guías multi-arquitectura y aceleración]
    H --> K[Informe de especificación]
    I --> K
    J --> K
    L --> K
```

**Fuentes primarias de la investigación:** notas de versión de Mojo 1.3 y MAX 26.8, documentación de `max.gpu.host`, blog de plugins de hardware de MAX, documentación de SYCL/Kokkos/OpenCL/Vulkan/Level Zero, artículos de dispatch multiversión (IFUNC/`target_clones`) y publicaciones ASPLOS 2025 sobre aceleración FPGA heterogénea. Todas las referencias están en [§19](#s19).

---

<a id="s2"></a>
## 2. Análisis del estado de partida

### 2.1. Artefactos de partida y estado <a id="s2-1"></a>

| Artefacto | Contenido | Estado | Observación |
|---|---|---|---|
| Especificación de arquitectura | Principios (5), árbol de componentes, punteros a diagramas | **Esqueleto** | Documento breve; diagramas referenciados ausentes |
| Informe de aceleración CRC en C23 | Catálogo CRC, parámetros, KATs, plan C23, estado | **Sólido pero incompleto** | Algunas partes intermedias no están desarrolladas |
| Informe de SBC y mini-PC | Aceleradores en SBC/mini-PC, errata, flags, I+D+i | **Muy completo** | Base de datos de capacidades por SoC |
| Prototipo de detección en Mojo | Enums de arquitectura/vendor/backend/uarch, `HWCap`, `HardwareTarget`, `ComputeEngine`, sondas CPUID/DT | **Prototipo no compilable** | Ver §2.2 |
| Pruebas de detección | 9 pruebas de detección/dispatch CRC | **Referencia de criterios** | Incluye métricas de init (< 50 ms) y transparencia |
| KAT de CRC | KAT sobre catálogo de CRC | **Inconsistente** | Referencias a componentes aún no materializados |
| Validador WCET | Verificación de presupuesto temporal | **Operativo** | Umbral de aceptación al 90 % del presupuesto |

> **Nota crítica de integridad documental**
> La documentación previa declaraba como implementados varios componentes (catálogo CRC, inicialización, backends, scripts de compilación) que no estaban presentes en el repositorio. **La documentación describía un estado objetivo, no el estado real.** Esta especificación trata esa brecha como deuda de trazabilidad (§13.4) y propone un mecanismo de verificación documental en CI (§13.4).

### 2.2. Dominio y estructura del prototipo de partida <a id="s2-2"></a>

El prototipo se organiza en seis bloques:

| Bloque | Responsabilidad |
|---|---|
| Enums de dominio | `Arch`, `OS`, `Vendor`, `Backend`, `MicroArch` |
| `HWCap` | Bitset de capacidades (SIMD + aceleradores + topología) |
| `HardwareTarget` | Datos del host + helpers `has`, `optimal_width`, `worker_threads` |
| `ComputeEngine` | Fachada: `parallel_transform`, `run_gpu_or_cpu`, `load_max_model` |
| Motores de sondeo | `_has_token_simd`, `_cpuid`, `_probe_x86_64`, `_DT_RULES`, `_probe_dt_and_isa` |
| Inicializador | `create_compute_engine` |

**Patrón de diseño observado:** separación *datos* (`HardwareTarget`) / *comportamiento* (`ComputeEngine`); detección una vez en `create_compute_engine`; especialización por arquitectura con `comptime if CompilationTarget.is_*()`; fallback a CPU en `run_gpu_or_cpu`. Este patrón es **correcto** y se conserva en tux-framework.

### 2.3. Fortalezas <a id="s2-3"></a>

- **Modelo de dominio cerrado:** `enum` para arquitecturas, fabricantes, backends y microarquitecturas evita cadenas mágicas y permite `match` exhaustivo (alineado con Mojo 1.3).
- **Tabla declarativa de Device Tree:** `_DT_RULES` (23 reglas) cubre RK3588/3576/356x/3399, Allwinner sun55i/sun50i, BCM2712/2711, Tegra, Snapdragon, Genio, Exynos, imx, K3, Loongson, SpacemiT, Sophgo, StarFive, T-Head. Es un patrón escalable y de bajo coste.
- **Gating en compilación:** `comptime if has_accelerator()` y `comptime if CompilationTarget.is_x86()` evitan código muerto y errores de compilación en hosts sin GPU.
- **Ancho SIMD derivado de `simd_width_of` y `optimal_width[dtype]`:** buena base para portabilidad vectorial.
- **Heurística híbrida P/E:** `worker_threads()` reserva un 25 % en CPUs con `HYBRID_CORES` para evitar contención, coherente con la guía de hardware híbrido.
- **Reutilización de `std.algorithm`:** `parallelize` y `vectorize` en lugar de hilos manuales.
- **Integración MAX:** `load_max_model` usa `InferenceSession.load`, punto de entrada natural para NPU/GPU vía MAX.

### 2.4. Defectos y brechas <a id="s2-4"></a>

Se agrupan por severidad y ámbito.

#### Bloqueantes de compilación

| ID | Ámbito | Defecto | Corrección propuesta |
|---|---|---|---|
| B1 | Inicializador | `create_compute_engine(mut self)` declarado **como función libre** pero con parámetro `self` | Convertirlo en método de un `struct Runtime` o quitar `self` y recibir `var rt: Runtime` |
| B2 | Formateo | **Pérdida de indentación** en el bloque de sondas y texto espurio colado en el código | Reindentar el bloque; eliminar la línea espuria |
| B3 | Símbolos de plataforma | Símbolos **no definidos** para lectura de sistema: `_get_sysinfo`, `_get_nprocs`, `_path_exists`, `_read_file`, `SYSTEM_PATHS_*` | Definir un módulo `sysfs`/`procfs` con constantes y lectura segura |
| B4 | Ancho SIMD | `simd_width_ofDType.uint8` — falta la invocación correcta `simd_width_of[DType.uint8]()` | Corregir la expresión |
| B5 | Propiedad | `return ComputeEngine(target^)` usa transferencia (`^`) sobre `target` ya movido en el constructor | Revisar semántica de propiedad; construir explícitamente |

#### Defectos funcionales / semánticos

| ID | Ámbito | Defecto | Impacto |
|---|---|---|---|
| F1 | Bucle SIMD | `parallel_transform` **no gestiona cola**: asume `size` múltiplo del ancho SIMD; `vectorize` no verifica el resto | Riesgo de escritura fuera de rango |
| F2 | Umbrales | Umbral `16384` **duro** en dos lugares | Resuelto en F5: `CostModel.measure_empirical` y `discover(calibrate=True)` calculan el umbral con mediciones reales (default conservador si el staging no compensa) |
| F3 | Errores | `except:` genérico captura cualquier error y lo silencia | Oculta fallos reales; Mojo 1.3 penaliza errores no tipados |
| F4 | Contexto | Contextos de dispositivo creados dentro de `try` y descartados | Contexto por llamada = *overhead* y posible fuga de recursos |
| F5 | Sesión MAX | Se crea una `InferenceSession` y se devuelve el `Model` **descartando la sesión** | Resuelto en Fase III-B: `MaxModel` es propietario conjunto de contexto, modelo compilado y modelo inicializado |
| F6 | Planificación | `worker_threads` usa `(nprocs*3)//4` fijo para híbridos | No medido; ignora afinidad de nodos NUMA |
| F7 | Detección RVV | Búsqueda del token `"v"` literal en `cpuinfo` | Falso positivo casi seguro; debe usarse `riscv_hwprobe` / `isa` parseada |
| F8 | Sonda x86 | Incompleta: sin **AVX10.2** (CPUID `0x24`), sin `SME`, sin tamaños de caché ni `HWCAP` | Capacidades subestimadas o mal clasificadas |
| F9 | Sonda ARM | No consulta `getauxval(AT_HWCAP/AT_HWCAP2)` ni `sysctl` de Apple | Depende de parseo textual frágil |
| F10 | GPU/NPU | Detección por existencia de rutas `/dev/dri/renderD128` y `/dev/nvidia0` | No enumera dispositivos reales ni sus capacidades (VRAM, compute capability, subgrupos) |
| F11 | Modelo de datos | `HardwareTarget` sin máscara de espacios de memoria, ancho de banda, afinidad NUMA por dispositivo ni IDs de dispositivo | Insuficiente como base del modelo de memoria (§10) |
| F12 | Capacidades | `HWCap` como `struct` de constantes `comptime` en vez de un tipo dedicado | Sin seguridad de tipos ni operaciones encapsuladas |

#### Brechas de arquitectura (no cubiertas en el prototipo)

- **No existe** subsistema de memoria heterogénea (espacios, asignadores, zero-copy, coherencia).
- **No existe** modelo asíncrono (colas, eventos, grafos, tareas).
- **No existe** registro de kernels ni tabla de dispatch congelada.
- **No existe** modelo de plugin/backend externo (ABI).
- **No existe** modelo de errores tipado.
- **No existe** política de KAT/self-test como compuerta de activación.

### 2.5. Matriz de trazabilidad requisito → brecha <a id="s2-5"></a>

| Requisito de la petición | Cobertura actual | Brecha | Sección que la resuelve |
|---|---|---|---|
| Programación transparente x86/ARM/RISC-V | Parcial (`enum Arch`, sondas) | Detección frágil, sin dispatch | §8, §9 |
| Soporte GPU/FPGA/DSP/dedicados | Parcial (bits `HWCap`, `Backend`) | Sin enumeración ni ciclo de vida | §8.2, §12 |
| API simple e intuitiva | No | Sin fachada pública | §7.1 |
| Definiciones de interfaces | Parcial (structs internos) | Sin traits ni contratos | §7.3 |
| Detección automática | Parcial | Unificar y ampliar | §8 |
| Dispatch dinámico | No | Tabla congelada + coste | §9 |
| Memoria heterogénea | No | Espacios, arenas, zero-copy | §10 |
| Ejecución asíncrona | Parcial (`enqueue_*` de MAX) | Modelo unificado | §11 |
| Compatibilidad / rendimiento / portabilidad / mantenibilidad | Parcial (tests) | Requisitos cuantificados | §13 |
| Casos de uso / criterios / plan por fases | No | Definición completa | §14, §15, §16 |

---

<a id="s3"></a>
## 3. Estado del arte y alternativas <a id="s3"></a>

### 3.1. Modelos de programación heterogénea <a id="s3-1"></a>

| Modelo | Idea central | Fortaleza | Limitación relevante para tux-framework |
|---|---|---|---|
| **SYCL 2020** | C++ single-source, *USM* + *buffer/accessor*, backends múltiples | Amplio soporte de dispositivos; USM análogo a CUDA | C++ y toolchain pesada; el modelo *buffer/accessor* da poco control de movimiento |
| **oneAPI / Level Zero** | API de bajo nivel abierta para offload | Diseñada para CPU/GPU/FPGA; *command lists*, coexistencia con OpenCL/Vulkan | Centrada en Intel; capa extra |
| **OpenCL** | Kernel C + runtime ICD | Tipos de dispositivo: CPU, GPU, **accelerator**, **custom** (built-in kernels) | Verboso; memoria unificada no garantizada; ICD con UB al cruzar plataformas |
| **Vulkan Compute** | API gráfica orientada a cómputo | Multi-vendor, subgrupos, command buffers | Muy verboso; fuertemente ligado a GPU |
| **CUDA / HIP** | Vendor-native | Madurez, *streams*, *graphs*, memoria unificada | *Lock-in*; no portable a FPGA/DSP |
| **Kokkos / RAJA / alpaka** | Abstracción C++ de bucles/políticas (`View`, `TeamPolicy`) | Portabilidad de rendimiento HPC | Fricción con `is_device_copyable`, plantillas complejas |
| **MAX hardware plugins** | Mojo + ABI C de driver con `dlopen`; *targets* + *hooks* | Aislar el bring-up de hardware en un directorio; compilador y kernels intactos | Ligado a MAX (pero **adoptable como patrón**) |

> **Observación clave:** el **sistema de plugins de MAX 26.8** (diciembre de 2026) es el patrón más cercano al objetivo de tux-framework: una nueva arquitectura de acelerador se incorpora sin tocar el compilador Mojo ni los kernels, mediante cuatro piezas: `targets`, `hooks`, *compiler plugin* (LLVM/MLIR del vendor) y *driver plugin* (ABI C `M_driver_*`, cargado con `dlopen`). tux-framework adopta exactamente esa descomposición (§12).

### 3.2. Dispatch dinámico y multiversión <a id="s3-2"></a>

Tres estrategias comprobadas:

1. **Especialización en compilación** (`comptime`, `has_accelerator()`, `CompilationTarget.is_*()`): cero coste en runtime; empleada por el runtime de MAX y por tux-framework.
2. **Tabla de punteros congelada en `init`**: un único punto de resolución; coste ~1 llamada indirecta; determinista y apta para WCET.
3. **Multiversión del compilador** (`__attribute__((target_clones))`, GNU `ifunc`): el *linker* resuelve la variante; ideal en C con glibc, pero **no aplica directamente en Mojo**, donde el equivalente es la tabla congelada.

| Estrategia | Coste por llamada | Determinismo | Soporte en Mojo 1.3 |
|---|---|---|---|
| `comptime if` | 0 | Total | **Sí** (nativo) |
| Tabla congelada en `init` | ~1 llamada indirecta | Total tras `init` | **Sí** (propuesta §9) |
| `ifunc` / `target_clones` | ~0 | Total | No (requiere C/ELF) |
| Resolución per-call (string/cap match) | Alto | Bajo (jitter) | Evitar |

**Decisión:** combinar **comptime** para lo estático y **tabla congelada** para lo dinámico; prohibir la resolución en caliente (§18 ADR-01).

### 3.3. Gestión de memoria heterogénea <a id="s3-3"></a>

Patrones adoptados por los principales modelos:

- **Memoria unificada / USM / managed:** un único espacio direccionable (`cudaMallocManaged`, `sycl::malloc_shared`, Metal unified memory, HMM en Linux). Reduce fricción, pero la migración puede ser no determinista.
- **Staging + pinned:** explícito y predecible; controla WCET a costa de copias.
- **Zero-copy vía DMA-BUF:** Linux expone buffers compartidos entre GPU, VPU, NPU y CPU (`/dev/dma_heap`, `/sys/kernel/dmabuf`), evitando copias; se detecta como capacidad `DMA_BUF`.
- **Arenas / pools estáticos:** obligatorios en rutas de tiempo real (sin `malloc` en runtime), coherentes con la regla del proyecto.

tux-framework expone los tres niveles (unified, staging, DMA-BUF) y los selecciona por política y capacidad, nunca por suposición.

### 3.4. Modelos de extensibilidad <a id="s3-4"></a>

| Enfoque | Descripción | Adecuación |
|---|---|---|
| **Plugin de MAX (4 piezas)** | `targets`/`hooks` en Mojo + compilador + driver C `dlopen` | ★★★★★ Reutilizable casi literalmente |
| OpenCL ICD | Loader + drivers externos | ★★★☆☆ Pesado; orientado a kernels C |
| Level Zero | API C abierta, extensible | ★★★★☆ Buen modelo de *command lists* |
| Vulkan layers | Interceptación | ★★☆☆☆ Solo GPU/gráficos |

### 3.5. Tabla comparativa de alternativas <a id="s3-5"></a>

| Criterio | SYCL | Kokkos | OpenCL | CUDA/HIP | MAX Plugins | **tux-framework (propuesto)** |
|---|---|---|---|---|---|---|
| Lenguaje anfitrión | C++ | C++ | C + kernel C | C++/C | **Mojo** | **Mojo 1.3** |
| Transparencia CPU multi-ISA | Media | Alta (HPC) | Baja | Baja | Alta (Mojo) | **Alta** |
| GPU | ✓ | ✓ | ✓ | ✓ | ✓ | **✓** |
| FPGA | △ | ✗ | ✓ (accel) | ✗ | ✓ (plugin) | **✓ (plugin)** |
| DSP | △ | ✗ | ✓ (custom) | ✗ | ✓ (ASIC) | **✓ (plugin)** |
| Memoria unificada | USM | View | parcial | managed | DeviceBuffer/HostBuffer | **Espacios + política** |
| Asincronía | colas/eventos | ejec. | colas/eventos | streams/graphs | enqueue/sync | **streams/events/graphs** |
| Extensibilidad | backends | backends | ICD | vendor | **plugins `dlopen`** | **plugins `dlopen`** |
| Sin asignación en runtime | ✗ | ✗ | ✗ | ✗ | parcial | **✓ (arenas)** |
| Determinismo/WCET | Bajo | Medio | Medio | Medio | Medio | **Alto (dispatch congelado)** |

### 3.6. Lecciones adoptadas <a id="s3-6"></a>

1. **USM/SYCL** → separar *espacios de memoria* del *buffer* y ofrecer `MANAGED` como opción, no como única.
2. **Kokkos** → abstraer la *política de ejecución* (rango, equipo, lanes) sin filtrar la API del backend.
3. **OpenCL** → taxonomía de dispositivos (`CPU`, `GPU`, `ACCELERATOR`, `CUSTOM/DSP`) y *built-in kernels* para bloques fijos.
4. **Vulkan/Level Zero/CUDA Graphs** → **grafos de comandos** como mecanismo de repetición de bajo coste.
5. **MAX plugins** → `targets` + `hooks` + compilador + driver C con `dlopen`.
6. **Multiversión** → tabla congelada + `comptime`; jamás resolución por cadena en caliente.
7. **DMA-BUF** → zero-copy real en Linux; detección por `/dev/dma_heap` y `/sys/kernel/dmabuf`.

---

<a id="s4"></a>
## 4. Visión y principios de diseño <a id="s4"></a>

### 4.1. Visión

> *"Que escribir una operación de cómputo en Mojo 1.3 y ejecutarla en el acelerador más adecuado sea una decisión del runtime, no del programador."*

### 4.2. Principios

| # | Principio | Consecuencia medible |
|---|---|---|
| P1 | **Transparencia por defecto** | El 90 % de los casos se resuelve con 1–3 llamadas del *Tier 0* |
| P2 | **Control sin ceremonia** | *Tier 1* expone dispositivo, stream y espacio de memoria sin reescribir el kernel |
| P3 | **Resolución una sola vez** | `init` congela el plan; el camino caliente no consulta capacidades |
| P4 | **Cero asignación dinámica en rutas críticas** | `malloc` prohibido en `run`/`enqueue`; solo arenas y pools |
| P5 | **Corrección compuerta de rendimiento** | Ningún backend se activa sin superar KAT + self-test + WCET |
| P6 | **Extensibilidad por plugin** | Añadir hardware = añadir un plugin; cero cambios en el núcleo |
| P7 | **Determinismo y WCET acotado** | Dispatch congelado; colas acotadas; presupuesto declarado por kernel |
| P8 | **Tipos cerrados y dispatch exhaustivo** | `enum`/`union` + `match` en Mojo 1.3; sin cadenas mágicas |
| P9 | **Portabilidad real** | Compila y funciona con fallback software en cualquier host |
| P10 | **Observabilidad sin coste** | Contadores de dispatch y tiempos consultables compilados opcionalmente |

---

<a id="s5"></a>
## 5. Arquitectura propuesta <a id="s5"></a>

### 5.1. Diagrama de capas <a id="s5-1"></a>

```mermaid
flowchart TB
    subgraph L5["Capa 5 · API pública (Tier 0/1)"]
        A1["hal.map / reduce / matmul / crc"]
        A2["Runtime, Device, Stream"]
    end

    subgraph L4["Capa 4 · Planificación y ejecución"]
        B1["Dispatch congelado"]
        B2["Modelo de coste"]
        B3["Colas · Streams · Events · Graphs"]
    end

    subgraph L3["Capa 3 · Memoria heterogénea"]
        C1["Espacios: HOST/DEVICE/MANAGED/DMA_BUF"]
        C2["Arenas y pools"]
        C3["Política de colocación/migración"]
    end

    subgraph L2["Capa 2 · Contratos (traits)"]
        D1["Device"]
        D2["Allocator"]
        D3["Kernel"]
        D4["Backend"]
    end

    subgraph L1["Capa 1 · Modelo de capacidades"]
        E1["Arch / Vendor / MicroArch / OS"]
        E2["CapabilitySet (HWCap)"]
        E3["DeviceDescriptor / DeviceGraph"]
    end

    subgraph L0["Capa 0 · Descubrimiento y plugins"]
        F1["Sondas: CPUID · DT · HWCAP · hwprobe · sysfs"]
        F2["Plugin loader (dlopen)"]
        F3["Driver ABI C · Compiler hooks"]
    end

    L5 --> L4 --> L3 --> L2 --> L1 --> L0
```

**Flujo de dependencias:** las capas superiores solo conocen los contratos de la capa 2; las implementaciones viven en plugins (capa 0). Esto garantiza que añadir un backend no modifique el núcleo.

### 5.2. Diagrama de componentes <a id="s5-2"></a>

```mermaid
flowchart LR
    subgraph Core["tux_framework.core"]
        RT[Runtime]
        CAP[CapabilityModel]
        REG[KernelRegistry]
        DSP[DispatchTable]
        COST[CostModel]
    end

    subgraph Memory["tux_framework.memory"]
        AR[ArenaAllocator]
        POL[PlacementPolicy]
        ZC[ZeroCopyBridge]
        BUF[Buffer/DType]
    end

    subgraph Exec["tux_framework.exec"]
        Q[TaskQueue]
        ST[Stream]
        EV[Event]
        GR[CommandGraph]
    end

    subgraph Plugins["tux_framework.plugin"]
        PL[PluginLoader]
        AB[BackendImpl]
    end

    subgraph Backends["Backends"]
        CPU[CPU SIMD]
        GPU[GPU / MAX]
        NPU[NPU / MAX Engine]
        FPGA[FPGA]
        DSP[DSP]
    end

    RT --> CAP
    RT --> DSP
    RT --> REG
    DSP --> COST
    DSP --> Backends
    REG --> Backends
    Memory --> Core
    Exec --> Core
    Plugins --> Core
    Plugins --> Backends
    Backends --> Q
    Backends --> AR
```

**Materialización actual en tres componentes** (dependencias acíclicas):

| Componente | Carpeta (`-I`) | Paquetes | Dependencias |
|---|---|---|---|
| Común runtime-agnóstico | `src/tux_framework_common` (`-I src/tux_framework_common`) | `contracts`, `memory`, `integrity` | solo `std.*` |
| HAL Mojo nativo | `src/tux_framework` (`-I src`) | `tux-framework.*` (`api`, `core`, `sys`, `memory`, `exec`, `dispatch`, `plugin`, `backend`, `crc`, `crypto`, `ipc`, `rt`, `wire`, `gpu`) | `tux_framework_common` |
| MAX/GPU/inferencia | `src/tux_framework_gpu` (`-I src/tux_framework_gpu`) | `runtime`, `kernels`, `operators`, `inference`, `facade` | `max.*`, `tux_framework_common` |

Al diagrama anterior se añaden las capas de plataforma del HAL nativo, genéricas
para cualquier consumidor: `ipc/` (SHM ABI `0x000230` + UDS `SCM_RIGHTS` + broker TuxCoreRT v0.1),
`wire/` (codec LE + CRC de dos segmentos con recombinación GF(2)), `rt/`
(`TscClock` Q32.32, `LatencyHistogram`, `Watchdog`, scheduling `SCHED_FIFO` y
política de tiempo real duro/blando `policy.mojo`), `exec/queue` (`MpmcQueue`,
`SeqLock`, `SnapshotAB`) y el motor asíncrono determinista `exec/{reactor,
executor,coro_ops}` (reactor `io_uring`/`epoll`/`kqueue`/`busy`, `HalExecutor`
con anillo fijo de 64 ranuras, watchdog WCET, cuarentena y primitivas
`__async`/`__await` confinadas), junto con `integrity/fec` (GF(2⁸) y
Reed-Solomon) en el componente común.

### 5.3. Ciclo de vida de un dispositivo <a id="s5-3"></a>

```mermaid
stateDiagram-v2
    [*] --> Descubierto: sonda (sysfs/CPUID/DT)
    Descubierto --> Validado: KAT + self-test
    Validado --> Registrado: driver plugin cargado
    Registrado --> Idle
    Idle --> Prestado: buffer asignado
    Prestado --> Idle: buffer liberado
    Idle --> Sincronizando: event.wait / stream.sync
    Sincronizando --> Idle
    Idle --> Error: fallo de runtime
    Error --> Cuarentena: marcado no saludable
    Cuarentena --> [*]: fallback a CPU
    Registrado --> [*]: shutdown (dlclose)
```

### 5.4. Flujo de extremo a extremo <a id="s5-4"></a>

```mermaid
sequenceDiagram
    autonumber
    participant U as Usuario (Mojo)
    participant RT as Runtime
    participant CAP as Capabilities
    participant DSP as Dispatch
    participant MEM as Memory
    participant EX as Exec
    participant DEV as Device/Plugin

    U->>RT: Runtime.discover()
    RT->>CAP: sondear CPU + aceleradores
    CAP-->>RT: DeviceGraph + CapabilitySet
    RT->>DSP: construir y congelar tabla
    DSP-->>RT: plan por (op, dtype, tier)
    U->>RT: hal.map(kernel, src, dst)
    RT->>DSP: resolver plan
    DSP->>MEM: ensure_placeable(src,dst)
    MEM->>DEV: alloc/migrate (o DMA-BUF)
    RT->>EX: enqueue(run, args)
    EX->>DEV: launch
    EX-->>U: Event/Task
    U->>EX: task.wait()
    EX->>DEV: synchronize
    DEV-->>U: resultado
```

---

<a id="s6"></a>
## 6. Modelo de capacidades y tipos base <a id="s6"></a>

Se formaliza el modelo de dominio del proyecto con las capacidades de Mojo 1.3.

### 6.1. Arquitectura, vendor, backend y microarquitectura

```mojo
enum Arch(Equatable, ImplicitlyCopyable):
    case x86_64
    case arm64
    case riscv64
    case loongarch64
    case unknown

enum OS(Equatable, ImplicitlyCopyable):
    case linux
    case macos
    case other

enum DeviceKind(Equatable, ImplicitlyCopyable):
    case cpu
    case gpu
    case fpga
    case dsp
    case accelerator      # NPU / ASIC dedicado

enum Vendor(Equatable, ImplicitlyCopyable):
    case intel
    case amd
    case hygon
    case zhaoxin
    case apple
    case hisilicon
    case phytium
    case rockchip
    case allwinner
    case broadcom
    case nvidia
    case qualcomm
    case mediatek
    case samsung
    case ampere
    case nxp
    case ti
    case loongson
    case spacemit
    case sophgo
    case starfive
    case thead
    case unknown

enum MicroArch(Equatable, ImplicitlyCopyable):
    case generic
    case intel_haswell_broadwell
    case intel_skylake_comet
    case intel_alder_raptor
    case intel_meteor_arrow_lunar
    case amd_zen3
    case amd_zen4
    case amd_zen5
    case apple_m_series
    case rockchip_rk3588
    case rockchip_rk3576
    case arm_cortex_a76
    case riscv_x100
    case unknown

enum BackendId(Equatable, ImplicitlyCopyable):
    case software
    case cpu_simd
    case cuda
    case rocm
    case level_zero
    case metal
    case vaapi
    case video_toolbox
    case rkmpp
    case v4l2_stateless
    case cedrus
    case nvdec
    case cann
    case sophon
    case opencl
    case xrt
    case unknown
```

> **Separación clave de responsabilidades:** `DeviceKind` clasifica la *forma* del dispositivo; la gestión concreta (VAAPI, RKMPP, CANN…) se modela en un `BackendId` aparte. El modelo de partida mezclaba backends de *cómputo* con offload de *vídeo* (RKMPP, V4L2, CEDRUS, NVDEC). tux-framework separa **clase de dispositivo** de **proveedor de backend**.

### 6.2. Conjunto de capacidades tipado

```mojo
@fieldwise_init
struct CapabilitySet(Equatable, ImplicitlyCopyable):
    var bits: UInt64

    comptime AVX: UInt64      = 1 << 0
    comptime AVX2: UInt64     = 1 << 1
    comptime AVX512: UInt64   = 1 << 2
    comptime AVX10: UInt64    = 1 << 3
    comptime AMX: UInt64      = 1 << 4
    comptime NEON: UInt64     = 1 << 5
    comptime SVE: UInt64      = 1 << 6
    comptime SVE2: UInt64     = 1 << 7
    comptime SME: UInt64      = 1 << 8
    comptime RVV: UInt64      = 1 << 9
    comptime LSX: UInt64      = 1 << 10
    comptime LASX: UInt64     = 1 << 11
    comptime FP64: UInt64     = 1 << 12

    # Aceleradores
    comptime GPU_COMPUTE: UInt64     = 1 << 16
    comptime NPU: UInt64             = 1 << 17
    comptime FPGA: UInt64            = 1 << 18
    comptime DSP: UInt64             = 1 << 19

    # Memoria y sistema
    comptime DMA_BUF: UInt64         = 1 << 24
    comptime UNIFIED_MEM: UInt64     = 1 << 25
    comptime IO_URING: UInt64        = 1 << 26
    comptime HYBRID_CORES: UInt64    = 1 << 27
    comptime CK_COHERENT: UInt64     = 1 << 28

    @inline(.always)
    def has(self, cap: UInt64) -> Bool:
        return (self.bits & cap) != 0

    @inline(.always)
    def join(self, other: CapabilitySet) -> CapabilitySet:
        return CapabilitySet(self.bits | other.bits)

    @inline(.always)
    def without(self, cap: UInt64) -> CapabilitySet:
        return CapabilitySet(self.bits & ~cap)
```

### 6.3. Descriptor de dispositivo y grafo de dispositivos

```mojo
from std.math import max
from std.sys.info import size_of

@fieldwise_init
@align(64)
struct DeviceDescriptor(Copyable, Movable):
    var id: UInt32
    var kind: DeviceKind
    var arch: Arch
    var vendor: Vendor
    var uarch: MicroArch
    var backend: BackendId
    var caps: CapabilitySet
    var simd_bytes: Int
    var cache_line: Int            # típico 64 (Apple 128)
    var mem_spaces: UInt32         # máscara de MemorySpace
    var memory_bytes: UInt64
    var mem_bandwidth_gbps: UInt16
    var compute_gflops: UInt16
    var numa_node: Int16
    var healthy: Bool

    @inline(.always)
    def optimal_width[dtype: DType](self) -> Int:
        return max(self.simd_bytes // size_of[dtype](), 1)
```

`DeviceGraph` es una colección **inmutable** tras `discover()` de `DeviceDescriptor`, indexada por `id`, con consultas deterministas (`by_kind`, `by_caps`, `preferred_for`). Se evita cualquier búsqueda en tiempo de ejecución sobre estructuras dinámicas.

---

<a id="s7"></a>
## 7. Interfaces y contratos del API <a id="s7"></a>

### 7.1. API pública (Tier 0 — fricción mínima) <a id="s7-1"></a>

Fachada orientada a la tarea, sin exponer dispositivo ni stream salvo que se pida.

```mojo
from tux-framework import hal, Kernel, Config

# 1) Inicialización explícita (opcional; perezosa si se omite)
var rt = hal.discover()                  # sondea y congela el plan

# 2) Operación transparente: elige CPU SIMD, GPU o acelerador
var out = hal.map(vector_scale, src=a, dst=b, cfg=Config.auto())

# 3) Reducciones y operaciones compuestas
var s = hal.reduce(vector_sum, input=x)

# 4) Aceleración de integridad (reutiliza el catálogo CRC del proyecto)
var crc = hal.crc32c(buf=frame, init=0xFFFFFFFF)

# 5) Inferencia con MAX (delega en max.engine)
var y = hal.infer(model="model.m", inputs=tensors)
```

**Reglas de fricción mínima:**

- `Config.auto()` es el valor por defecto; el usuario **no** elige dispositivo.
- Los errores son tipados (§7.4) y **no** silencian el fallo del acelerador: se degrada a CPU y se reporta en el diagnóstico.
- La sobrecarga de `hal.map` en régimen es de una llamada al plan congelado.

### 7.2. API explícita (Tier 1 — control) <a id="s7-2"></a>

Para casos que requieren fijar dispositivo, espacio de memoria o solapamiento:

```mojo
var dev = rt.device(kind=DeviceKind.gpu, prefer=Vendor.nvidia)
var stream = dev.stream()

var a_dev = dev.allocate[dtype = .float32, space = .device](len = n)
a_dev.copy_from(a_host)                 # enqueue, asíncrono

var task = stream.enqueue(
    kernel = vector_scale,
    args = (a_dev, b_dev, n),
    grid = Dim(n, 256),
)
var ev = task.event()

stream2.wait(ev)                        # dependencia entre streams
var result = task.wait()                # sincroniza y devuelve
```

### 7.3. Contratos internos (Tier 2 — traits) <a id="s7-3"></a>

```mermaid
classDiagram
    class Device {
        <<trait>>
        +descriptor() DeviceDescriptor
        +kind() DeviceKind
        +caps() CapabilitySet
        +stream() Stream
        +allocate(len, dtype, space) Buffer
    }
    class Allocator {
        <<trait>>
        +allocate(bytes, align) Pointer
        +deallocate(ptr)
        +copy(dst, src, bytes)
        +map(ptr) Pointer
    }
    class Kernel {
        <<trait>>
        +name() StaticString
        +kats() List[Kat]
        +wcet_ns(elements) UInt32
        +launch(ctx, args)
    }
    class Backend {
        <<trait>>
        +id() BackendId
        +devices() List[DeviceDescriptor]
        +create_device(id) Device
        +compile(kernel, target) CompiledKernel
    }
    class Executor {
        <<trait>>
        +enqueue(cmd) Event
        +synchronize()
        +capture() CommandGraph
    }

    Device --> Stream
    Device --> Allocator
    Backend --> Device
    Backend --> Kernel
    Device --> Executor
```

#### `Device`

```mojo
trait Device:
    def descriptor(self) -> DeviceDescriptor
    def kind(self) -> DeviceKind
    def caps(self) -> CapabilitySet
    def stream(self) -> Stream
    def allocate[
        dtype: DType, space: MemorySpace
    ](mut self, len: Int) raises -> Buffer[dtype, space]
    def synchronize(self) -> None
```

#### `Allocator`

```mojo
from std.memory import ImmPointer, MutPointer
from std.origin import ImmUntrackedOrigin, MutUntrackedOrigin

trait Allocator:
    def allocate(mut self, bytes: Int, align: Int) raises -> MutPointer[UInt8, MutUntrackedOrigin]
    def deallocate(self, ptr: MutPointer[UInt8, MutUntrackedOrigin]) -> None
    def copy(
        self,
        dst: MutPointer[UInt8, MutUntrackedOrigin],
        src: ImmPointer[UInt8, ImmUntrackedOrigin],
        bytes: Int,
    ) -> None
    def map(self, ptr: MutPointer[UInt8, MutUntrackedOrigin]) raises -> MutPointer[UInt8, MutUntrackedOrigin]
```

#### `Kernel`

```mojo
trait Kernel:
    @staticmethod
    def name() -> StaticString
    @staticmethod
    def required_caps() -> CapabilitySet
    @staticmethod
    def kats() -> List[KatResult]
    @staticmethod
    def wcet_ns(elements: Int) -> UInt32
    @staticmethod
    def launch(ctx: KernelContext, args: KernelArgs) raises -> None
```

#### `Backend`

```mojo
trait Backend:
    def id(self) -> BackendId
    def discover(self) -> List[DeviceDescriptor]
    def create_device(self, id: UInt32) raises -> Device
    def compile[k: Kernel](self, target: DeviceDescriptor) raises -> CompiledKernel
```

### 7.4. Tipos de error y semántica <a id="s7-4"></a>

Mojo 1.3 permite `try` con **múltiples `except` tipados**. tux-framework define una jerarquía cerrada:

```mojo
enum HalErrorKind(Writable):
    case not_found           # no hay dispositivo/clase disponible
    case not_supported       # capacidad requerida ausente
    case out_of_memory
    case invalid_argument
    case device_fault
    case kat_failed
    case wcet_exceeded
    case timeout
    case plugin_load_failed

@fieldwise_init
struct HalError(Copyable, Writable):
    var kind: HalErrorKind
    var detail: String
    var device: Int32

    def write_to(self, mut writer: Some[Writer]):
        writer.write("HalError(", self.kind, ": ", self.detail, ")")
```

**Semántica de degradación:**

| Situación | Comportamiento |
|---|---|
| Acelerador preferido no disponible | Degradar a siguiente tier; registrar `fallback` en diagnóstico |
| KAT falla en un backend | Ese backend se marca `healthy = false` y se excluye de la tabla |
| OOM en device | Intentar `MANAGED`; si no, staging en host; si no, `out_of_memory` |
| Timeout en `task.wait()` | `HalError.kind = timeout`; la tarea puede cancelarse (§11.5) |
| `plugin_load_failed` | Continuar con los backends ya validados |

### 7.5. Decoradores, metaprogramación y especialización <a id="s7-5"></a>

Mojo 1.3 combina decoradores, parámetros en compilación (`comptime`) y traits para construir abstracciones de **coste cero**. tux-framework los usa de forma sistemática para que la transparencia no implique penalización en el camino caliente.

#### 7.5.1. Catálogo de decoradores y su uso en tux-framework

| Decorador / mecanismo | Semántica | Uso en tux-framework | Impacto en rendimiento |
|---|---|---|---|
| `@inline(.always)` | Fuerza la expansión en el punto de llamada (`@always_inline` es legado; se prefiere `@inline`) | `CapabilitySet.has()`, `DispatchTable.resolve()`, helpers SIMD | Elimina el coste de llamada en el dispatch |
| `@inline(.never)` | Impide la expansión (`@no_inline` es legado) | Rutas frías: carga de plugins, diagnóstico, errores | Mantiene el `icache` del camino caliente |
| `@inline(policy)` + `InlineLevel` | Nivel de inline elegido en compilación con un parámetro `comptime` | Políticas de inline por kernel o por backend | Ajuste fino sin ramas |
| `@fieldwise_init` | Genera inicializador campo a campo | `DeviceDescriptor`, `DispatchSlot`, `Config`, `HalError` | Reduce código repetitivo y errores |
| `@align(64)` | Alinea el struct a 64 bytes | Descriptores DMA, `DeviceDescriptor`, estructuras de caché | Evita falsa compartición y accesos no alineados |
| `@implicit` | Permite conversión implícita en constructores | `Config` desde valores simples | Ergonomía sin coste |
| `@staticmethod` | Método estático en traits y structs | `Kernel.name()`, `Kernel.kats()`, `Kernel.wcet_ns()` | Permite metadatos en compilación |
| `@export("name")` + `abi(.c)` | Exporta el símbolo con convención C | Entradas C ABI de plugins de driver | Frontera C sin coste de adaptador |
| `@deprecated("msg")` / `@doc_hidden` | Gobierno del API | Versionado de fachadas y detalles internos | Sin impacto en ejecución |
| `@unavailable` | Uso intencional bloqueado con error de compilación | APIs retiradas | Sin impacto en ejecución |
| `comptime` / `comptime if` | Evaluación en compilación | Especialización por arquitectura, `has_accelerator()`, `simd_width_of` | Elimina ramas y código inviable |
| `comptime for` | Desenrollado de bucles en compilación | Tablas de reglas, reducciones SIMD | Sin bucle de control en runtime |
| `comptime match` | Dispatch por tipo/parámetro en compilación | Selección de kernel por `dtype`, ancho o tier | Genera solo el brazo elegido |
| `llvm_intrinsic["...", T](...)` | Llama a un intrínseco de LLVM | `popcount`, `pclmulqdq`, operaciones de bitmask | Acceso directo a la ISA |
| `__mlir_op` / MLIR en línea (`__mlir_type`, `__mlir_attr`) | Operaciones MLIR y dialecto `llvm.*` (incluye ensamblador en línea) | `CPUID`, intrínsecos sin wrapper, operaciones de bajo nivel | Control exacto de registros; Mojo 1.3 no expone `inlined_assembly` como función pública |
| Closures con lista de capturas `{mut, imm, var}` | Comportamiento parametrizado sin `@parameter` | Cuerpos de `vectorize` y `parallelize`, callbacks | Código especializado sin objetos falsos |

#### 7.5.2. Ejemplos idiomáticos

**Inline del camino caliente y `@inline(.never)` de la ruta fría:**

```mojo
from std.os import abort

struct DispatchTable:
    # ...

    @inline(.always)
    def resolve(self, op: OpId, elems: Int, dev: DeviceDescriptor) -> DispatchSlot:
        guard self._frozen else:
            _fail_unfrozen()
        return self._slots[self._index(op, dev)]

@inline(.never)
def _fail_unfrozen():
    abort("DispatchTable no congelada: llame a Runtime.discover()")
```

**Especialización por parámetro y closure para `vectorize` (1.3):**

```mojo
from std.algorithm.functional import vectorize
from std.sys.info import simd_width_of
from std.memory import ImmPointer, MutPointer

@inline(.always)
def scale_kernel[
    dtype: DType,
    width: Int = simd_width_of[dtype](),
](
    src: ImmPointer[Scalar[dtype], _],
    dst: MutPointer[Scalar[dtype], _],
    n: Int,
):
    def _body[w: Int](idx: Int) {mut dst, imm src}:
        dst.unsafe_store[width=w](
            idx, src.unsafe_load[width=w](idx) * Scalar[dtype](2)
        )

    # vectorize trata el resto (n % width) con iteraciones de ancho 1
    vectorize[width](n, _body)
```

**Intrínseco LLVM con fallback en compilación:**

```mojo
from std.sys.info import CompilationTarget
from std.sys.intrinsics import llvm_intrinsic

@inline(.always)
def popcount64(x: UInt64) -> Int:
    comptime if CompilationTarget.is_x86() or CompilationTarget.is_arm():
        return Int(llvm_intrinsic["llvm.ctpop.i64", UInt64, has_side_effect=False](x))
    return _popcount64_swar(x)
```

**Inicialización declarativa y metadatos en compilación:**

```mojo
@fieldwise_init
struct KatCase(Copyable, Movable):
    var name: StaticString
    var expected: UInt64

comptime KATS = [
    KatCase("CRC-32/ISO-HDLC", 0xCBF43926),
    KatCase("CRC-32C/iSCSI", 0xE3069283),
    KatCase("CRC-32/AUTOSAR", 0x1697D06A),
]
```

**Exportación para la frontera C de plugins:**

```mojo
from std.memory import OpaquePointer
from std.origin import MutUnsafeUntrackedOrigin

@export("tux_framework_driver_entry")
def tux_framework_driver_entry() abi(.c) -> OpaquePointer[MutUnsafeUntrackedOrigin]:
    return _driver_vtable_ptr()
```

#### 7.5.3. Reglas de uso

- Un decorador solo se aplica si **elimina trabajo medible**; toda adición de `@inline(.always)` debe justificarse contra `Ir` (instrucciones retiradas).
- Las rutas de error, diagnóstico y carga de plugins usan `@inline(.never)`.
- `llvm_intrinsic` requiere fallback portable y prueba de equivalencia en KAT.
- La especialización por `comptime` no debe multiplicar binarios sin control: se limita a las combinaciones `(dtype, ancho)` realmente soportadas.
- `@align(64)` se aplica a descriptores DMA y estructuras compartidas con el dispositivo.

### 7.6. Patrones de diseño nativos <a id="s7-6"></a>

tux-framework emplea patrones propios del modelo de Mojo, evitando los de C/C++ que no encajan con su sistema de tipos y propiedad.

| Patrón | Mecanismo Mojo | Aplicación en tux-framework |
|---|---|---|
| **Type-state en parámetros** | Parámetros `comptime` | `Buffer[dtype, space]`, `Kernel[op, tier]`: el estado inválido no compila |
| **Policy-based design** | Traits + genéricos | `ArenaAllocator`/`PinnedAllocator`, `PlacementPolicy`, `Executor` |
| **Sum types exhaustivos** | `enum` + `union` + `match` | `DeviceHandle`, `TaskResult`, `HalErrorKind`; el compilador exige cubrir todos los casos |
| **Dispatch estático vs dinámico** | Genéricos/ptrs vs vtable congelada | Estático para `comptime`; dinámico únicamente en la tabla congelada |
| **Despacho por tabla declarativa** | `Array[T, N]` `comptime` | Reglas de Device Tree, KATs, mapa `OpId → slot` |
| **Inmutabilidad tras `init`** | `Bool _frozen` + `guard` | `DispatchTable`, `DeviceGraph`, `DeviceDescriptor.healthy` |
| **Propiedad y RAII** | `Movable`, `Copyable`, `__deinit__`, `deinit`, orígenes interiores | `Buffer` libera vía su `Allocator`; `Buffer.view()` devuelve `Span` acotado |
| **Errores tipados** | `raises`, `try`/`except` múltiple | `HalError` con degradación explícita (§7.4) |
| **Configuración fluida** | Struct + métodos encadenados | `Config.auto().with_device(...).with_policy(...)` |
| **Cadena de responsabilidad** | `match` sobre `union` | `device → allocator → stream → kernel` |

**Ejemplo de tipo suma para dispositivos y dispatch exhaustivo:**

```mojo
union DeviceHandle(Movable):
    case cpu(CpuDevice)
    case gpu(GpuDevice)
    case npu(NpuDevice)
    case fpga(FpgaDevice)
    case dsp(DspDevice)

@inline(.always)
def enqueue_any(handle: DeviceHandle, cmd: Command) raises -> Task:
    match handle:
        case .cpu(var d):
            return d.stream().enqueue(cmd)
        case .gpu(var d):
            return d.stream().enqueue(cmd)
        case .npu(var d):
            return d.stream().enqueue(cmd)
        case .fpga(var d):
            return d.stream().enqueue(cmd)
        case .dsp(var d):
            return d.stream().enqueue(cmd)
```

**Type-state para no cruzar espacios de memoria por error:**

```mojo
from std.memory import MutPointer
from std.origin import MutUntrackedOrigin

# El espacio es un parámetro de compilación: pasar un buffer DEVICE a una operación
# que exige MANAGED se detecta en compilación, no en ejecución.
struct Buffer[dtype: DType, space: MemorySpace](Movable):
    var _ptr: MutPointer[Scalar[Self.dtype], MutUntrackedOrigin]
    var _len: Int
    var _alloc: AllocatorRef
    var _device: Int32

    @inline(.always)
    def memory_space(self) -> MemorySpace:
        return Self.space
    # ...
```

### 7.7. Funcionalidades avanzadas de MAX 26.8 <a id="s7-7"></a>

MAX 26.8 aporta la capa de ejecución sobre aceleradores que tux-framework envuelve tras su fachada. Las capacidades relevantes se organizan en cuatro bloques.

#### 7.7.1. Host de GPU (`max.gpu.host`)

| Tipo / método | Función | Uso en tux-framework |
|---|---|---|
| `DeviceContext` | Contexto de dispositivo (GPU/CPU) | Contexto por dispositivo, creado una vez en `discover()` |
| `DeviceBuffer[dtype]` | Buffer en memoria del dispositivo | `Buffer` con `space = DEVICE` |
| `HostBuffer[dtype]` | Buffer espejo en host | Staging y `map_to_host()` |
| `enqueue_create_buffer[dtype](len)` | Asignación asíncrona | Arena/pool de dispositivo pre-reservado |
| `enqueue_create_host_buffer[dtype](len)` | Buffer espejo en host | Staging y `map_to_host()` |
| `enqueue_copy(dst_buf=..., src_buf=...)` | Copia host↔device o device↔device | Política `place_staging` |
| `compile_function[kernel]()` | Compila un kernel para el `DeviceContext` | Registro de kernels en `init` |
| `enqueue_function(...)` | Lanza un kernel (`grid_dim`, `block_dim`) | `stream.enqueue()` |
| `synchronize()` | Espera a las operaciones encoladas | `task.wait()` / `stream.synchronize()` |
| `map_to_host()` / `enqueue_copy_to/from` | Mapeo y copias de conveniencia | `Buffer.view()` y copias explícitas |

```mojo
from max.gpu.host import DeviceContext
from std.math import ceildiv

# Adaptador tux-framework sobre MAX: compila una vez y reutiliza el kernel
with DeviceContext() as ctx:
    var host_a = ctx.enqueue_create_host_buffer[.float32](n)
    var dev_a = ctx.enqueue_create_buffer[.float32](n)
    for i in range(n):
        host_a[i] = Float32(i)
    ctx.enqueue_copy(dst_buf=dev_a, src_buf=host_a)

    var compiled = ctx.compile_function[scale_kernel]()
    ctx.enqueue_function(
        compiled,
        dev_a,
        n,
        grid_dim=ceildiv(n, 256),
        block_dim=256,
    )
    ctx.synchronize()
```

> **Nota de implementación (separación modular):** tux-framework materializa este
> bloque en `src/tux_framework_gpu/`: `GpuSession` (`runtime/session.mojo`, implementa
> `GpuProvider`) posee un `GpuState` (`runtime/state.mojo`) con un
> `DeviceContext` único y kernels precompilados una sola vez;
> `DeviceTensor[dtype]` (`operators/buffer.mojo`) encapsula un
> `DeviceBuffer[dtype]` RAII; las operaciones sobre punteros host usan
> `enqueue_copy(d_buf, src_ptr)` y `reduce` combina `warp.sum` + memoria
> compartida (`unsafe_stack_allocation[..., address_space=.shared]`) con una
> fase fija de parciales (determinista). La capa HAL Mojo no importa `max.*`:
> recibe el proveedor por `GpuProvider` en `discover_with_gpu`, `scale_f32_gpu`
> y `reduce_f32_gpu`. El umbral de offload sigue viviendo en el `CostModel`;
> las operaciones sobre tensores de dispositivo no aplican umbral porque no
> cruzan el bus host. Estructura y builds en `docs/MODULARIZACION-tux-framework.md`.

#### 7.7.2. Modelo de kernel y primitivas GPU

- `max.gpu` expone `thread_idx`, `block_idx`, `block_dim`, `grid_dim`, `barrier()` y primitivas de *warp* (votación, reducción) con soporte multi-vendor.
- tux-framework mapea estas primitivas a su modelo abstracto de **política de ejecución** (`grid`, `block`, `lanes`) y a los *hooks* de compilación (§12.3), de modo que el mismo kernel se escribe una vez.
- Las intrínsecas específicas de vendor viven en `max.gpu.intrinsics` y se usan solo dentro de kernels seleccionados por `comptime`.

#### 7.7.3. Motor de inferencia y capas estables

- `max.engine` (`InferenceSession`, `Model`, `TensorMap`) permite compilar/cargar y ejecutar grafos.
- MAX 26.8 estabiliza `max.nn`, `max.tensor` y `max.functional`; tux-framework los consume para `hal.infer()` y no filtra sus tipos en la API pública (ADR-09).
- `AutoModel` / `AutoPipeline` habilitan ejecución local de modelos con entrada multimodal sin servidor.
- `max export` compila modelos a un artefacto `.m` y admite compilación cruzada con `--target`, reutilizable en el host de producción sin recompilar.
- `max quantize` genera formatos de baja precisión (`NVFP4`, `MXFP4`, `MXFP8`) para aceleradores que los soportan.

> **Nota de implementación (separación modular):** tras la modularización, el
> motor vive en `src/tux_framework_gpu/inference/engine.mojo` y envuelve la API C
> estable de `libmax.so` (`M_newRuntimeContext`, `M_compileModelSync`,
> `M_initModel`, `M_executeModelSync`, ...) en Mojo 1.3 puro. `MaxModel` es
> propietario conjunto del contexto, del modelo compilado y del modelo
> inicializado (RAII), con degradación GPU/NPU→CPU, detección de cuantización
> (`QuantFormat`) y errores `HalError`. La fachada del componente
> (`from facade import load_model, infer`) expone `load_model(path,
> allow_accelerator=True)` e `infer(model, inputs): List[Tensor]`; los tensores
> son descriptores propios (`contracts/tensor.mojo`) sin tipos de MAX en la
> fachada (ADR-09). La capa HAL Mojo no importa MAX y recibe el proveedor por
> `GpuProvider` (`hal.discover_with_gpu(gpu)`). El JIT de Mojo es incompatible
> con `dlopen(libmax)`, por lo que la inferencia se compila con `mojo build`
> (AOT) y en JIT devuelve `not_supported`. Detalle completo y procedimientos de
> build de los tres modos en `docs/MODULARIZACION-tux-framework.md`.

#### 7.7.4. Plugins de hardware, destinos y toolchain

- El sistema de **plugins de hardware** de MAX 26.8 centraliza el bring-up de un acelerador en un directorio: `targets` (Mojo), `hooks` (Mojo), *compiler plugin* (LLVM/MLIR del vendor) y *driver plugin* (C ABI, `dlopen`).
- `has_accelerator()` en `std.sys.info` permite compilar condicionalmente con `comptime if`.
- `--target-accelerator` selecciona el destino de compilación GPU; `max.gpu.host` resuelve el destino por defecto.
- Mojo 1.3 añade destinos Apple M6 y empaqueta el `metallib` cuando `xcrun metal` no está disponible (`MODULAR_METAL_INTREE_METALLIB=1`).
- tux-framework reutiliza este modelo tal cual para su ABI de plugins (§12.1–§12.4).

> **Regla de desacoplamiento:** la API pública de tux-framework no menciona tipos de MAX. Un adaptador (`tux_framework.backend.max`) traduce `Device`/`Stream`/`Buffer` a `DeviceContext`/`HostBuffer`/`DeviceBuffer`. Esto permite añadir FPGA o DSP con la misma fachada y cambiar de versión de MAX sin romper el API.

### 7.8. Herramientas integradas y flujo de trabajo <a id="s7-8"></a>

#### 7.8.1. Herramientas del lenguaje y la plataforma

| Herramienta | Uso | Integración en el proyecto |
|---|---|---|
| `mojo format` | Formateo consistente | Verificación en CI sobre todo `.mojo` |
| `mojo build` | Compilación de la librería/ejecutables | Build por perfil (`release`, `bench`) |
| `mojo run` | Ejecución de ejemplos, scripts y tests | Smoke tests y suites de prueba |
| `mojo precompile` | Precompilación de paquetes Mojo | Acelera CI y arranque de herramientas |
| `mojo doc` / `mojo debug` / `mojo demangle` | Documentación, depuración y símbolos | API docs, diagnóstico de crashers |
| `max export` | AOT de modelos a `.m` | Distribución de modelos sin recompilación |
| `max serve` / `max quantize` | Servido y cuantización | Flujos de inferencia objetivo |
| `std.testing` (`TestSuite`, `assert_equal`) | Aserciones y organización de tests | Pruebas ejecutadas con `mojo run` |
| `vectorize` / `parallelize` | Vectorización (`std.algorithm.functional`) y paralelismo (`max.algorithm`) | Núcleos de cómputo CPU |
| `llvm_intrinsic` / MLIR en línea | Intrínsecos LLVM y ensamblador vía `__mlir_op` | Sondas y kernels especializados |
| `perf stat` / `perf record` | Medición de contadores y perfiles | Optimización y análisis de WCET |
| `callgrind` (`Ir`) | Métricas deterministas | Comparativas sin ruido de reloj |
| `taskset` | Afinidad de CPU | Pruebas de escalabilidad 1/2/4 núcleos |

#### 7.8.2. Ciclo de desarrollo propuesto

```mermaid
flowchart LR
    A[Escribir kernel en Mojo] --> B["mojo format + mojo build"]
    B --> C["mojo run: KAT + dispatch + memoria"]
    C --> E{Benchmarks / Ir}
    E -->|regresión| A
    E -->|ok| F[Max export / pruebas de acelerador]
    F --> G[Gates: WCET + constant-time + plugin]
    G --> H[Publicar SDK / artefacto]
```

#### 7.8.3. Compuertas de calidad en CI

- **Compilación limpia** en x86_64, ARM64 y RISC-V64 (matriz de arquitecturas).
- **KAT** de todas las operaciones y backends declarados.
- **Cero asignaciones** en rutas calientes (interposición de `malloc`).
- **Tiempo constante** (p99 − p50 < 1 %) en operaciones marcadas.
- **WCET** dentro del presupuesto con margen del 10 %.
- **Conformidad de plugin** para cada backend externo.
- **Trazabilidad documental**: toda ruta citada existe en el repositorio.

### 7.9. Funcionalidades innovadoras habilitadas por Mojo 1.3 y MAX 26.8 <a id="s7-9"></a>

tux-framework incorpora mecanismos que Mojo 1.3 y MAX 26.8 permiten expresar con seguridad de tipos y coste cero, y que se integran de forma transparente en la fachada de usuario.

#### 7.9.1. Mapa de innovaciones

| Innovación | Mecanismo 1.3 / MAX | Problema que elimina | Beneficio medible |
|---|---|---|---|
| **Kernel Specialization Cache (KSC)** | `comptime match`, `@inline(policy)` con `InlineLevel`, `Array` comptime | Cadenas `if/elif` por `dtype`/ancho y ramas muertas | Código especializado por `dtype, width, unroll`; cero ramas en caliente |
| **Closures de captura como kernels** | Listas `{mut, imm, var}` en `vectorize`/`parallelize` | `@parameter` eliminado y estado global implícito | Kernels componibles y reutilizables sin `@parameter` |
| **Type-state de memoria** | `Buffer[dtype, space]` con parámetros `comptime` | Cruces de espacio `HOST↔DEVICE` detectados en runtime | Error de compilación antes de ejecutar |
| **Arenas deterministas** | `Allocation`, `align_up`, `__deinit__`, orígenes interiores | `malloc` en rutas críticas y fugas por `free` manual | Cero asignaciones en caliente; liberación RAII |
| **Intrínsecos con fallback comptime** | `llvm_intrinsic[...]` + `comptime if CompilationTarget.is_*` | Código específico de ISA que rompe portabilidad | ISA nativa con fallback portable verificado por KAT |
| **Plugin C ABI exportado** | `@export(...) abi(.c)` + `dlopen` | Adaptadores frágiles entre Mojo y C | Frontera sin coste; compila sin SDK del vendor |
| **Pipeline AOT de modelos** | `max export --target` + `max quantize` | Recompilación en producción y formatos no soportados | Artefacto `.m` portable y cuantizado (`NVFP4`/`MXFP4`/`MXFP8`) |
| **Inferencia local sin servidor** | `AutoModel` / `AutoPipeline` | Dependencia de un servidor para probar modelos | Prototipado embebido en proceso |
| **Degradación tipada** | `raises HalError`, `try`/`except` múltiple, `guard case` | Silenciar errores con `except:` genérico | Fallback explícito y diagnóstico preciso |
| **Especialización por SO/arquitectura** | `CompilationTarget.is_x86/is_arm/is_riscv/is_linux/is_macos` | `#ifdef` disperso en el código de usuario | Una fachada para Linux y Apple |

#### 7.9.2. Kernel Specialization Cache y `@inline(policy)`

La KSC combina `comptime match` sobre el ancho efectivo con una política de inline elegida en compilación. El resultado es un único punto de especialización por `(dtype, width, unroll)` que se congela en la `DispatchTable`:

```mojo
from std.algorithm.functional import vectorize
from std.sys.info import simd_width_of
from std.memory import ImmPointer, MutPointer

@inline(policy)
def scale_impl[
    policy: InlineLevel,
    dtype: DType,
    width: Int,
    unroll: Int,
](
    src: ImmPointer[Scalar[dtype], _],
    dst: MutPointer[Scalar[dtype], _],
    n: Int,
):
    def _body[w: Int](i: Int) {mut dst, imm src}:
        dst.unsafe_store[width=w](
            i, src.unsafe_load[width=w](i) * Scalar[dtype](2)
        )
    vectorize[width, unroll_factor=unroll](n, _body)

def scale_dispatch[
    dtype: DType,
    width: Int = simd_width_of[dtype](),
](
    src: ImmPointer[Scalar[dtype], _],
    dst: MutPointer[Scalar[dtype], _],
    n: Int,
):
    comptime match width:
        case 16:
            scale_impl[.always, dtype, 16, unroll=2](src, dst, n)
        case 8:
            scale_impl[.always, dtype, 8, unroll=4](src, dst, n)
        case 4:
            scale_impl[.always, dtype, 4, unroll=4](src, dst, n)
        case _:
            scale_impl[.automatic, dtype, 1, unroll=1](src, dst, n)
```

- **Compilación:** `comptime match` emite solo el brazo correspondiente al target; no hay rama en runtime.
- **Inline:** `@inline(policy)` usa el `InlineLevel` recibido (`.always`, `.automatic`, `.never`) sin duplicar funciones.
- **Paralelismo:** por encima del umbral medido, el kernel se reparte con `parallelize` usando una closure con capturas:

```mojo
from max.algorithm import parallelize

def run_rows[
    dtype: DType,
    width: Int,
](
    src: ImmPointer[Scalar[dtype], _],
    dst: MutPointer[Scalar[dtype], _],
    rows: Int,
    cols: Int,
):
    def _worker(row: Int) {mut dst, imm src, cols}:
        var offset = row * cols
        var count = cols
        # el kernel vectorial se aplica a la fila
        scale_dispatch[dtype, width](
            src.unsafe_offset(offset), dst.unsafe_offset(offset), count
        )
    parallelize(_worker, rows)
```

#### 7.9.3. Memoria con type-state y zero-copy en la API pública

El usuario puede fijar el espacio de memoria **en tiempo de compilación**, de modo que el compilador rechace combinaciones inválidas:

```mojo
# El compilador conoce el espacio: no se puede pasar un buffer DEVICE a una ruta MANAGED
var src_dev = gpu.allocate[dtype = .float32, space = .device](len = n)
var dst_dev = gpu.allocate[dtype = .float32, space = .device](len = n)

# Con DMA-BUF disponible, la copia host↔device se sustituye por un import sin copia
var shared = gpu.allocate[dtype = .uint8, space = .dmabuf](len = bytes)
```

```mermaid
flowchart LR
    A[Buffer dtype, space] -->|space = device| D[DEVICE]
    A -->|space = managed| M[MANAGED]
    A -->|space = dmabuf| X[DMA_BUF / zero-copy]
    A -->|space = host| H[HOST]
    D --> R[Kernel]
    M --> R
    X --> R
    H -.->|staging explícito| D
```

#### 7.9.4. Degradación tipada con `try`/`except` múltiple

```mojo
try:
    var out = hal.map(scale_kernel, src = a, dst = b)
except HalError as e:
    if e.kind == HalErrorKind.not_supported:
        # Replanificación explícita fuera del camino caliente
        rt.refresh()
        var out = hal.map(scale_kernel, src = a, dst = b)
    else:
        raise e
```

`except HalError as e` recibe el error tipado sin `casting`; el tipo `HalError` se define en §7.4 con `@fieldwise_init` y `Writable`.

#### 7.9.5. Kernel GPU portable con MAX 26.8

El mismo kernel se compila para GPU cuando existe acelerador y degrada a CPU en caso contrario:

```mojo
from std.sys.info import has_accelerator
from std.math import ceildiv
from std.memory import ImmPointer, MutPointer
from std.origin import ImmUntrackedOrigin, MutUntrackedOrigin
from max.gpu import block_dim, block_idx, thread_idx
from max.gpu.host import DeviceContext

def vector_scale_kernel(
    src: ImmPointer[Float32, ImmUntrackedOrigin],
    dst: MutPointer[Float32, MutUntrackedOrigin],
    n: Int,
):
    var i = block_idx.x * block_dim.x + thread_idx.x
    guard i < n else:
        return
    dst.unsafe_store(i, src.unsafe_load(i) * 2.0)

def run_gpu_or_cpu(n: Int) raises:
    comptime if has_accelerator():
        with DeviceContext() as ctx:
            var h_src = ctx.enqueue_create_host_buffer[.float32](n)
            for i in range(n):
                h_src[i] = Float32(i)
            var d_src = ctx.enqueue_create_buffer[.float32](n)
            var d_dst = ctx.enqueue_create_buffer[.float32](n)
            ctx.enqueue_copy(dst_buf = d_src, src_buf = h_src)

            var compiled = ctx.compile_function[vector_scale_kernel]()
            ctx.enqueue_function(
                compiled,
                d_src,
                d_dst,
                n,
                grid_dim = ceildiv(n, 256),
                block_dim = 256,
            )
            ctx.synchronize()
    else:
        # fallback CPU con la misma firma que el kernel
        var h_src = List[Float32](length = n, fill_with = lambda i: Float32(i))
        var h_dst = List[Float32](length = n, fill = 0.0)
        for i in range(n):
            h_dst[i] = h_src[i] * 2.0
```

> **Resultado de innovación:** la misma función de usuario atraviesa la KSC, el type-state de memoria y el backend MAX sin cambios; cuando no hay acelerador, `has_accelerator()` elimina en compilación la rama GPU y el código CPU sigue siendo válido.

#### 7.9.6. Matriz de adhesión de innovaciones al plan

| Fase | Innovación habilitada | Criterio de verificación |
|---|---|---|
| F0 | Detección comptime por arch/SO | `CompilationTarget` cubre x86/ARM/RISC-V y Linux/Apple |
| F1 | Type-state de memoria + arenas RAII | Prueba de compilación negativa + cero `malloc` |
| F2 | KSC + `@inline(policy)` | `comptime match` genera solo el brazo activo; `resolve` ≤ 5 ns |
| F3 | Closures en `parallelize`/grafo | Orden FIFO y replay ≥ 5× |
| F4 | GPU/NPU con MAX (`compile_function`, `enqueue_function`) | Paridad CPU/GPU en KAT |
| F5 | Plugin `@export abi(.c)` + `dlopen` | Conformidad de plugin sin SDK del vendor |
| F6 | `llvm_intrinsic` con fallback + gates | KAT idéntico y WCET dentro de presupuesto |

---

<a id="s8"></a>
## 8. Detección automática de hardware <a id="s8"></a>

### 8.1. Sondas por arquitectura y familia <a id="s8-1"></a>

| Familia | Fuente primaria | Qué se obtiene | Cuidado |
|---|---|---|---|
| **x86_64** | `/proc/cpuinfo` (flags, vendor, `cpu family`, `model`) | Vendor, familia/modelo, AVX/AVX2/AVX512, AMX, AVX10 | Sonda única en `init`; si se requiere CPUID directo, usar MLIR en línea (`__mlir_op`) porque Mojo 1.3 no expone `inlined_assembly` |
| **x86_64** | `/sys/devices/system/cpu/cpu0/cache/` | Tamaño de caché, línea | Necesario para umbrales de bloque |
| **ARM64 Linux** | `getauxval(AT_HWCAP/AT_HWCAP2)` | `HWCAP_CRC32`, `HWCAP_PMULL`, `HWCAP_AES`, `HWCAP_SHA2`, `HWCAP_SVE`, `HWCAP_SVE2`, `HWCAP_SME` | Más fiable que parsear `/proc/cpuinfo` |
| **ARM64 Linux** | `/proc/device-tree/compatible` o `/sys/firmware/devicetree/base/compatible` | SoC (`rockchip,rk3588`, `allwinner,sun55i`…) | Usar tabla declarativa (`_DT_RULES`) |
| **Apple Silicon** | `sysctl hw.optional.*` (`armv8_2_sha512`, `armv8_2_sha3`) + `sysctl machdep.cpu.brand_string` | SHA-512/SHA-3, modelo | `AMX` **no** es accesible desde C/Mojo puro (solo Accelerate/Metal); no contarlo como capacidad |
| **RISC-V 64** | `riscv_hwprobe` (syscall) + `isa` en `/proc/cpuinfo` | RVV, `Zbc`, `Zvbc`, `Zvkn/Zvkg`, `Zknh` | El token `"v"` literal produce falsos positivos; usar `hwprobe` |
| **LoongArch64** | `isa` en `/proc/cpuinfo` | LSX/LASX | — |
| **NUMA** | `/sys/devices/system/node/online` | Nodos, afinidad | Usar para `worker_threads` y colocación |

**Detección extendida (`src/tux_framework/sys/hwcaps.mojo`).** `CompilationTarget` de
Mojo 1.3 no expone VAES, VPCLMULQDQ ni SHA-NI/SHA-512; para usarlos "como si
fueran nativos" se añade:

- Predicados de compilación con la misma forma que `CompilationTarget`:
  `has_vaes()`, `has_vpclmulqdq()`, `has_sha_ni()`. Dependen de la
  característica del objetivo (`--target-features=+vaes`, `+sha`) **y** del
  define explícito (`-Dvaes=true`, `-Dsha_ni=true`).
- Sondeo en runtime multiplataforma: Linux x86/ARM/RISC-V desde
  `/proc/cpuinfo` (`aes`, `vaes`, `vpclmulqdq`, `sha_ni`, `sha512`,
  `pmull`, `sha2`, `zkne/zknd/zknh`, `rv64gcv`); macOS x86 con
  `sysctlbyname` sobre `machdep.cpu.features` y `machdep.cpu.leaf7_features`;
  Apple Silicon combina las extensiones del SoC con
  `hw.optional.arm.FEAT_SHA512`.
- Capacidades resultantes en `CapabilitySet`: `AES_HW` (bit 20), `VAES` (21),
  `SHA_HW` (22), `VPCLMUL` (23), `SHA512_HW` (28). Las funciones `parse_*_text`
  son puras y se validan con fixtures/tokens sintéticos.

### 8.2. Descubrimiento de aceleradores <a id="s8-2"></a>

| Clase | Sonda | Detección de capacidad |
|---|---|---|
| **GPU (Linux)** | `sysfs` PCI (`/sys/bus/pci/devices/*/vendor`) + `/dev/dri/renderD*`, `/dev/nvidia*`, `/dev/kfd` | VRAM (`/sys/class/drm/card*/device/mem_info_vram_total` o API de vendor), compute capability, subgrupos |
| **GPU (macOS)** | `MTLCopyAllDevices` / `DeviceContext` de MAX | Unified memory, Metal features |
| **GPU/NPU vía MAX** | `max.gpu.host.DeviceContext`, `has_accelerator()` | El plugin de MAX expone `targets` y `hooks` |
| **NPU/ASIC** | `/dev/davinci*` (Ascend/CANN), `/dev/bm-tpu*` (Sophgo), `/dev/accel/accel*` (TPU/Intel), `/dev/fastrpc-*` | Capacidad de memoria y tipo; validar con self-test |
| **FPGA** | `/sys/class/fpga*`, PCI vendor, XRT/OpenCL platforms | Regiones, memoria, kernels de usuario |
| **DSP** | `/dev/omap*`, `remoteproc`, Hexagon `fastrpc` | Tipo (audio/vision/compute), memoria compartida |

> **Regla:** la detección **no confía en el nombre del archivo** para decidir la *capacidad*; el archivo solo indica *presencia*. La capacidad se confirma por API del vendor o por **self-test funcional** (§9.4), en línea con la exigencia de validación por evidencia de kernel.

### 8.3. Árbol de decisión <a id="s8-3"></a>

```mermaid
flowchart TD
    S[Inicio discover] --> OS{OS?}
    OS -->|macOS| APP[Apple Silicon: HWCAP vía sysctl + Metal + ANE]
    OS -->|Linux| CPU{Arch?}
    CPU -->|x86_64| X[CPUID + sysfs cache + PCI/DRM/NVIDIA/KFD]
    CPU -->|aarch64| A[HWCAP + DeviceTree + DT_RULES]
    CPU -->|riscv64| R[riscv_hwprobe + isa]
    CPU -->|loongarch64| L[isa LSX/LASX]
    X --> ACC[Escanear /dev y dry-run]
    A --> ACC
    R --> ACC
    L --> ACC
    APP --> ACC
    ACC --> F[Validar con KAT + self-test]
    F --> G[Construir DeviceGraph]
    G --> H[Congelar DispatchTable]
```

### 8.4. Formato del informe de capacidades <a id="s8-4"></a>

`Runtime.diagnose()` devuelve una vista **determinista** y serializable (útil para soporte y CI):

```text
tux-framework 0.1 — host x86_64 | Linux | AMD Zen 4 | simd=32B | cache=64B
  cpu0   : AVX2 AVX512 AMX?  NUMA=0  threads=16
  gpu0   : NVIDIA RTX 4090   VRAM=24GiB  CC=8.9  backend=nv
  npu0   : — (no detectado)
  fpga0  : — (no detectado)
  dsp0   : — (no detectado)
  memory : DMA_BUF=yes  UNIFIED=no  IO_URING=yes
  plan   : map.f32 → gpu0 | reduce.f32 → cpu0 | crc32c → gpu0 (crc-turbo)
```

### 8.5. Simplificación multi-arquitectura (x86, ARM, RISC-V, LoongArch) <a id="s8-5"></a>

El objetivo es que el código de usuario **no contenga una sola rama de arquitectura**. Toda la especialización se concentra en dos puntos: el subsistema de descubrimiento (`tux_framework.sys`) y el backend vectorial (`tux_framework.backend.cpu_simd`). Lo demás — API, memoria, ejecución, dispatch — es común.

#### 8.5.1. Mapa de simplificación por arquitectura

| Arquitectura | Extensiones clave | Detección primaria | Cómo el framework oculta la diferencia | Punto de entrada para el usuario |
|---|---|---|---|---|
| **x86_64** | AVX, AVX2, AVX-512, AVX10.2, AMX, BMI1/2, AES/SHA-NI, híbrido P/E | `CPUID` (hojas 0, 1, 7, 0x24) + sysfs caché | `simd_width_of`, `comptime if`, `CapabilitySet`, `DispatchTable` | `hal.map` / `hal.reduce` |
| **ARM64** | NEON (base), SVE, SVE2, SME, CRC32, PMULL, AES, SHA1/2/3 | `getauxval(AT_HWCAP/AT_HWCAP2)`, Device Tree, `sysctl` (Apple) | `optimal_width[dtype]`, escalón de ancho SIMD, backend NEON/SVE | `hal.map` / `hal.reduce` |
| **RISC-V 64** | RVV 1.0, `Zbc`, `Zvbc`, `Zknh`, `Zvkn/Zvkg`, `Zksh/Zksed` | `riscv_hwprobe` + `isa` | `CapabilitySet.RVV`, registro de kernels, selección medida `Zvbc` vs escalar | `hal.map` / `hal.crc32c` |
| **LoongArch64** | LSX, LASX | `isa` en `/proc/cpuinfo` | Mismo escalón SIMD y misma fachada | `hal.map` / `hal.reduce` |

#### 8.5.2. Principio de punto único de especialización

```mermaid
flowchart LR
    U[Código de usuario en Mojo] --> API[Fachada hal.*]
    API --> GEN[Kernel genérico + comptime]
    GEN --> DISP[Dispatch congelado]
    DISP -->|capa 0 sys| DET[CPUID · HWCAP · hwprobe · DT]
    DISP -->|capa 0 backend| VEC["CPU SIMD: AVX/SVE/RVV/LSX"]
    DISP -->|capa 0 plugins| ACC[GPU · NPU · FPGA · DSP]
```

**Regla:** los kernels de usuario se escriben una vez con `simd_width_of` y `vectorize`; solo el backend vectorial contiene intrínsecos por ISA.

#### 8.5.3. Kernel portable con cola SIMD correcta

```mojo
from std.algorithm.functional import vectorize
from std.sys.info import simd_width_of
from std.memory import ImmPointer, MutPointer

@inline(.always)
def transform[
    dtype: DType,
    width: Int = simd_width_of[dtype](),
](
    src: ImmPointer[Scalar[dtype], _],
    dst: MutPointer[Scalar[dtype], _],
    n: Int,
    op: def [w: Int](SIMD[dtype, w]) -> SIMD[dtype, w],
):
    guard n > 0 else:
        return
    def _body[w: Int](i: Int) {mut dst, imm src, imm op}:
        dst.unsafe_store[width=w](i, op[w](src.unsafe_load[width=w](i)))
    vectorize[width](n, _body)
```

- `width` se resuelve en compilación desde el ancho real de la ISA (x86/ARM/RISC-V/LoongArch).
- `vectorize` ya gestiona el resto (`n % width`) con iteraciones de ancho 1, eliminando el riesgo de escritura fuera de rango.
- El paralelismo se añade con `parallelize` solo por encima del umbral medido (§9.3).

#### 8.5.4. Diferencias que el framework normaliza

| Diferencia de plataforma | Riesgo si se ignora | Normalización en tux-framework |
|---|---|---|
| Ancho SIMD variable (128–2048 bits) | Código incorrecto o lento | `simd_width_of`, `optimal_width` |
| Línea de caché (64 B x86, 128 B Apple) | Falsa compartición | `DeviceDescriptor.cache_line` y alineación de buffers |
| Núcleos híbridos P/E | Contención, jitter | `worker_threads()` y afinidad NUMA/CPU |
| Semántica de punto flotante (FMA, redondeo) | Resultados no idénticos | Políticas de `FastMathFlag` explícitas y KAT por tier |
| Endianness | Errores de interpretación | `Endian.native()` y serialización explícita |
| Capacidades opcionales (CRC, crypto, SVE) | Fallo en silicio ausente | `CapabilitySet` + compuerta KAT + fallback software |

> **Resultado:** el desarrollador escribe una función Mojo y obtiene el ancho vectorial, la detección y la ruta de fallback sin escribir `#ifdef` ni consultar `/proc/cpuinfo`.

### 8.6. Sistemas operativos Linux y Apple <a id="s8-6"></a>

tux-framework trata el sistema operativo como una dimensión de capacidad más (`OS` en el modelo de dominio), con dos implementaciones de primera clase: **Linux** y **Apple/macOS (Apple Silicon)**.

#### 8.6.1. Matriz comparativa Linux vs Apple

| Aspecto | Linux | Apple/macOS (Apple Silicon) |
|---|---|---|
| Descubrimiento CPU | `CPUID` (x86) / `getauxval` (ARM) / `hwprobe` (RISC-V) + `procfs`/`sysfs` | `sysctl hw.optional.*` y `machdep.cpu.brand_string` |
| Descubrimiento GPU | DRM (`/dev/dri`), PCI sysfs, NVIDIA/KFD | Metal (`MTLCopyAllDevices`) vía MAX |
| Memoria unificada | HMM (opt-in), DMA-BUF, CXL | **UMA nativa** (CPU y GPU comparten memoria) |
| Zero-copy | DMA-BUF (`/dev/dma_heap`, `/sys/kernel/dmabuf`) | Memoria unificada de Metal; sin DMA-BUF |
| Aceleradores de vídeo | V4L2 stateless, VAAPI, RKMPP, CEDRUS, NVDEC | VideoToolbox |
| NPU | Ascend CANN, Sophgo TPU, aceleradores PCI | Apple Neural Engine (vía MAX/CoreML) |
| Entrada/salida asíncrona | `io_uring` (cuando está habilitado) | APIs de GCD/dispatch; colas Metal |
| Carga de plugins | `dlopen` de `.so` | `dlopen` de `.dylib` |
| Toolchain de kernels | Compilador del plugin (LLVM/MLIR) | Mojo empaqueta `metallib`; `MODULAR_METAL_INTREE_METALLIB=1` |
| Núcleos híbridos | P/E en Intel/AMD modernos y ARM big.LITTLE | Eficiencia/rendimiento en M-series |
| Línea de caché | 64 B | 128 B |

#### 8.6.2. Linux: descubrimiento y capacidades

- **CPU**: `CPUID` en x86_64; `getauxval(AT_HWCAP/AT_HWCAP2)` en ARM64; `riscv_hwprobe` en RISC-V 64; `isa` en LoongArch64; `/proc/cpuinfo` solo como refuerzo.
- **Topología**: `/sys/devices/system/cpu/online`, nodos NUMA, `/sys/devices/system/cpu/cpu0/cache/`, cgroups/cpuset para aislamiento.
- **Aceleradores**: `sysfs` PCI, `/dev/dri/renderD*`, `/dev/nvidia*`, `/dev/kfd`, `/dev/davinci*`, `/dev/bm-tpu*`, `/dev/accel/accel*`, `/sys/class/fpga*`, `remoteproc`/`fastrpc`.
- **Memoria**: DMA-BUF zero-copy, `io_uring` para operaciones host, arenas y presupuestos por dispositivo.
- **Regla de seguridad**: nunca acceder a registros por `/dev/mem`; usar driver o API del vendor.

#### 8.6.3. Apple Silicon: descubrimiento y capacidades

- **CPU**: `sysctl hw.optional.armv8_2_sha512`, `hw.optional.armv8_2_sha3`, `machdep.cpu.brand_string`; NEON es base; SVE/SVE2/SME se consultan por la API de la plataforma cuando estén disponibles.
- **GPU**: Metal a través de `max.gpu.host.DeviceContext`; unified memory reduce copias al mínimo.
- **Vídeo**: VideoToolbox como backend multimedia.
- **NPU**: Apple Neural Engine se consume a través de MAX/CoreML; no se expone como dispositivo de kernels crudos.
- **AMX**: existe en silicio pero **no** es accesible desde Mojo/C puro; solo vía Accelerate/Metal. tux-framework no lo declara como capacidad de CPU.
- **Toolchain**: Mojo 1.3 puede construir kernels Metal sin `xcrun metal` (empaqueta el `metallib`) y detecta automáticamente los destinos M6.

```mojo
from std.sys.info import CompilationTarget

comptime if CompilationTarget.is_macos():
    # Backend Metal + memoria unificada + VideoToolbox
    _configure_apple_backends()
elif CompilationTarget.is_linux():
    _configure_linux_backends()   # DMA-BUF, DRM, V4L2, dlopen(".so")
```

#### 8.6.4. Flujo común entre sistemas operativos

```mermaid
flowchart TD
    A[Runtime.discover] --> B{CompilationTarget?}
    B -->|Linux| L1[procfs/sysfs + DRM + DMA-BUF + dlopen .so]
    B -->|macOS| A1[sysctl + Metal + UMA + dlopen .dylib]
    L1 --> C[DeviceGraph]
    A1 --> C
    C --> D[DispatchTable congelada]
    D --> E[Fachada hal.* idéntica]
```

> **Comportamiento uniforme:** la API de usuario, el modelo de memoria lógico y el dispatch son idénticos; solo cambian las sondas y los plugins cargados, ambos aislados en `tux_framework.sys` y `tux_framework.plugin`.

---

<a id="s9"></a>
## 9. Dispatch dinámico y selección de kernel <a id="s9"></a>

### 9.1. Especialización en compilación (`comptime`) <a id="s9-1"></a>

```mojo
from std.sys.info import simd_width_of
from std.memory import ImmPointer, MutPointer

@inline(.always)
def vector_scale[
    width: Int = simd_width_of[DType.float32]()
](
    src: ImmPointer[Float32, _],
    dst: MutPointer[Float32, _],
    n: Int,
) -> None:
    comptime match width:
        case 16:
            _scale_avx512(src, dst, n)
        case 8:
            _scale_avx2(src, dst, n)
        case 4:
            _scale_neon(src, dst, n)
        case _:
            _scale_scalar(src, dst, n)
```

Compilación condicional de GPU:

```mojo
comptime if has_accelerator():
    # Solo se compila si el host/target tiene acelerador
    _enqueue_gpu_kernel(...)
```

### 9.2. Tabla de dispatch congelada en `init` <a id="s9-2"></a>

```mojo
from std.collections import Array
from std.os import abort

@fieldwise_init
struct DispatchSlot(Copyable, Movable):
    var op: OpId
    var dtype: UInt8
    var tier: UInt8              # 0=sw, 1=cpu-simd, 2=accel
    var backend: BackendId
    var fn: KernelFnPtr
    var wcet_ns: UInt32
    var threshold: Int           # mínimo de elementos rentable

struct DispatchTable:
    var _slots: Array[DispatchSlot, MAX_OPS_DTYPES]
    var _frozen: Bool

    def freeze(mut self):
        # Ordena por tier y valida que no falte ninguna op requerida
        self._frozen = True

    @inline(.always)
    def resolve(self, op: OpId, dtype: UInt8, elems: Int, target: DeviceDescriptor) -> DispatchSlot:
        guard self._frozen else:
            # En DEBUG: error de uso
            abort("DispatchTable no congelada")
        return self._lookup(op, dtype, elems, target)
```

**Propiedades:**

- `resolve` es **sin asignación** y de coste acotado.
- No consulta capacidades ni el sistema de archivos.
- La tabla se reconstruye solo ante cambio explícito (`Runtime.refresh()`), fuera de rutas críticas.

### 9.3. Modelo de coste y umbral de rentabilidad <a id="s9-3"></a>

El umbral fijo `16384` del modelo de partida se sustituye por un modelo medido en `init`:

```
T_cpu(n)   = n / B_cpu  + L_cpu
T_accel(n) = (transfer_bytes / B_link) + (n / B_accel) + L_launch + L_sync
rentable   ⇔ T_accel(n) < T_cpu(n)
```

En `init` se calibran (micro-benchmark acotado, < 2 ms):

| Parámetro | Cómo se mide |
|---|---|
| `B_cpu` | `map` trivial sobre buffer en L2, ancho SIMD detectado |
| `B_accel` | Si hay API/bench disponible; si no, se usa el valor declarado por el plugin |
| `B_link` | Copia host↔device de 1–4 MiB |
| `L_launch`, `L_sync` | Envío y sincronización de kernel vacío |

Resultado: un `threshold` por `(op, dtype, device)` almacenado en el `DispatchSlot`. Si no hay calibración, se usa el *default* conservador `16384` **por dispositivo**, no global.

> **Nota de implementación (F5):** `dispatch/cost.mojo` implementa
> `CostModel.measure_empirical[P: GpuCalibrator](mut provider)` (y
> `hal.calibrate(rt)`), que mide en < 2 ms `B_cpu` con `scale_f32_dispatch`
> sobre 2×128 KiB en arena y consulta `provider.measure_gpu(src.as_imm()) ->
> GpuMeasure`. En modo combinado, `GpuSession` mide con `measure_gpu_empirical`
> `L_sync`, `L_launch`, `B_link` (copia host→device) y `B_accel` (copia
> device→device + kernel `map_mul`) sobre 64 KiB; el `Runtime` del componente
> Mojo devuelve `available=False`. `hal.discover(calibrate=True)` (y
> `hal.discover_with_gpu(gpu, calibrate=True)`) reconstruye `table` y `registry`
> con el `CostModel` medido; sin GPU o ante fallo MAX se conservan las
> constantes analíticas. El micro-benchmark mantiene la arena viva hasta el
> retorno (los punteros de `allocate_unchecked` tienen origen no rastreado).
>
> **Nota de implementación (F2):** `core/telemetry.mojo` implementa la
> observabilidad sin coste del principio P10: `ENABLE_TELEMETRY` se fija con
> `-Dtux_framework_TELEMETRY=true` y, sin el flag, `Telemetry` ocupa 0 bytes y no emite
> código. Con el flag registra llamadas por `(OpId, Tier, BackendId)`,
> degradaciones GPU→CPU, ciclos TSC (`rdtsc` x86 / `perf_counter_ns`) y bytes;
> `hal.stats(rt)` expone el informe y `hal.telemetry_enabled(rt)` el estado.

### 9.4. Escalera de fallback y compuerta KAT <a id="s9-4"></a>

```mermaid
flowchart LR
    A[Op solicitada] --> B{Plan congelado?}
    B -->|no| Z[Runtime.refresh fuera de caliente]
    B -->|sí| C{Backend preferido sano?}
    C -->|no| D[Siguiente tier]
    C -->|sí| E{KAT verde?}
    E -->|no| F[Marcar unhealthy + D]
    E -->|sí| G{rentable?}
    G -->|no| D
    G -->|sí| H[Ejecutar en backend]
    D --> I{queda tier?}
    I -->|sí| C
    I -->|no| J[Fallback software universal]
```

**Compuerta obligatoria:** ningún backend se activa si no supera **todos** los KAT de las operaciones que declara (coherente con la especificación de CRC y con el catálogo de variantes) y **todas** las pruebas de tiempo constante aplicables.

---

<a id="s10"></a>
## 10. Gestión de memoria heterogénea <a id="s10"></a>

### 10.1. Espacios de memoria <a id="s10-1"></a>

```mojo
enum MemorySpace(Equatable, ImplicitlyCopyable):
    case host          # RAM del host
    case device        # VRAM / memoria de acelerador
    case managed       # unificada (HMM, Metal, Jetson)
    case pinned        # host paginada/locked para DMA
    case dmabuf        # buffer compartido Linux (zero-copy)
    case shared_virtual # SVM / coherente
```

`DeviceDescriptor.mem_spaces` es una **máscara** de estos espacios; el runtime consulta la máscara, no supone.

### 10.2. Modelo de propiedad y ciclo de vida <a id="s10-2"></a>

```mojo
from std.memory import MutPointer
from std.origin import MutUntrackedOrigin

struct Buffer[dtype: DType, space: MemorySpace](Movable):
    var _ptr: MutPointer[Scalar[Self.dtype], MutUntrackedOrigin]
    var _len: Int
    var _alloc: AllocatorRef
    var _device: Int32
    var _version: UInt32        # para dependencias implícitas (§11)

    def __deinit__(deinit self):
        if self._alloc.is_valid():
            self._alloc.deallocate(self._ptr)

    @inline(.always)
    def memory_space(self) -> MemorySpace:
        return Self.space
```

**Integración con Mojo 1.3:**

- El **origen interior** de Mojo invalida referencias al mutar un contenedor; `Buffer` no expone referencias mutables prestadas más allá de la operación en curso.
- El **destructor** (`__deinit__`) libera mediante el `Allocator` del dispositivo; sin `free` manual.
- `Buffer.view()` devuelve un `Span` de solo lectura con origen acotado.

### 10.3. Políticas de colocación y migración <a id="s10-3"></a>

```mermaid
flowchart TD
    A[Kernel requiere buffer] --> B{Espacio ya válido?}
    B -->|sí| H[Ejecutar]
    B -->|no| C{MANAGED disponible?}
    C -->|sí| D[Migrar por página / managed]
    C -->|no| E{DMA_BUF disponible?}
    E -->|sí| F[Compartir sin copia]
    E -->|no| G[Staging pinned host↔device]
    D --> H
    F --> H
    G --> H
```

| Política | Cuándo | Determinismo | Coste |
|---|---|---|---|
| `place_managed` | `UNIFIED_MEM`/HMM disponible y no hay presupuesto estricto | Bajo (migración on-demand) | Mínimo de código |
| `place_zerocopy` | `DMA_BUF` y ambos dispositivos lo soportan | Alto | Cero copias |
| `place_staging` | Rutas de tiempo real o sin unificación | Alto | Copias explícitas |
| `place_device_resident` | Tensor reutilizado en muchos kernels | Alto | Una copia inicial |

### 10.4. Zero-copy y DMA-BUF <a id="s10-4"></a>

- Detección: `/dev/dma_heap/system` accesible mediante `open`/`close` (capacidad `DMA_BUF` detectada en `discover()`).
- El buffer se describe con `(fd, offset, length, stride)` y se exporta/importa vía el driver del plugin.
- El runtime mantiene un **registro de propietarios** para sincronizar transiciones de acceso (fences de §11).

> **Nota de implementación (Fase IV-A):** `memory/zerocopy.mojo` implementa
> `DmaBufAllocator` (Linux: `DMA_HEAP_IOCTL_ALLOC` + `mmap` compartido +
> `DMA_BUF_IOCTL_SYNC`, con respaldo `mmap` anónimo si el heap no es accesible)
> y `UnifiedAppleAllocator` (Apple: página de 16 KiB para UMA/Metal). Ambos son
> RAII y exponen vistas `Buffer[dtype, MemorySpace.dmabuf|managed]`. El backend
> GPU usa `DeviceContext.wrap_host_memory` (`scale_f32_zero_copy` de
> `tux_framework_gpu`, re-exportado por `facade`) para operar sobre la memoria
> compartida sin copia host↔device, con degradación a staging si el dispositivo
> no lo soporta. El fd DMA-BUF queda disponible para consumidores externos
> (V4L2/RKMPP/plugins).

### 10.5. Arenas y presupuesto de memoria <a id="s10-5"></a>

> **Nota de implementación (F4):** `memory/pool.mojo` implementa `BufferPool`
> sobre un bloque `Allocation` alineado a 64 B (Linux) / 128 B (Apple Silicon)
> con pila intrusiva `Array[Int16, 64]`; `acquire`/`release` son O(1), sin
> syscalls ni malloc en operación, y `release` valida pertenencia y stride.


```mojo
from std.math import align_up, max
from std.memory import MutPointer
from std.origin import MutUntrackedOrigin

@align(64)
struct ArenaAllocator(Allocator):
    var _base: MutPointer[UInt8, MutUntrackedOrigin]
    var _capacity: Int
    var _offset: Int
    var _align: Int              # 64 bytes por defecto (descriptores DMA)

    def allocate(mut self, bytes: Int, align: Int) raises -> MutPointer[UInt8, MutUntrackedOrigin]:
        var a = max(align, self._align)
        var next = align_up(self._offset, a)
        guard next + bytes <= self._capacity else:
            raise HalError(
                kind=HalErrorKind.out_of_memory,
                detail="arena agotada",
                device=-1,
            )
        self._offset = next + bytes
        return self._base.unsafe_offset(next)

    # ... deallocate / copy / map según el contrato Allocator
```

**Reglas de memoria del framework:**

1. `malloc`/`free` **prohibidos** en `run`, `enqueue` y en el dispatch.
2. Reserva **por adelantado** en `discover()` o `arena.reserve()`; en tiempo real solo *bump*.
3. Alineación mínima **64 bytes** para descriptores y buffers DMA (convención de alineación del proyecto).
4. Presupuesto por dispositivo configurable (`total`/`reserve`); si se excede, degradar de tier.
5. `buffer_version` local para dependencias implícitas entre operaciones asíncronas.

---

<a id="s11"></a>
## 11. Modelo de ejecución asincrónica <a id="s11"></a>

### 11.1. Colas, streams y eventos <a id="s11-1"></a>

```mojo
struct Stream(Movable):
    var _queue: QueueHandle
    var _device: Int32

    def enqueue(mut self, cmd: Command) raises -> Task:
        ...
    def wait(mut self, ev: Event) -> None:
        ...
    def capture(mut self) raises -> CommandGraph:
        ...
    def synchronize(mut self) -> None:
        ...

struct Event(Copyable, Movable):
    def query(self) -> Bool
    def wait(self) -> None
    def record(mut self, stream: Stream) -> None
```

### 11.2. Tareas y composición <a id="s11-2"></a>

```mojo
struct Task[T: Movable](Movable):
    var _handle: TaskHandle
    var _device: Int32

    def ready(self) -> Bool
    def wait(mut self) raises -> Self.T
    def cancel(mut self) -> Bool
    def then[U: Movable, f: def (Self.T) raises -> U](mut self, fn: f) -> Task[U]
```

> Mojo 1.3 aún no ofrece un runtime de `async`/`await` estabilizado; por ello tux-framework define **sus propios primitivos** (`Task`/`Event`/`Stream`) sobre las colas del backend (MAX `DeviceContext` enqueue, `io_uring` en host, colas del vendor). Los primitivos `__async`/`__await` de Mojo pueden usarse como capa opcional inestable, aislada tras el trait `Executor`.

### 11.3. Grafos de comandos <a id="s11-3"></a>

Siguen el patrón convergente de **CUDA Graphs**, **Vulkan command buffers** y **Level Zero command lists**: grabar una vez, reproducir N veces.

```mojo
var g = stream.capture()
stream.enqueue(scale, a, b, n)
stream.enqueue(add, b, c, n)
stream.end_capture()
# Repetición de bajo coste
g.replay(stream)          # un único envío
```

| Ventaja | Métrica esperable |
|---|---|
| Reduce latencia de envío | ≥ 5× en cadenas de ≥ 4 kernels |
| Elimina revalidación | 0 llamadas a `resolve` en replay |
| Determinismo del orden | Orden fijado en captura |

### 11.4. Secuencia de ejecución <a id="s11-4"></a>

```mermaid
sequenceDiagram
    autonumber
    participant App as Aplicación
    participant St as Stream
    participant Q as TaskQueue
    participant BE as Backend
    participant Ev as Event

    App->>St: enqueue(kernel, args)
    St->>Q: push(cmd)
    Q->>BE: launch (asíncrono)
    BE-->>Ev: record(event)
    St-->>App: Task(handle)
    App->>App: trabajo en host (solapado)
    App->>Ev: wait()
    Ev->>BE: fence / synchronize
    BE-->>App: resultado
```

### 11.5. Determinismo, backpressure y cancelación <a id="s11-5"></a>

| Aspecto | Especificación |
|---|---|
| **Orden** | Dentro de un stream: FIFO estricto. Entre streams: solo por `Event` explícito o por `buffer_version`. |
| **Backpressure** | Cola acotada por dispositivo (`max_inflight`); al llenarse, `enqueue` devuelve `timeout` o bloquea según política. |
| **Cancelación** | `task.cancel()` marca pendiente; el backend decide si aborta antes de lanzar o tras *fence*. Nunca deja estado inconsistente en el plan congelado. |
| **Errores** | Deferidos al `wait()`/`synchronize()` y tipados (§7.4); un fallo de dispositivo marca `healthy=false` y fuerza re-planificación fuera del camino caliente. |
| **WCET** | El modelo asíncrono no altera el WCET del kernel; acota el del *envío* y reduce el jitter del host. |
| **Tiempo constante** | Las operaciones marcadas como sensible (cripto, CRC) no deben ser desordenadas por el planificador; se fija afinidad y se evita migración de página en rutas sensibles. |

---

<a id="s12"></a>
## 12. Modelo de plugins y backends <a id="s12"></a>

### 12.1. Las cuatro piezas de un plugin <a id="s12-1"></a>

Se adopta la descomposición del **sistema de plugins de hardware de MAX 26.8**, validada en producción (Qualcomm Cloud AI 100 Ultra / Dragonfly AI 200) y publicada como plantilla abierta.

```mermaid
flowchart TB
    subgraph P["Plugin (un directorio)"]
        T["targets.mojo · describe el chip"]
        H["hooks.mojo · PluginHooks[target]"]
        C["compiler plugin · .so"]
        D["driver plugin · .so (C ABI)"]
    end
    T --> MH["Mojo stdlib / MAX kernels"]
    H --> MH
    C --> MC["Mojo compiler (LLVM/MLIR)"]
    D --> MR["MAX runtime (dlopen)"]
    MH --> MR
    MC --> MR
```

| Pieza | Lenguaje | Cuándo se usa | Responsabilidad |
|---|---|---|---|
| **targets** | Mojo | Compilación | Triple LLVM, nombre de arquitectura, *data layout*, SMEM por CU, límites |
| **hooks** | Mojo (`comptime`) | Compilación | Mapear `thread_idx`, `block_idx`, `barrier`, `simd_width`, etc. a intrínsecos del chip |
| **compiler plugin** | `.so` del vendor | Compilación | Convertir la salida de Mojo en código máquina del chip |
| **driver plugin** | `.so` C ABI | Ejecución | Enumerar dispositivos, contextos, colas, memoria, *launch*, eventos |

### 12.2. ABI C del driver <a id="s12-2"></a>

Interfaz mínima obligatoria (nombres `M_driver_*` en MAX; tux-framework los expone tras su propio `DriverVTable` para no acoplarse):

```c
/* tux_framework_driver.h — ABI estable C17/C23, cargada con dlopen */
typedef struct tux-frameworkDriver tux-frameworkDriver;

typedef struct {
    const char *name;
    uint32_t    device_count;
    int      (*probe)(tux-frameworkDriver **out);
    int      (*context_create)(tux-frameworkDriver *d, uint32_t dev, void **ctx);
    int      (*queue_create)(void *ctx, bool async, void **q);
    int      (*mem_alloc)(void *ctx, size_t bytes, void **ptr);
    int      (*mem_free)(void *ctx, void *ptr);
    int      (*mem_copy)(void *q, void *dst, const void *src, size_t bytes);
    int      (*kernel_launch)(void *q, const void *func, void **args, uint32_t nargs);
    int      (*event_create)(void *q, void **ev);
    int      (*event_sync)(void *ev);
    int      (*event_query)(void *ev, bool *ready);
    void     (*destroy)(tux-frameworkDriver *d);
} tux-frameworkDriverVTable;
```

**Reglas de ABI:**

- Cargado con `dlopen` para **compilar en máquinas sin SDK del vendor**.
- Sin dependencias de Mojo en la frontera: solo tipos C (`size_t`, punteros, `int`).
- Versión de ABI en la cabecera; rechaza cargas incompatibles.
- Los plugins opcionales (p. ej., *peer-to-peer copy*) se exponen como capacidades adicionales.
- El manifiesto (`plugin.toml`) declara `library` (sin extensión) y
  `entry_symbol`; el loader resuelve `lib<name>.so` en Linux o `lib<name>.dylib`
  en macOS según `CompilationTarget`.
- La carga (`PluginBackend`) es RAII sobre `OwnedDLHandle`, invoca `probe()` y
  un KAT inicial, y degrada a CPU si no hay dispositivo o falla el KAT.

### 12.3. Hooks de compilación <a id="s12-3"></a>

```mojo
struct MyAccelHooks[target: CompilationTarget](PluginHooks):
    comptime device_kind = DeviceKind.gpu
    comptime gpu_id_fn[name: StaticString, dim: StaticString] = _my_id_fn[name, dim]()

@inline(.always)
def _my_id_fn[name: StaticString, dim: StaticString]() -> Int:
    comptime if name == "thread_idx":
        return _intrinsic_local_id(dim)
    elif name == "block_idx":
        return _intrinsic_group_id(dim)
    ...
```

### 12.4. Conformidad de plugin <a id="s12-4"></a>

Un plugin es **conforme** si:

- [ ] `probe()` devuelve un `DeviceDescriptor` con `kind`, `caps`, `mem_spaces` y `memory_bytes` reales.
- [ ] `mem_alloc`/`mem_copy`/`kernel_launch` pasan el **suite KAT** de referencia (vector add, reducción, CRC, copia con solape).
- [ ] `event_query`/`event_sync` respetan orden FIFO en cola.
- [ ] `destroy()` libera toda memoria y `dlclose` no deja símbolos huérfanos.
- [ ] Cumple el **WCET declarado** en el manifiesto del plugin.
- [ ] No llama a `malloc` en `kernel_launch` (verificado con interposición estática).
- [ ] Documenta `targets` y `hooks` con el mismo contrato de nombres de MAX.

### 12.5. Interfaz uniforme de aceleradores <a id="s12-5"></a>

Independientemente de que el destino sea una GPU, una NPU, una FPGA, un DSP o una unidad vectorial de la CPU, tux-framework expone **el mismo contrato**: descubrir, asignar, copiar, lanzar y sincronizar. Las diferencias de modelo de ejecución (SIMT, SIMD/SPMD, dataflow, tareas) se encapsulan en el backend y en los *hooks*.

#### 12.5.1. Contrato uniforme

| Operación uniforme | CPU vectorial | GPU | NPU / ASIC | FPGA | DSP |
|---|---|---|---|---|---|
| `device.caps()` | `CapabilitySet` (AVX/SVE/RVV/LSX) | compute capability, VRAM | tipo, memoria | regiones, kernels | tipo, memoria |
| `device.allocate[dtype, space](len)` | `HOST` / `MANAGED` | `DEVICE` / `MANAGED` | `DEVICE` / `DMA_BUF` | `DMA_BUF` / `MANAGED` | `DMA_BUF` / `MANAGED` |
| `buffer.copy_to/from` | `memcpy` vectorial | `enqueue_copy` | DMA | DMA / OpenCL | DMA / fastrpc |
| `stream.enqueue(kernel, args, grid)` | `vectorize` / `parallelize` | `enqueue_function` | `enqueue` / runtime | `clEnqueueNDRange` / XRT | `fastrpc` / remoteproc |
| `task.wait()` / `event` | barrera/fin | `synchronize` | fence | fence / evento | fence |
| `device.memory_spaces()` | máscara | máscara | máscara | máscara | máscara |

> **Promesa de interfaz:** cambiar de GPU a NPU o a FPGA no cambia el código de la aplicación; cambia el backend seleccionado y, como mucho, el `Config` de política de memoria.

#### 12.5.2. Modelo de ejecución unificado

```mermaid
flowchart TB
    subgraph K["Kernel escrito una vez (Mojo)"]
        B["Cuerpo del kernel + política de ejecución"]
    end
    B --> H["Hooks de compilación (target/hooks)"]
    H --> |SIMT| G["GPU: thread_idx / block_idx / barrier"]
    H --> |SIMD/SPMD| V["CPU/RVV: vectorize / lanes"]
    H --> |Dataflow| F["FPGA: built-in kernel / stream"]
    H --> |Tarea| D["DSP: fastrpc / tarea"]
    G --> Q["Stream/Event uniforme"]
    V --> Q
    F --> Q
    D --> Q
    Q --> T["Task.wait() único"]
```

#### 12.5.3. Resolución de capacidad y negociación

Cada solicitud puede expresar **requisitos** y **preferencias**; el runtime elige el primer dispositivo sano que los cumple y degrada con la escalera de fallback (§9.4):

```mojo
var cfg = Config.auto()
    .requiring(CapabilitySet.FP64)          # requisito duro
    .preferring(Vendor.nvidia)              # preferencia blanda
    .with_policy(PlacementPolicy.zerocopy()) # memoria
var out = hal.map(scale_kernel, src=a, dst=b, cfg=cfg)
```

| Situación | Resultado |
|---|---|
| Ningún dispositivo cumple los requisitos duros | `HalError(not_supported)` |
| El preferido no está disponible | Siguiente tier compatible; se registra en diagnóstico |
| El preferido falla KAT | Se marca `healthy=false` y se degrada |
| El workload no es rentable en el preferido | Se ejecuta el tier más rentable (§9.3) |

#### 12.5.4. Kernels fijos (*built-in kernels*)

Para FPGA, DSP y bloques funcionales fijos (códecs, motores CRC, aceleradores de vídeo), no existe un cuerpo de kernel que compilar: se describe su firma y su presupuesto.

```mojo
@fieldwise_init
struct BuiltinKernel(Copyable, Movable):
    var name: StaticString
    var backend: BackendId
    var inputs: StaticString
    var outputs: StaticString
    var wcet_ns: UInt32
    var min_elements: Int         # umbral de rentabilidad
```

El runtime los trata como cualquier otro `Kernel`: mismo `stream.enqueue`, mismo `Task`, misma compuerta KAT/self-test.

### 12.6. Guía de aceleración GPU y NPU <a id="s12-6"></a>

#### 12.6.1. GPU

**Backends soportados y detección:**

| Proveedor / plataforma | Backend | Detección | Memoria preferente |
|---|---|---|---|
| NVIDIA (datacenter/consumer/Jetson) | CUDA / NVDEC | `/dev/nvidia*`, `/proc/driver/nvidia/version`, PCI | `DEVICE`, `UNIFIED_MEM` en Jetson |
| AMD | ROCm / VAAPI | `/dev/kfd`, `/dev/dri/renderD*` | `DEVICE`, `DMA_BUF` |
| Intel | Level Zero / VAAPI | `/dev/dri/renderD*` | `DEVICE`, `MANAGED` (iGPU UMA) |
| Apple | Metal / VideoToolbox | `MTLCopyAllDevices` (vía MAX) | `UNIFIED_MEM` |
| Rockchip | RKMPP / V4L2 | Device Tree + `/dev/video*` | `DMA_BUF` |
| Allwinner | CEDRUS | Device Tree + `/dev/cedar*` | `DMA_BUF` |
| Qualcomm | V4L2 stateless | Device Tree | `UNIFIED_MEM`, `DMA_BUF` |

**Ciclo de uso en tux-framework:**

1. `discover()` selecciona el backend GPU y congela los kernels compilados (`compile_function`).
2. `hal.map` / `hal.reduce` decide GPU por modelo de coste (transferencia + lanzamiento + sincronización).
3. La política de memoria elige `MANAGED`, `DMA_BUF` si hay vídeo/zero-copy, o `STAGING` pinned para tiempo real.
4. Se encola en un `Stream` y se devuelve `Task`/`Event`.

```mojo
# Tier 0: transparente (elige GPU si es rentable)
hal.map(scale_kernel, src=a, dst=b)

# Tier 1: GPU explícita con política de memoria
var gpu = rt.device(kind=DeviceKind.gpu)
var s = gpu.stream()
var da = gpu.allocate[dtype = .float32, space = .device](len = n)
da.copy_from(a)
var t = s.enqueue(scale_kernel, args=(da, n), grid=Grid(elements=n, block=256))
var ev = t.event()
t.wait()                       # sincronización tipada y con error
```

**Buenas prácticas (aplicadas por el framework):**

- Layout SoA y alineación ≥ 64 B (128 B en Apple) para acceso coalescente.
- Reutilizar buffers en `init`/arenas; **no** asignar por lanzamiento.
- Preferir `CommandGraph.replay` en pipelines repetitivos (≥ 5× menos latencia de envío).
- Solapar copia y cómputo con dos streams y `Event` de dependencia.
- Para vídeo, usar `DMA_BUF` y evitar copias host↔device.
- Paridad obligatoria CPU/GPU en KAT antes de habilitar el backend.

#### 12.6.2. NPU y ASIC dedicado

| Dispositivo / familia | Detección | Vía de acceso | Uso típico |
|---|---|---|---|
| Huawei Ascend (Kunpeng) | `/dev/davinci*` | Plugin CANN | Inferencia, modelos de gran tamaño |
| Sophgo TPU/VPU | `/dev/bm-tpu*` | Plugin SOPHON | Inferencia embebida |
| Apple Neural Engine | MAX / CoreML | Backend MAX | Inferencia local en Apple Silicon |
| Qualcomm Cloud AI / Dragonfly | Plugin de hardware de MAX | Plugin C ABI + MAX | Datacenter |
| TPU/aceleradores PCI | `/dev/accel/accel*` | Plugin específico | Cómputo dedicado |

**Modelo de uso:**

```mojo
# Inferencia: artefacto AOT de MAX con degradación GPU/NPU→CPU
from facade import load_model, infer
var model = load_model("modelo.m")
var y = infer(model, inputs)   # List[Tensor]

# Kernel dedicado: a través de plugin conforme
var npu = rt.device(kind=DeviceKind.accelerator)
var out = hal.run(npu, custom_kernel, args=(in_buf, n))
```

**Consideraciones:**

- Los NPU suelen exigir formatos cuantizados y layouts propios: el adaptador convierte desde `Tensor` de MAX.
- La cuantización se realiza con `max quantize` (`NVFP4`, `MXFP4`, `MXFP8`) y el artefacto se distribuye con `max export`.
- La disponibilidad depende del driver y de la versión del runtime del vendor: la detección confirma con self-test, no solo con la ruta.
- Errores de dispositivo → cuarentena y degradación a GPU/CPU; nunca fallo silencioso.

### 12.7. Guía de aceleración FPGA, DSP y ASIC <a id="s12-7"></a>

#### 12.7.1. FPGA

**Modelo de integración:** el HDL y la síntesis los hace el toolchain del vendor; tux-framework actúa como cliente a través de un plugin:

1. **Target**: describir el chip en `targets.mojo` (triple, layout, SMEM, regiones de memoria).
2. **Hooks o kernel fijo**: si el hardware expone kernels fijos, declarar `BuiltinKernel`; si admite compilación, aportar `hooks` y *compiler plugin*.
3. **Driver plugin**: implementar la ABI C (`tux-frameworkDriverVTable`) envolviendo XRT/OpenCL/API del vendor.
4. **Registro**: `PluginLoader` carga el `.so` con `dlopen` y lo valida.

**Descubrimiento:** `/sys/class/fpga*`, IDs PCI, enumeración de plataformas XRT/OpenCL.

**Flujo de uso:**

```mojo
var fpga = rt.device(kind=DeviceKind.fpga, prefer=BackendId.xrt)
var in_b = fpga.allocate[dtype = .int16, space = .dmabuf](len = n)
var out_b = fpga.allocate[dtype = .int16, space = .dmabuf](len = n)
in_b.copy_from(host_in)
var t = fpga.stream().enqueue(builtin_kernel("krnl_fft"), args=(in_b, out_b, n))
t.wait()
```

**Reglas:**

- Los `BuiltinKernel` declaran `wcet_ns` y `min_elements` (los FPGA suelen tener latencia de lanzamiento y transferencia alta).
- La memoria DMA-BUF/coherente es preferente; el runtime verifica la máscara `mem_spaces`.
- La conformidad exige pasar el suite KAT funcional y no asignar en `kernel_launch`.

#### 12.7.2. DSP

**Dispositivos objetivo:** DSP Hexagon (Qualcomm, vía `fastrpc`), DSP de audio/visión en SoC, TI K3/Jacinto (vía `remoteproc`/V4L2), DSP de control industrial.

**Características y enfoque:**

| Aspecto | Especificación tux-framework |
|---|---|
| Detección | `/dev/fastrpc-*`, `/dev/omap*`, `remoteproc`, Device Tree |
| Memoria | Compartida (`DMA_BUF` / `MANAGED`) con alineación y restricciones del DSP |
| Ejecución | Tareas cortas y deterministas; cola acotada; prioridad de tiempo real |
| WCET | Declarado por kernel; validado con el validador WCET |
| Uso típico | Filtros, FFT, control de lazo cerrado, audio |

```mojo
# Procesado de señal con presupuesto temporal
var dsp = rt.device(kind=DeviceKind.dsp)
var cfg = Config.auto().realtime().with_budget_ns(50_000)
var out = hal.map(fft_kernel, src=signal, dst=spectrum, cfg=cfg)
```

#### 12.7.3. ASIC y aceleradores dedicados

- **Integración:** idéntica a FPGA/DSP: plugin C ABI + `BuiltinKernel` o kernel compilable.
- **Dependencias:** SDK y runtime del vendor quedan encapsulados en el plugin; el núcleo compila sin ellos (`dlopen` diferido).
- **Riesgo principal:** versiones de driver/runtime; el manifiesto del plugin declara la versión y el self-test valida.
- **Fallback:** siempre a GPU o CPU con resultado bit-idéntico en KAT.

#### 12.7.4. Tabla resumen por clase de acelerador

| Clase | Programabilidad | Memoria típica | Latencia de envío | Fortaleza principal | Cuándo elegirlo |
|---|---|---|---|---|---|
| **CPU vectorial** | Total (Mojo) | Host / managed | Muy baja | Universalidad, control | Workloads pequeños/medianos, control, RT |
| **GPU** | Kernel (SIMT) | Device / unified | Media | Throughput masivo | Datos grandes, paralelismo de datos |
| **NPU/ASIC** | Grafo/modelo | Device / DMA-BUF | Media-alta | Eficiencia en inferencia | Modelos ML, operadores fijos |
| **FPGA** | Dataflow / fijo | DMA-BUF / managed | Alta | Pipeline personalizado | Flujos de datos dedicados, baja latencia por dato |
| **DSP** | Tareas / kernel | Compartida | Baja-media | Determinismo y tiempo real | Señal, control, audio |

### 12.8. Aceleradores vectoriales y matriz de decisión <a id="s12-8"></a>

#### 12.8.1. La unidad vectorial como acelerador de primera clase

Las extensiones vectoriales de la CPU se modelan como un backend más (`VectorBackend`), con la misma compuerta de capacidad y KAT:

| Plataforma | Unidad vectorial / matricial | Modelo en tux-framework | Ancho típico |
|---|---|---|---|
| x86_64 | SSE/AVX/AVX2/AVX-512/AVX10, AMX | `CapabilitySet.AVX*`, `AMX` | 16–64 B (AMX: tiles) |
| ARM64 | NEON, SVE, SVE2, SME | `NEON`, `SVE`, `SVE2`, `SME` | 16 B fijo / SVE variable |
| RISC-V 64 | RVV 1.0 | `RVV` | variable (VLEN) |
| LoongArch64 | LSX, LASX | `LSX`, `LASX` | 16–32 B |

```mojo
# El mismo kernel usa el ancho que reporta la plataforma
comptime W = simd_width_of[DType.float32]()
# AVX-512 → 16 lanes; AVX2/NEON → 8/4; RVV → según VLEN
```

**Reglas:**

- `simd_width_of` y `optimal_width` son la única fuente de ancho; jamás constantes fijas.
- Los kernels vectoriales siempre tratan la cola (§8.5.3).
- La selección entre ancho mayor y menor la decide el modelo de coste y el KAT, no la preferencia estática.
- En RISC-V, `Zvbc` vectorial no garantiza ser más rápido que escalar: se mide en `init` y se elige.

#### 12.8.2. Matriz de decisión de acelerador

```mermaid
flowchart TD
    S[Operación solicitada] --> N{Tamaño >= umbral medido?}
    N -->|no| CPU[CPU vectorial]
    N -->|sí| T{Tipo de carga}
    T -->|inferencia / operadores fijos| NPU[NPU / ASIC si disponible]
    T -->|paralelismo de datos masivo| GPU[GPU si disponible]
    T -->|pipeline de datos dedicado| FPGA[FPGA si disponible]
    T -->|señal / control en tiempo real| DSP[DSP si disponible]
    T -->|transformación general| GPU
    NPU --> OK{KAT verde y rentable?}
    GPU --> OK
    FPGA --> OK
    DSP --> OK
    OK -->|sí| RUN[Ejecutar]
    OK -->|no| CPU
    RUN --> R[Task / Event]
    CPU --> R
```

#### 12.8.3. Criterios de selección cuantitativos

| Criterio | Pregunta | Decisión |
|---|---|---|
| Tamaño del workload | ¿`n ≥ threshold(dispositivo)`? | Si no, CPU vectorial |
| Transferencia | ¿`bytes / B_link` domina el tiempo de cómputo? | Si sí, evitar offload o usar DMA-BUF/managed |
| Reutilización | ¿El dato se usa en varios kernels? | Residencia en `DEVICE` y `CommandGraph` |
| Precisión | ¿El backend soporta el `dtype` requerido? | Filtro duro por `CapabilitySet` |
| Latencia | ¿Hay presupuesto de tiempo real? | Preferir CPU/DSP deterministas; `STAGING` |
| Eficiencia energética | ¿Hay restricción de energía? | NPU/FPGA para flujos dedicados |
| Corrección | ¿Pasa KAT y tiempo constante? | Compuerta obligatoria |

#### 12.8.4. Resumen de la interfaz uniforme

| Nivel | Abstracción | Tipo principal | Garantía |
|---|---|---|---|
| Usuario | Operación | `hal.map`, `hal.reduce`, `hal.crc`, `hal.infer` | Transparencia y fallback |
| Control | Dispositivo/stream/buffer | `Device`, `Stream`, `Buffer`, `Task` | Control explícito y async |
| Contrato | Traits y plugins | `Device`, `Kernel`, `Backend`, `Executor` | Extensibilidad sin tocar el núcleo |
| Plataforma | Sys/plugins | `CapabilitySet`, `tux-frameworkDriverVTable`, `PluginHooks` | Aislamiento de ISA y vendor |

---

<a id="s13"></a>
## 13. Requisitos del framework <a id="s13"></a>

### 13.1. Compatibilidad <a id="s13-1"></a>

| Requisito | Especificación |
|---|---|
| **Lenguaje** | Mojo 1.3 (patrón `enum`/`union`/`guard`/`match`, `except` tipado, inferencia de lambdas) |
| **Metaprogramación** | `comptime`, `@inline`, `@fieldwise_init`, `@align(64)`, `@export` + `abi(.c)`, `@implicit`, `llvm_intrinsic`, closures con captura `{mut/imm/var}` |
| **Herramientas** | `mojo format/build/run/precompile/doc/debug`, `max export/serve/quantize`, `std.testing`, `vectorize`/`parallelize` |
| **Plataforma** | MAX 26.8 (paquetes `max.gpu.host`, `max.gpu`, `max.algorithm`, `max.engine`, `max.nn`, `max.tensor`) |
| **Arquitecturas CPU** | x86_64, ARM64, RISC-V 64, LoongArch64 (extensión) |
| **SO** | Linux (principal), macOS (Apple Silicon); Windows fuera de v1 |
| **Backends GPU** | NVIDIA (CUDA/NVDEC), AMD (ROCm/VAAPI), Intel (VAAPI/Level Zero), Apple (Metal/VideoToolbox), Rockchip (RKMPP/V4L2), Allwinner (CEDRUS), Qualcomm (V4L2) |
| **Backends FPGA/DSP/ASIC** | Vía plugin C ABI (`dlopen`) |
| **Sin dependencias Python** | Prohibidas en código fuente del framework |
| **Toolchains** | LD/LLVM/MLIR del vendor solo a través del plugin; compilación en host sin SDK |

### 13.2. Rendimiento <a id="s13-2"></a>

| Métrica | Umbral | Nota |
|---|---|---|
| Tiempo de `discover()` | **≤ 50 ms** | Objetivo de las pruebas de detección |
| Sobrecarga de `resolve()` con tabla congelada | **≤ 5 ns** | Un puntero + comparación de tier |
| Sobrecarga de `enqueue` (host) | **≤ 10 µs** | Dominada por la API del driver |
| Eficiencia SIMD en kernel caliente | **≥ 80 %** del pico teórico | Medido con `perf`/`callgrind` y `Ir` |
| Escalabilidad paralela | **≥ 0.90×** en `min(cores, 4)` | EVITAR contención en híbridos |
| *Break-even* GPU | **medido por dispositivo** (default 16384 elementos) | Sustituye el umbral fijo |
| Repetición de grafo | **≥ 5×** de reducción de latencia de envío | Frente a envío individual |
| Asignaciones dinámicas en camino caliente | **0** | Verificado con interposición de `malloc` |
| Varianza p99 − p50 en operaciones constantes | **< 1 %** | Requisito de tiempo constante del proyecto |

### 13.3. Portabilidad <a id="s13-3"></a>

- El mismo código de usuario compila y ejecuta en x86_64/ARM64/RISC-V64/LoongArch64 sin `#ifdef` ni selección manual (§8.5).
- Toda especialización de ISA se aísla tras `comptime if` y tras el trait `Backend`; solo `tux_framework.sys` y `tux_framework.backend.cpu_simd` contienen intrínsecos de ISA.
- **Fallback software universal** garantizado: si no hay SIMD ni acelerador, el resultado es idéntico.
- Los plugins no impiden compilar en hosts sin hardware del vendor (`dlopen` diferido).
- La misma fachada funciona en Linux y Apple Silicon; las diferencias de SO quedan en `tux_framework.sys` y en los plugins (§8.6).
- Los decoradores de compilación (`@inline`, `@align`, `@export`), `comptime`, `comptime match`, `llvm_intrinsic` y las closures con captura eliminan coste en runtime sin ramas de plataforma en el código de usuario (§7.5).

### 13.4. Mantenibilidad <a id="s13-4"></a>

| Práctica | Mecanismo |
|---|---|
| **Single Source of Truth** | Tabla de `OpId` y KATs en un único módulo generado; documentación y CI lo consumen |
| **Tipos cerrados** | `enum`/`union` + `match` exhaustivo (el compilador detecta casos faltantes) |
| **Convención de carpetas** | `include/` y `src/` por categoría (regla del proyecto); los `.mojo` siguen `tux_framework/<capa>` |
| **Sin código muerto** | CI rechaza símbolos no usados y ramas de `comptime` inviables |
| **Trazabilidad documental** | Verificación en CI de que cada ruta citada en la documentación existe (resuelve la brecha §2.1) |
| **API versionada** | `tux_framework_ABI_VERSION` y manifiesto de plugin |
| **Tests por capa** | KAT (corrección), benchmark (rendimiento), constante (jitter), integración (dispatch), plugin (conformidad) |

> **Deuda detectada a saldar:** la documentación previa describía componentes y rutas inexistentes en el repositorio. La CI de trazabilidad propuesta convierte esta deuda en un fallo visible en lugar de una expectativa silenciosa.

### 13.5. Determinismo, tiempo real y resiliencia <a id="s13-5"></a>

- **Dispatch congelado** en `discover()`; sin resolución ni asignación en el camino caliente.
- **Arenas** y colas acotadas; presupuesto de memoria por dispositivo.
- **WCET por construcción:** cada `Kernel` declara `wcet_ns(elements)`; el validador WCET lo contrasta con el presupuesto.
- **Compuerta KAT + self-test** antes de activar un backend; un fallo lo pone en cuarentena y degrada a CPU.
- **Resiliencia:** contadores de error por dispositivo, detección de `healthy=false`, y API de cuarentena (`Runtime.quarantine(dev)`).
- **Seguridad:** las rutas de cripto/CRC se marcan `constant_time=True` y se excluyen de reordenamientos no deterministas.
- **Tiempo real duro y blando (`src/tux_framework/rt/`):** `policy.mojo` detecta el soporte del kernel (`PREEMPT_RT`, `isolcpus`, `nohz_full`, `rcu_nocbs`; niveles `RtSupport`: `none`/`basic`/`realtime`/`full`), planifica núcleos housekeeping/RT (`plan_cores`: N ≥ 3 un núcleo RT, N ≥ 5 control dedicado, CPU 0 nunca RT), asigna prioridades POSIX por `RtClass` (1..99) y enlaza el hilo con `bind_current`/`bind_rt`. El modo `hard` solo se concede en Linux con kernel RT y exige `SCHED_FIFO` + afinidad + `mlockall`, degradando a `soft` si falla alguno; `soft` cubre Linux estándar y macOS (QoS `USER_INTERACTIVE`, sin afinidad ni `mlockall`) y se monitoriza con `TscClock`, `LatencyHistogram` y `Watchdog`. No hay asignación dinámica en la ruta de política.
- **Integridad CRC acelerada (implementación actual):** el catálogo CRC (`src/tux_framework/crc/`) cubre 112 variantes; CRC-32C usa la instrucción CRC32 de SSE4.2 (x86_64) o ARM64 detectada en `Runtime.discover()` como `CapabilitySet.CRC32_HW`, con 2 flujos (≥512 B) y 4 flujos (≥1024 B) combinados mediante matrices GF(2) en chunks de 2 bits (16 KiB); el resto de variantes (y CRC-32C solo-CLMUL) usa folding CLMUL genérico con 4 cadenas independientes de 16 B (64 B/grupo), `PCLMULQDQ` (x86, `CapabilitySet.PCLMUL`) o `PMULL` (ARM64, `CapabilitySet.PMULL`), constantes precomputadas por variante (`crc_clmul_constants`, `crc_k64`, `crc_winit`), reducción `K64` y umbrales deterministas, y degrada a slicing-by-16 con tablas precomputadas en `.rodata` (o bitwise sin ramas para tiempo constante; tabla CRC-256 construida por duplicación). El plan se congela en `CrcPlan` (`hardware`/`clmul`/`slicing8`/`table`/`bitwise`); `hal.crc(rt, alg, src, n)` selecciona la ruta según la CPU detectada; la validación de parámetros y `n < 0` usa `HalErrorKind.invalid_argument` en las variantes `*_checked`. Rendimiento medido en AMD Ryzen 7 4800H (Mojo 1.3.0): CRC-32C hardware ~7–23 GB/s, slicing-by-16 ~2,05–2,09 GB/s, tabla ~0,10–0,28 GB/s, bitwise ~0,059 GB/s; CLMUL 3,7–127× software (hasta ~7,4 GB/s a 4 KiB); ciclos TSC/op y `perf stat` en `docs/MANUAL-FUNCIONALIDADES-tux-framework.md` §22.62 y §22.64.
- **Capacidades genéricas de red L2, TDMA y almacenamiento (`src/tux_framework/{net,rt,storage}`):** `net/raw_l2` ofrece sockets Ethernet de capa 2 crudos (`RawL2Socket`, `send`/`send_at` con `SO_TXTIME` y degradación a envío inmediato, `recv` con `poll(2)` acotado por reloj monótono) sobre `AF_PACKET` en Linux y `/dev/bpf*` en macOS; `bpf_buf` es un `List[UInt8]` perezoso que solo se asigna al abrir BPF (32 KiB en macOS, `RawL2Socket` = 64 B en Linux). `rt/tdma` aporta `TokenBucket` (`refill` en `UInt128`) y `TdmaCycle` (`phase_ns` sin división) para planificación time-triggered portable sin FPU. `storage/resilience` aporta WAL con CRC-32C (`WalWriter`, `wal_replay_count`) y golden image atómica (`golden_save`/`golden_load` con `tmp`+`fsync`+`rename`), con banderas de `open` seleccionadas en compilación Linux/macOS. Las tres capacidades son sin asignación dinámica en caliente y se verifican con `test_raw_l2`, `test_tdma` y `test_storage_resilience`.

---

<a id="s14"></a>
## 14. Casos de uso objetivo <a id="s14"></a>

| # | Caso de uso | Hardware objetivo | Operación tux-framework | Métrica de éxito |
|---|---|---|---|---|
| U1 | **Integridad de tramas industriales** (EtherCAT/CAN/Modbus) | CPU + CRC hardware | `hal.crc32c`, `hal.crc_param` | Latencia acotada; KAT verde en todos los tiers |
| U2 | **Cifrado/hash de almacenamiento** | AES-NI/VAES/SHA-NI, ARMv8 crypto, Zkne/Zknd | `hal.aes_*` (ECB/CTR/CBC/GCM), `hal.sha*`, `hal.hmac_*`, `hal.random_bytes`/`Csprng` | KAT AES/SHA/HMAC/CTR_DRBG (FIPS-197, FIPS 180-4, RFC 4231, SP 800-38A/38D, SP 800-90A) y estadísticas CSPRNG en verde; 49×–751× AES y 6,6× SHA-NI sobre software (ver `docs/CRYPTO-PERFORMANCE-REPORT.md`) |
| U3 | **Control de motores / CNC en tiempo real** | CPU con núcleos aislados + DSP | `hal.map` con `Config.realtime()` | p99−p50 < 1 %; cero asignaciones |
| U4 | **Inferencia ML embebida** | GPU/NPU vía MAX | `hal.infer` → `InferenceSession` | Igual resultado CPU vs acelerador; `max export` reutilizable |
| U5 | **Transcodificación / visión** | VAAPI, NVDEC, RKMPP, V4L2, CEDRUS | `hal.decode`/`hal.scale` | Copias cero cuando DMA-BUF está disponible |
| U6 | **Procesado de señal (audio/visión)** | DSP Hexagon / TI K3 | `hal.map`/`hal.fft` vía plugin | Solapamiento host/dispositivo ≥ 70 % |
| U7 | **Filtrado/transformación masiva** | CPU SIMD + GPU | `hal.map`/`hal.reduce` | Escalado casi lineal en 1–4 núcleos |
| U8 | **Aceleración FPGA personalizada** | FPGA vía OpenCL/XRT | `hal.run(plugin_kernel)` | Conformidad de plugin + WCET declarado |
| U9 | **Pipeline multi-etapa repetitivo** | Cualquiera | `CommandGraph.replay` | ≥ 5× menos latencia de envío |
| U10 | **Fallback en host sin acelerador** | CPU genérica | Todo el *Tier 0* | Resultado bit-idéntico al de acelerador |

---

<a id="s15"></a>
## 15. Criterios de rendimiento esperados <a id="s15"></a>

### 15.1. Metodología de medición

- **Métricas deterministas primero:** instrucciones retiradas (`Ir`) vía `callgrind` para comparar implementaciones sin ruido de reloj (práctica del proyecto).
- **Percentiles:** reportar `p50`, `p95`, `p99` y jitter (`p99−p50`), no solo la media.
- **Corpus:** datos sintéticos + reales; al menos tres tamaños (L1/L2/L3).
- **Afinidad:** `taskset` a 1, 2 y 4 núcleos; probar también CPU híbrida si existe.

### 15.2. Objetivos por clase de carga

| Clase | Indicador | Objetivo v1 |
|---|---|---|
| **Latencia de dispatch** | ns/llamada (plan congelado) | ≤ 5 ns |
| **Latencia de envío** | µs/envío (async) | ≤ 10 µs |
| **Init** | ms | ≤ 50 ms |
| **Memoria-bound CPU** | % del ancho de banda efectivo | ≥ 80 % |
| **Compute-bound CPU** | % de pico FLOPS/ops | ≥ 75 % |
| **Speedup GPU** | vs CPU para n ≫ umbral | ≥ 3× en operaciones aptas |
| **Escalado hilos** | eficiencia 1→4 hilos | ≥ 0.90 |
| **Energía/eficiencia** | ops por vatio (relativo) | Mejora monotónica al habilitar acelerador |
| **Cero asignaciones** | nº de `malloc` en camino caliente | 0 |

### 15.3. Presupuesto de WCET (por construcción)

```
T_wcet(kernel, n) = L_dispatch + bytes(n)/B_min + cycles_ops(n)/f_min + L_sync
```

Cada `Kernel` expone `wcet_ns(n)`; el plano de control valida `wcet_ns(n) ≤ budget_ns` (con margen del 10 %, el mismo del validador WCET) antes de habilitar el backend para rutas de tiempo real.

---

<a id="s16"></a>
## 16. Plan de implementación por fases <a id="s16"></a>

```mermaid
gantt
    title tux-framework — Plan por fases (F0–F6)
    dateFormat  YYYY-MM-DD
    axisFormat  %m/%d
    section Núcleo
    F0 Modelo y descubrimiento     :f0, 2027-01-04, 4w
    F1 Memoria heterogénea         :f1, after f0, 4w
    section Ejecución
    F2 Dispatch y ejecución síncrona :f2, after f1, 4w
    F3 Modelo asíncrono            :f3, after f2, 4w
    section Aceleradores
    F4 GPU/NPU vía MAX             :f4, after f3, 5w
    F5 FPGA/DSP/ASIC (plugins)     :f5, after f4, 5w
    section Endurecimiento
    F6 WCET, constant-time, empaquetado :f6, after f5, 4w
```

| Fase | Alcance | Entregables | Criterio de salida (verificable) |
|---|---|---|---|
| **F0** | Reparar el prototipo de detección, modelo de capacidades, `Runtime.discover`, `DeviceGraph`, informes | `tux_framework.core`, `tux_framework.sys`, tests de detección | `discover()` ≤ 50 ms; detección correcta en x86/ARM/RISC-V; `diagnose()` determinista |
| **F1** | Espacios de memoria, `Buffer`, `ArenaAllocator`, política de colocación, DMA-BUF | `tux_framework.memory`, tests de alineación/cero-asignación | 0 `malloc` en camino caliente; KAT de copia y solape; alineación 64 B |
| **F2** | `DispatchTable` congelada, `comptime` kernels, modelo de coste, KAT gate | `tux_framework.dispatch`, benchmarks base | `resolve` ≤ 5 ns; KAT verde; umbral calibrado por dispositivo |
| **F3** | `Stream`, `Event`, `Task`, `CommandGraph`, backpressure, cancelación | `tux_framework.exec`, tests de orden y latency | Orden FIFO; replay ≥ 5×; cancelación sin estado inconsistente |

> **Nota de implementación (Fase IV-B):** `exec/graph.mojo` implementa
> `CommandNode` y `CommandGraph` con `Array` fijo de 32 nodos (sin malloc),
> `record()` con `out_of_memory`, `prepare(rt)` que resuelve slots una sola vez
> y `replay(rt)` FIFO que ejecuta sobre esos slots sin revalidar capacidades;
> `cancel()` descarta nodos pendientes sin dejar estado inconsistente.
> `exec/stream.mojo` añade `enqueue_graph`/`submit_graph`/`cancel` enganchando
> `Event` y `Task`.
>
> **Nota de implementación (motor asíncrono determinista):** `exec/reactor.mojo`
> encapsula `read_hw_cycles`/`cpu_relax` y los reactores nativos (`io_uring`
> SQPOLL→`epoll`+`eventfd` en Linux, `kqueue` en macOS, `busy` portable);
> `exec/executor.mojo` implementa `trait Executor`/`HalExecutor` con
> `TaskRingBuffer` de 64 `TaskSlot` alineados (64 B Linux/ARM/RISC-V/LoongArch,
> 128 B Apple Silicon), máscaras `UInt64` con `llvm.cttz.i64`/`ctpop.i64`,
> watchdog WCET (`wcet_exceeded`/`timeout`), cuarentena, modo `constant_time`
> y afinidad P-Core/NUMA; `exec/coro_ops.mojo` concentra `__async`/`__await`
> (confinados por `check_traceability.py`) con primitivas escalares y fachadas
> síncronas que propagan `HalError` tipado. `exec/stream.mojo` añade
> `submit_graph_async`/`wait_graph_async`. **Preparación para Structured
> Async:** `tools/ci/check_traceability.py` (160 rutas) escanea código real
> (ignora docstrings/cadenas/comentarios), confina los tokens inestables
> (`__async`, `__await`, `Coroutine`) y los futuros estables (`async def`,
> `await`) a `exec/coro_ops.mojo` (frontera única con marca
> `[FRONTERA DE MIGRACIÓN]`) y `exec/executor.mojo` (solo consumo sin tokens en
> código), exige todos los tokens de `coro_ops.mojo` en/tras la marca y prohíbe
> sintaxis mixta. La API pública (`HalExecutor`, `Executor`, `Event`, `Task`,
> `Stream`, `CommandGraph`, `await_event`/`await_join`/`await_race`,
> `run_await_*`) no expone corrutinas. La migración mecánica está automatizada
> con `python3 tools/ci/migrate_async_tokens.py --to-stable` (reversa
> `--to-unstable`, validación `--check`, `--dry-run`, `--root`; ida/vuelta
> verificada, respeta docstrings y comentarios). Al estabilizarse `async`/
> `await`: ejecutar la herramienta, simplificar si el nuevo ABI lo permite la
> tabla escalar (`event_word`/`Int` → `Event`/`HalError` tipado), actualizar
> `check_traceability.py` y revalidar las 54 suites, los 3 modos, el
> cross-compile y `bench_async`, usando `test_executor`, `test_async`,
> `test_executor_jitter` y `bench_async` como contrato de regresión.
| **F4** | Backend CPU SIMD maduro + GPU/NPU vía MAX (`DeviceContext`/`InferenceSession`) | `tux_framework.backend.max`, `tux_framework.backend.cpu` | Paridad CPU/GPU en KAT; umbral medido; `hal.infer` funcional |
| **F5** | ABI C de driver, `dlopen`, hooks de compilación, conformidad; FPGA/DSP/ASIC | `tux_framework.plugin`, suite de conformidad, plugin de ejemplo | Plugin de ejemplo pasa conformidad; compila sin SDK del vendor |
| **F6** | WCET por construcción, tiempo constante, PGO/BOLT/Propeller, SDK y docs | herramientas WCET, informes, paquete SDK | Todos los umbrales §13.2/§15.2 verdes en CI; trazabilidad documental sin fallos |

> **Entregables documentales asociados:** las guías de interfaz uniforme y por clase de acelerador (§12.5–§12.8), las guías multi-arquitectura y multi-SO (§8.5–§8.6) y el catálogo de decoradores y herramientas (§7.5–§7.8) se mantienen sincronizados con cada fase y se validan en CI.

### 16.1. Hitos verificables

- [ ] **M0 (fin F0):** `Runtime.discover()` pasa en las tres arquitecturas y el informe `diagnose()` es reproducible bit a bit.
- [ ] **M1 (fin F1):** prueba de interposición confirma cero asignaciones en `map`/`enqueue`.
- [ ] **M2 (fin F2):** tabla congelada resuelve en ≤ 5 ns; KAT verde en todos los niveles.
- [ ] **M3 (fin F3):** grafo repetido con ≥ 5× menos latencia de envío.
- [ ] **M4 (fin F4):** `hal.infer` y `hal.map` con paridad CPU/GPU.
- [ ] **M5 (fin F5):** plugin de ejemplo (FPGA/OpenCL o DSP) conforme y cargado con `dlopen`.
- [ ] **M6 (fin F6):** CI con WCET, tiempo constante y trazabilidad documental en verde.

---

<a id="s17"></a>
## 17. Riesgos y mitigaciones <a id="s17"></a>

| # | Riesgo | Prob. | Impacto | Mitigación |
|---|---|---|---|---|
| R1 | Fragmentación de APIs de vendor (GPU/NPU) | Alta | Alto | Plugin C ABI + `dlopen`; no acoplar el núcleo a MAX GPU API |
| R2 | Deriva entre documentación, pruebas y código | Alta | Alta | CI de trazabilidad documental; KAT como Single Source of Truth |
| R3 | Coste de latencia en `enqueue` en dispositivos lentos | Media | Medio | Grafos de comandos; colas acotadas; solapamiento host/device |
| R4 | No determinismo de memoria unificada | Media | Alto | Política `place_staging` para rutas de tiempo real; `place_managed` solo opt-in |
| R5 | Erratas y mitigaciones de seguridad degradan rendimiento | Media | Medio | Modelo de coste medido en `init`; documentar penalizaciones; tests con/sin mitigación |
| R6 | El prototipo de partida no compila | Cierta | Medio | F0 repara y tipa; tests de compilación en CI |
| R7 | Ausencia de `async` estabilizado en Mojo 1.3 | Media | Medio | Primitivos propios `Task`/`Event`; aislar `__async` tras `Executor` |
| R8 | Pilas de compilación de FPGA/DSP muy propias | Alta | Medio | Delegar en el *compiler plugin* del vendor; tux-framework solo define hooks |
| R9 | Sobrecoste de `enum`/`union` en camino caliente | Baja | Bajo | `comptime` + tablas; medir con `Ir` |
| R10 | Cobertura desigual de CRC hardware | Alta | Bajo | Fallback software obligatorio (recomendación de la especificación de SBC) |

---

<a id="s18"></a>
## 18. Registro de decisiones de diseño (ADR) <a id="s18"></a>

| ADR | Decisión | Alternativas descartadas | Justificación |
|---|---|---|---|
| **ADR-01** | Congelar la tabla de dispatch en `discover()` | Resolución per-call; `ifunc` | Determinismo, WCET, jitter mínimo; `ifunc` no existe en Mojo |
| **ADR-02** | Tipos cerrados Mojo 1.3 (`enum`/`union`/`match`) para el dominio | Cadenas/tablas hash | Exhaustividad en compilación; elimina errores por cadena |
| **ADR-03** | Plugins con Mojo `targets`/`hooks` + driver C `dlopen` | Monolito con `#ifdef`; solo LLVM | Aísla el bring-up; compila sin SDK; replica el éxito de MAX |
| **ADR-04** | Cero asignación dinámica en rutas críticas (arenas/pools) | `malloc` bajo demanda | Requisito de tiempo real y de WCET acotado |
| **ADR-05** | Compuerta KAT + self-test + WCET para activar backend | Confiar en la detección | La detección indica presencia; la corrección se demuestra |
| **ADR-06** | Memoria: `MANAGED` opt-in, `STAGING` por defecto en RT, `DMA_BUF` cuando existe | Solo `MANAGED` | Evita migraciones no deterministas; aprovecha zero-copy real |
| **ADR-07** | Asincronía por `Stream`/`Event`/`Task`/`Graph` | Hilo oculto por envío | Control del orden, backpressure y cancelación |
| **ADR-08** | Umbral de offload medido por dispositivo en `init` | Umbral fijo `16384` | El punto de rentabilidad depende de ancho de banda y latencias reales |
| **ADR-09** | La API pública no referencia tipos de MAX; hay un adaptador | Exponer `DeviceContext` directamente | Desacopla del proveedor; permite GPU, FPGA, DSP con la misma fachada |
| **ADR-10** | Separar `DeviceKind` de `BackendId` | Un solo enum en el modelo de partida | Evita mezclar clases de dispositivo con proveedores de offload |
| **ADR-11** | Alineación 64 B y layout SoA por defecto | Layout AoS | Convención de alineación del proyecto y vectorización/DMA |
| **ADR-12** | Errores tipados y degradación explícita | `except:` genérico | Evita silenciar fallos; se alinea con Mojo 1.3 |
| **ADR-13** | Decoradores y `comptime` para abstracciones de coste cero | Vtables dinámicas y ramas en runtime | Elimina coste en el camino caliente; el estado inválido no compila |
| **ADR-14** | Interfaz uniforme para todas las clases de acelerador (`Device`/`Kernel`/`Stream` + `BuiltinKernel`) | API distinta por tipo de dispositivo | Transparencia y portabilidad; el código de usuario no cambia al cambiar de hardware |
| **ADR-15** | Aislar diferencias de SO en `tux_framework.sys` y plugins (`dlopen`/`.so`/`.dylib`) | Ramas de sistema operativo en el código de usuario | Una sola fachada en Linux y Apple; mantenimiento localizado |
| **ADR-16** | Herramientas y gates integrados en el flujo (`mojo format/build/run`, `max export`, `Ir`, WCET) | Verificación manual | Calidad medible y regresiones detectadas en CI |
| **ADR-17** | KSC con `comptime match` y `@inline(policy)` | `if/elif` en runtime sobre `dtype`/ancho | Solo se emite el brazo del target; cero ramas en caliente |
| **ADR-18** | Closures con captura `{mut, imm, var}` como kernels de `vectorize`/`parallelize` | `@parameter` (eliminado en 1.3) | Código especializado, componible y sin estado global |

---

<a id="s19"></a>
## 19. Referencias <a id="s19"></a>

### Mojo 1.3 y MAX 26.8

- Mojo v1.3.0 — notas de versión: <https://mojolang.org/releases/v1.3.0/>
- Mojo releases / changelog: <https://docs.modular.com/mojo/changelog/>
- Mojo — documentación y manual: <https://docs.modular.com/mojo/manual/>
- Mojo — página oficial: <https://www.modular.com/mojo>
- MAX 26.8 + Mojo 1.3 (20 modelos, 13 arquitecturas, sum types): <https://www.modular.com/blog/max-26-8-20-new-models-across-13-architectures-and-mojo-1-3-sum-types>
- MAX 26.8 — changelog de versión: <https://max.modular.com/releases/v26.8/>
- *Accelerating hardware bringup in MAX with plugins* (sistema de plugins de hardware): <https://www.modular.com/blog/accelerating-hardware-bringup-in-max-with-plugins>
- MAX hardware plugins — código y plantillas: <https://github.com/modular/modular/tree/main/plugins>
- MAX GPU programming fundamentals: <https://docs.modular.com/mojo/manual/gpu/fundamentals/>
- `DeviceContext` API: <https://docs.modular.com/stable/api/mojo/max/gpu/host/device_context/DeviceContext/>
- Tutorial de GPU con Mojo: <https://docs.modular.com/mojo/manual/gpu/intro-tutorial/>

### Lenguaje Mojo 1.3: referencia de la sintaxis usada

- Decoradores (`@inline`, `@export`, `@fieldwise_init`, `@align`, `@implicit`, `@unavailable`): <https://mojolang.org/docs/reference/decorators/>
- `InlineLevel` y `@inline(policy)`: <https://mojolang.org/docs/std/builtin/inline_level/InlineLevel/>
- `llvm_intrinsic`: <https://mojolang.org/docs/std/sys/intrinsics/llvm_intrinsic/>
- `vectorize` y `vectorize` con `evl`: <https://mojolang.org/docs/std/algorithm/backend/vectorize/vectorize/>
- `parallelize` (MAX `max.algorithm`): <https://max.modular.com/api/mojo/max/algorithm/backend/cpu/parallelize/parallelize/>
- Closures y listas de captura `{mut, imm, var}`: <https://mojolang.org/docs/manual/functions/closures/>
- Errores tipados y `try`/`except` múltiple: <https://mojolang.org/docs/manual/errors/>
- `Pointer`, `MutPointer`, `ImmPointer`, `unsafe_load`/`unsafe_store`: <https://mojolang.org/docs/std/memory/pointer/Pointer/>
- `Allocation`, `alloc`/`dealloc`, `Layout`: <https://mojolang.org/docs/std/memory/alloc/Allocation/>
- `Array` de tamaño fijo: <https://mojolang.org/docs/std/collections/array/Array/>
- `TestSuite` y `std.testing`: <https://mojolang.org/docs/tools/testing/>
- CLI de Mojo (`build`, `run`, `format`, `precompile`, `debug`, `doc`): <https://mojolang.org/docs/cli/>

### Programación heterogénea y modelos portables

- Khronos — SYCL 2020: <https://www.khronos.org/sycl/>
- Arndt, Lebrun-Grandié, Trott — *Experiences with implementing Kokkos' SYCL backend*: <https://dl.acm.org/doi/fullHtml/10.1145/3648115.3648118>
- ENCCS — *Portable kernel-based models* (Kokkos, alpaka, RAJA, SYCL, OpenCL): <https://enccs.github.io/gpu-programming/8-portable-kernel-models/>
- Intel — *Level Zero API backend*: <https://www.intel.com/content/www/us/en/developer/articles/technical/zero-in-on-level-zero-oneapi-open-backend-approach.html>
- Vulkan Docs — *OpenCL on Vulkan*: <https://docs.vulkan.org/tutorial/latest/Advanced_Vulkan_Compute/05_OpenCL_on_Vulkan/01_introduction.html>
- *Unleashing OpenCL's secrets* (tipos de dispositivo, ICD, command lists): <https://www.thesoftwarefrontier.com/p/unleashing-opencls-secrets>
- Harmonia — *Unified Framework for Heterogeneous FPGA Acceleration in the Cloud* (ASPLOS '25): <https://xcwanandy.github.io/papers/2025/harmonia-asplos25.pdf>
- *The Future of Heterogeneous Computing: Integrating CPUs, GPUs and FPGAs*: <https://ijetcsit.org/index.php/ijetcsit/article/download/26/16>
- *High-level Programming of Vulkan-based GPUs Through OpenMP* (IJPP 2026): <https://link.springer.com/article/10.1007/s10766-026-00816-8>

### Dispatch dinámico y multiversión

- Johnny's Software Lab — *CPU Dispatching: Make your code both portable and fast*: <https://johnnysswlab.com/cpu-dispatching-make-your-code-both-portable-and-fast/>
- Magnum Engine Blog — *Convenient CPU feature detection and dispatch* (GNU IFUNC): <https://blog.magnum.graphics/backstage/cpu-feature-detection-dispatch/>
- Shnatsel — *The state of SIMD in Rust in 2026* (multiversión en la práctica): <https://shnatsel.github.io/state-of-simd-rust-2026/>
- Deep Engineering #17 — AVX10.2 y RVV, multiversión (`target_clones`/ifunc): <https://deepengineering.substack.com/p/deep-engineering-17-simd-in-2025avx102>

### Arquitectura específica de plataformas

- Linux Kernel — *Scalable Matrix Extension support for AArch64* (SME): <https://docs.kernel.org/arch/arm64/sme.html>
- RISC-V International — perfil RVA23 (ratificación): <https://riscv.org/announcements/2024/10/riscv-announces-ratification-of-the-rva23-profile-standard/>
- SpacemiT K3 — datasheet y Vector Crypto: <https://www.spacemit.com/community/document/info?lang=en&nodepath=hardware/key_stone/k3/k3_docs/k3_ds.md>
- RISC-V Docs — especificaciones de extensiones (Zknh, Zkne, Zvkn, Zvbc): <https://docs.riscv.org/reference/isa/>

---

<a id="s20"></a>
## 20. Anexos <a id="s20"></a>

### Anexo A — Mapa de módulos

La separación modular divide el código en tres componentes con raíces propias;
el detalle de interfaces y builds está en `docs/MODULARIZACION-tux-framework.md`.

```text
tux_framework_common/                # -I src/tux_framework_common (sin runtime)
├── contracts/
│   ├── errors.mojo           # HalError, HalErrorKind
│   ├── domain.mojo           # Arch, OS, DeviceKind, Vendor, MicroArch, BackendId
│   ├── capabilities.mojo     # CapabilitySet, DeviceDescriptor, DeviceGraph
│   ├── tensor.mojo           # Tensor, TensorDType, QuantFormat
│   ├── config.mojo           # Config
│   ├── placement.mojo        # PlacementPolicy
│   ├── logging.mojo          # LogLevel, LogSink, format_log
│   └── gpu_iface.mojo        # GpuMeasure, GpuCalibrator, GpuBackend, GpuProvider
├── memory/
│   ├── buffer.mojo           # Buffer[dtype, space]
│   └── arena.mojo            # ArenaAllocator
└── integrity/
    └── fec/{gf256,reed_solomon}.mojo   # GF(2⁸) 0x11D y RS(10,8)/RS(16,8)
    # CRC (112 variantes, incl. CRC-32C) vive en tux_framework/crc (nativo)

tux_framework_gpu/                   # -I src/tux_framework_gpu (MAX)
├── runtime/{state,session,calibrate}.mojo
├── kernels/{generic,arch/{nvidia,amd,apple}}.mojo
├── operators/{general,plan,buffer}.mojo
├── inference/engine.mojo     # MaxModel, load_model, infer
└── facade/{api,__init__}.mojo

tux_framework/                       # -I src (HAL Mojo nativo)
├── core/
│   ├── runtime.mojo          # Runtime, discover(), discover_with_gpu(), refresh(), diagnose()
│   └── telemetry.mojo        # Telemetry de coste cero
├── sys/                      # cpuid, devicetree, fs, hwcaps, topology, power, datapath
├── memory/                   # zerocopy, pool (DMA-BUF/UMA y BufferPool + prefault)
├── exec/                     # stream, event, task, graph, queue (MpmcQueue/SeqLock/SnapshotAB), reactor, executor, coro_ops
├── dispatch/                 # registry, specialization, table, cost, fusion
├── plugin/                   # loader, hooks, driver_abi
├── backend/                  # cpu_simd, plugin_bridge
├── gpu/                      # ruta GPU nativa Mojo (hw, init, kernels, driver)
├── crc/, crypto/             # catálogo CRC (112 variantes + crc32_combine) y AES/VAES/GHASH/SHA/DRBG
├── ipc/                      # shm_channel (ABI 0x000230), uds_client/uds_server (SCM_RIGHTS), shm_page, corert
├── net/                      # raw_l2 (sockets L2 crudos AF_PACKET/BPF; bpf_buf perezoso)
├── storage/                  # resilience (WAL con CRC-32C, golden image atómica)
├── wire/                     # pdu_codec (helpers LE y CRC-32 de dos segmentos)
├── rt/                       # fastclock (TscClock/LatencyHistogram/Watchdog), sched (FIFO/CPUs), policy (RT duro/blando), tdma (TokenBucket/TdmaCycle)
└── api/
    └── hal.mojo              # fachada Tier 0 (map/reduce/crc/crypto/GPU)
```

### Anexo B — Contrato de nombres y convenciones

| Elemento | Convención | Ejemplo |
|---|---|---|
| Tipos | `PascalCase` | `DeviceDescriptor` |
| Casos de `enum` | `snake_case` en minúscula | `.x86_64`, `.managed` |
| Traits | `PascalCase` sin prefijo | `Device`, `Allocator` |
| Funciones públicas | `snake_case` | `discover()`, `enqueue()` |
| Constantes de capacidad | `MAYÚSCULAS` | `CapabilitySet.AVX512` |
| Archivos | `snake_case.mojo` | `dispatch_table.mojo` |
| Carpetas | `snake_case` | `tests/constant_time/` |
| ABI C | prefijo `tux_framework_` / `tux-framework` | `tux-frameworkDriverVTable` |

### Anexo C — Checklist de aceptación de la especificación

- [x] Análisis documental e inventario real del estado de partida (§2.1)
- [x] Análisis estructural y defectos concretos del prototipo de partida (§2.2–§2.4)
- [x] Investigación del estado del arte con alternativas comparadas (§3)
- [x] Arquitectura por capas y componentes con diagramas Mermaid (§5)
- [x] Interfaces/contratos en Mojo 1.3 (`trait`, `enum`, `union`, `match`, `guard`) (§6–§7)
- [x] Detección automática de hardware por arquitectura y acelerador (§8)
- [x] Dispatch dinámico con tabla congelada, coste y fallback (§9)
- [x] Gestión de memoria heterogénea y zero-copy (§10)
- [x] Modelo de ejecución asíncrono con grafos de comandos (§11)
- [x] Modelo de plugins con ABI C y `dlopen` (§12)
- [x] Decoradores, metaprogramación, patrones nativos y tooling Mojo/MAX (§7.5–§7.8)
- [x] Guías multi-arquitectura (x86, ARM, RISC-V, LoongArch) y multi-SO (Linux, Apple) (§8.5–§8.6)
- [x] Interfaz uniforme y guías de aceleración GPU, NPU, FPGA, DSP y vectorial (§12.5–§12.8)
- [x] Requisitos de compatibilidad, rendimiento, portabilidad y mantenibilidad (§13)
- [x] Casos de uso, criterios de rendimiento y plan por fases (§14–§16)
- [x] Funcionalidades innovadoras con Mojo 1.3 y MAX 26.8 (KSC, closures, type-state, GPU portable) (§7.9)
- [x] Corrección sintáctica Mojo 1.3 (`def`, `@inline`, `Pointer`, `Array`, closures, `@export abi(.c)`, `llvm_intrinsic`, herramientas CLI)
- [x] Decisiones de diseño justificadas y referencias con enlaces (§18–§19)
- [x] Estructura de carpetas del repositorio propuesta (Anexo D)

---

### Anexo D — Estructura de carpetas del repositorio

El Anexo A describe el **paquete lógico** `tux_framework/`. En el repositorio ese paquete se materializa bajo `src/tux_framework/`. La estructura completa propuesta normaliza las carpetas ya existentes (`docs/`, `src/`, `tests/`, `tools/`) y añade las áreas necesarias para plugins, ejemplos, scripts y SDK.

```text
tux-framework/
├── .trae/                          # Skills, reglas y MCP del proyecto
│   ├── rules/
│   ├── skills/
│   └── mcp/
├── .vscode/
├── docs/
│   ├── ESPECIFICACION-*.md         # Especificación técnica (este documento)
│   ├── MODULARIZACION-tux-framework.md    # Separación modular, interfaces y builds
│   ├── diagrams/                   # Diagramas Mermaid fuente (.mmd)
│   │   ├── layers.mmd
│   │   ├── components.mmd
│   │   ├── dispatch.mmd
│   │   ├── lifecycle.mmd
│   │   └── e2e.mmd
│   └── guides/
│       ├── multiarch.md
│       ├── accelerators.md
│       └── plugins.md
├── src/
│   ├── tux_framework_common/              # Núcleo compartido sin runtime (-I src/tux_framework_common)
│   │   ├── BUILD.toml              # Manifiesto: packages, deps e interfaces públicas
│   │   ├── contracts/              # errors, domain, capabilities, tensor, config,
│   │   │                           # placement, logging, gpu_iface (GpuProvider)
│   │   ├── memory/                 # buffer, arena
│   │   └── integrity/              # fec/{gf256,reed_solomon} (CRC en tux_framework/crc)
│   ├── tux_framework_gpu/                 # Componente MAX/inferencia (-I src/tux_framework_gpu)
│   │   ├── BUILD.toml
│   │   ├── runtime/                # state (GpuState), session (GpuSession), calibrate
│   │   ├── kernels/                # generic + arch/{nvidia,amd,apple}
│   │   ├── operators/              # general, plan, buffer (DeviceTensor)
│   │   ├── inference/              # engine (MaxModel, load_model, infer)
│   │   └── facade/                 # API pública del componente
│   └── tux_framework/                     # HAL Mojo nativo (-I src, detalle en Anexo A)
│       ├── BUILD.toml
│       ├── __init__.mojo
│       ├── api/hal.mojo
│       ├── core/                   # runtime, telemetry
│       ├── sys/                    # cpuid, devicetree, fs, hwcaps, topology, power, datapath
│       ├── memory/                 # pool, zerocopy
│       ├── exec/                   # stream, event, task, graph, queue, reactor, executor, coro_ops
│       ├── dispatch/               # table, cost, specialization, fusion, registry
│       ├── plugin/                 # driver_abi, hooks, loader
│       ├── backend/                # cpu_simd, plugin_bridge
│       ├── gpu/                    # hw, init, kernels, driver (ruta nativa Mojo)
│       ├── crc/                    # params, engine, software, hw, clmul, catalog
│       ├── crypto/                 # params, aes_soft, aes_hw, ghash, sha, drbg, engine
│       ├── ipc/                    # shm_channel, uds_client, uds_server, shm_page, corert
│       ├── wire/                   # pdu_codec
│       └── rt/                     # fastclock, sched, policy
├── plugins/
│   ├── example/                    # Plantilla de plugin conforme
│   │   ├── targets.mojo
│   │   ├── hooks.mojo
│   │   ├── plugin.toml             # Manifiesto: versión ABI, capacidades, WCET
│   │   ├── csrc/
│   │   │   └── driver_shim.c       # Implementación C de tux-frameworkDriverVTable
│   │   └── CMakeLists.txt
│   ├── opencl/
│   ├── cuda/
│   ├── rocm/
│   ├── metal/
│   ├── vaapi/
│   ├── rkmpp/
│   ├── cann/
│   └── xrt/
├── tests/
│   ├── kat/                        # Known Answer Tests por operación
│   │   ├── test_crc_kat.mojo
│   │   ├── test_crypto_kat.mojo
│   │   └── test_dispatch_kat.mojo
│   ├── unit/                       # Pruebas unitarias por módulo
│   │   ├── test_capabilities.mojo
│   │   ├── test_domain.mojo
│   │   ├── test_memory.mojo
│   │   ├── test_dispatch_table.mojo
│   │   └── test_async.mojo
│   ├── integration/                # Integración entre capas y fachada
│   │   ├── test_fallback.mojo
│   │   ├── test_cache_and_infer.mojo
│   │   └── test_cross_backend.mojo
│   ├── benchmark/                  # Benchmarks y comparativas
│   │   ├── bench_dispatch.mojo
│   │   ├── bench_simd.mojo
│   │   └── bench_offload.mojo
│   ├── constant_time/              # Validación p99 - p50 < 1 %
│   │   └── test_constant_time.mojo
│   ├── conformance/                # Suite de conformidad de plugins
│   │   ├── test_plugin_conformance.mojo
│   │   └── crates/
│   ├── arch/                       # Detección por arquitectura y SO
│   │   ├── test_x86.mojo
│   │   ├── test_arm.mojo
│   │   ├── test_riscv.mojo
│   │   └── test_apple.mojo
│   ├── performance/                # Sobrecarga de la modularización
│   │   └── test_modular_overhead.mojo
│   ├── modes/                      # Los tres modos de uso
│   │   ├── test_mojo_only.mojo
│   │   ├── test_max_only.mojo
│   │   └── test_combined.mojo
│   └── fixtures/                   # Datos y artefactos de prueba
├── tools/
│   ├── wcet/                       # Validación de WCET por presupuesto
│   │   ├── wcet_check.py
│   │   └── wcet_validator.py
│   ├── crcgen/                     # Generación de catálogo CRC
│   │   ├── generate_catalog.py
│   │   └── templates/
│   │       └── crc_template.c
│   ├── bench/                      # Matriz de benchmarks y reporte
│   │   └── run_matrix.py
│   └── ci/                         # Compuertas de calidad
│       ├── check_traceability.py
│       ├── check_no_malloc.py
│       └── check_abi_versions.py
├── examples/                       # Ejemplos ejecutables con la API pública
│   ├── map_cpu.mojo
│   ├── map_gpu_max.mojo
│   ├── crc_pipeline.mojo
│   ├── infer_model.mojo
│   └── plugin_custom.mojo
├── scripts/                        # Automatización de build, test y empaquetado
│   ├── build-release.sh
│   ├── run-tests.sh
│   ├── run-modes.sh
│   └── package-sdk.sh
├── build/                          # Artefactos de compilación (no versionado)
├── sdk/                            # SDK distribuible (solo artefactos)
│   ├── lib/
│   ├── include/tux_framework/             # Cabeceras C de la ABI de plugins
│   ├── share/cmake/
│   ├── package.json
│   └── README.md
├── dist/                           # Paquetes generados (no versionado)
├── .gitignore
├── LICENSE
├── README.md
└── pixi.toml                       # Toolchain, tareas y dependencias
```

#### D.1. Responsabilidad y regla de cada carpeta

| Carpeta | Propósito | Regla de ubicación y verificación |
|---|---|---|
| `src/tux_framework_common/` | Núcleo compartido sin runtime | `contracts/`, `memory/`, `integrity/`; prohibido importar `max.*` o `tux-framework` |
| `src/tux_framework_gpu/` | Componente MAX/inferencia | `runtime/`, `kernels/`, `operators/`, `inference/`, `facade/`; prohibido importar `tux-framework` |
| `src/tux_framework/` | HAL Mojo nativo | Todo `.mojo` nuevo va bajo `src/tux_framework/<capa>/`; `__init__.mojo` solo re-exporta; prohibido importar `max.*` |
| `plugins/` | Backends externos autocontenidos | Un directorio por acelerador con `targets`, `hooks`, manifiesto y `csrc/`; prohibido modificar el núcleo para añadir hardware |
| `tests/` | Pruebas por tipo | Cada suite se ejecuta con `mojo run` y `TestSuite`; los KAT son obligatorios para cada operación |
| `tools/` | Generación y validación | Scripts de desarrollo/CI; no forman parte del runtime del framework |
| `docs/` | Especificación, guías y diagramas | Diagramas fuente en `docs/diagrams/*.mmd`; CI valida que las rutas citadas existan |
| `examples/` | Ejemplos ejecutables | Usan solo la API pública (`tux_framework.api`) |
| `scripts/` | Automatización | Build, tests y empaquetado; sin lógica del framework |
| `sdk/` | Distribución externa | Solo binarios compilados, cabeceras C, CMake, `package.json` y `README.md`; sin fuentes ni tests |
| `build/`, `dist/` | Salidas de compilación | No versionados; se recrean desde `scripts/` |
| `.trae/` | Soporte del asistente | Reglas, skills y configuración MCP; no afecta al artefacto |

#### D.2. Reglas de organización

1. **Nuevo módulo Mojo:** `src/tux_framework/<capa>/<nombre>.mojo` (HAL nativo), `src/tux_framework_common/<paquete>/<nombre>.mojo` (sin runtime) o `src/tux_framework_gpu/<paquete>/<nombre>.mojo` (requiere MAX), con `snake_case`; si no encaja en una capa existente, se crea una capa nueva descriptiva.
2. **Nuevo plugin:** `plugins/<nombre>/` con `targets.mojo`, `hooks.mojo`, manifiesto `plugin.toml` y `csrc/` si requiere driver C.
3. **Nuevo test:** `tests/<tipo>/test_<módulo>.mojo`; los datos de entrada van en `tests/fixtures/`.
4. **Nuevo ejemplo:** `examples/<caso>.mojo`; debe compilar con la API pública y sin configuración manual.
5. **Importaciones:** relativas a la raíz de inclusión de cada componente (`from tux-framework...`, `from contracts...`, `from memory...`, `from integrity...`, `from facade...`); nunca rutas absolutas de máquina.
6. **Dependencias:** declaradas en `pixi.toml` y en el `BUILD.toml` de cada componente; sin dependencias Python en el runtime del framework.
7. **SDK:** generado por `scripts/package-sdk.sh` tras una build exitosa; CI rechaza cualquier fuente bajo `sdk/`.
8. **Diagramas:** cada diagrama del informe tiene su `.mmd` fuente en `docs/diagrams/` para evitar divergencia.
9. **Legado:** las pruebas o prototipos heredados pueden coexistir bajo `tests/` y `src/` mientras no contradigan los contratos; se retiran al completar la fase correspondiente.

#### D.3. Correlación entre el paquete lógico y el repositorio

| Anexo A (paquete lógico) | Ruta en el repositorio | Responsable |
|---|---|---|
| `contracts/`, `memory/`, `integrity/` | `src/tux_framework_common/` | Núcleo compartido: dominio, capacidades, tensor, errores, memoria y CRC/GF/RS |
| `runtime/`, `kernels/`, `operators/`, `inference/`, `facade/` | `src/tux_framework_gpu/` | Componente MAX: sesión GPU, kernels, operadores, inferencia AOT y fachada |
| `tux_framework/core/` | `src/tux_framework/core/` | Runtime y telemetría del HAL nativo |
| `tux_framework/sys/` | `src/tux_framework/sys/` | Sondas de plataforma |
| `tux_framework/memory/` | `src/tux_framework/memory/` | Pool y zero-copy |
| `tux_framework/exec/` | `src/tux_framework/exec/` | Ejecución asíncrona |
| `tux_framework/dispatch/` | `src/tux_framework/dispatch/` | KSC, tabla congelada y fusión |
| `tux_framework/plugin/` | `src/tux_framework/plugin/` + `plugins/` | ABI y plugins |
| `tux_framework/backend/` | `src/tux_framework/backend/` | Adaptadores CPU y plugins |
| `tux_framework/gpu/` | `src/tux_framework/gpu/` | Ruta GPU nativa Mojo (detección, init, kernels, driver) |
| `tux_framework/crc/`, `tux_framework/crypto/` | `src/tux_framework/crc/`, `src/tux_framework/crypto/` | Catálogo CRC y criptografía |
| `tux_framework/ipc/`, `tux_framework/wire/`, `tux_framework/rt/` | `src/tux_framework/{ipc,wire,rt}/` | IPC SHM/UDS/broker TuxCoreRT genérico, codec wire y tiempo real (reloj, scheduling, política duro/blando y sesión de núcleo aislado) |
| `tux_framework/api/` | `src/tux_framework/api/` | Fachada pública Tier 0 |

---

> **Documento vivo.** Toda modificación del código afectado debe reflejarse aquí en el mismo cambio. Las rutas y artefactos citados se validan en CI según §13.4.
