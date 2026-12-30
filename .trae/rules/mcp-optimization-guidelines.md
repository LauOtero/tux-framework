# Regla MCP: Guías de Optimización para Proyectos Nuevos

**Objetivo**: Establecer patrones coherentes de uso del servidor `codebase-memory-mcp` con índice `tux-framework-src` en cualquier proyecto nuevo que siga las convenciones de tux-framework.

---

## 1. Principio Fundamental

**Siempre consulta el MCP antes de leer archivos.** El índice `tux-framework-src` (4263 nodos, 15230 aristas) es la fuente autorizada para:
- Definiciones de símbolos
- Estructuras de grafo y dependencias
- Fragmentos de código relevantes
- Estados y cobertura del índice

Leer archivos completos sin consultar el MCP primero es un anti-patrón que desperdicia tokens y puede proporcionar información desactualizada.

---

## 2. Patrón de Consulta Óperativo (4 pasos)

Para cualquier consulta al código del framework, sigue esta secuencia:

```python
# Paso 1: Verificar estado del índice
index_status(project="tux-framework-src")

# Paso 2: Buscar el símbolo
search_code(project="tux-framework-src", pattern="<símbolo>")

# Paso 3: Entender conexiones (opcional)
get_graph_schema(project="tux-framework-src")

# Paso 4: Obtener código (si es necesario)
get_code_snippet(project="tux-framework-src", pattern="<fragmento>")
```

---

## 3. Atajos por Tipo de Tarea

| Tarea | Comando MCP | Ejemplo |
|------|-------------|---------|
| **Definir una clase o función** | `search_code(project="tux-framework-src", pattern="HalExecutor")` | Buscar clase de ejecución |
| **Entender un módulo** | `get_graph_schema(project="tux-framework-src")` | Ver estructura de tux_framework |
| **Ver un archivo específico** | `get_file_outline(project="tux-framework-src", path="src/tux_framework/sys/fswatcher.mojo")` | Layout del watcher de archivos |
| **Ver una función concreta** | `get_code_snippet(project="tux-framework-src", pattern="fun main")` | Sin leer todo el archivo |
| **Rastrear dependencias** | `trace_path(project="tux-framework-src", from="moduleA", to="moduleB")` | De sys a rt, por ejemplo |
| **Comparar estados** | `compare_graphs(project="tux-framework-src")` | Antes/después de refactorizar |

---

## 4. Módulos del Índice (5 categorías)

Siempre identifica en qué módulo estás interesado antes de consultar:

| Módulo | Enfoque | Patrones típicos |
|--------|---------|------------------|
| `tux_framework` | Componente nativo Mojo | HAL, CRC, crypto, IPC, RT, dispatch, backend, GPU nativo |
| `tux_framework_common` | Runtime-agnóstico | Contratos, memoria, integridad/FEC |
| `tux_framework_db` | Bases de datos | DBBridge, SQLite, PostgreSQL, MariaDB |
| `tux_framework_gpu` | MAX/GPU/inferencia | Runtime, kernels, operators, inference, facade |
| `tux_framework_machines` | Máquinas | Kinematics, compiler, loader, manager, types |

**Consejo**: Limita `search_code` a un solo módulo para reducir resultados y mejorar precisión.

---

## 5. Anti-patrones que Evitar

1. ❌ **Leer archivos completos sin consultar el MCP primero** — el índice tiene contexto global
2. ❌ **Buscar en todos los módulos simultáneamente** — resta precisión; usa `-M` o filtra después
3. ❌ **Ignorar `index_status`** — el índice puede estar desactualizado tras cambios recientes
4. ❌ **Usar patrones de expresión regular demasiado amplios** — sé específico (`HalExecutor` vs `executor`)
5. ❌ **Consultar MCP para sintaxis de Mojo básica** — usa la sección `Reglas de Código Mojo 1.3` en su lugar
6. �ignorar las guardas `comptime if CompilationTarget.is_*` — las rutas por SO/ISA se aíslan en el índice

---

## 6. Integración con Otras Reglas del Proyecto

### 6.1. Antes de Modificar Código
Siempre inicia con `search_code(project="tux-framework-src", pattern="...")` como paso 1 del "Protocolo Obligatorio Antes de Implementar" en el project.md.

### 6.2. Distribución de Componentes
Usa la "Guía de Consulta por Módulo" para identificar la capa correcta (`tux_framework_common`, `tux-framework`, `tux_framework_gpu`, etc.) antes de crear nuevo código.

### 6.3. Checks CI
Las referencias a `check_traceability.py` y `check_no_malloc.py` en el project.md validan lo que el MCP indexa. Si introduces nueva funcionalidad, asegúrate de que el MCP la tenga cubierta.

### 6.4. dudas de API
- Para `std.*` → consulta `modular-mcp` (documentación mojolang.org)
- Para código del framework → usa `codebase-memory-mcp` con índice `tux-framework-src`

---

## 7. Ejemplo de Workflow Completo

Para añadir una nueva funcionalidad (p. ej., un nuevo operador CRC):

```python
# 1. Verificar estado
index_status(project="tux-framework-src")

# 2. Buscar si existe CRC similar
search_code(project="tux-framework-src", pattern="CRC")

# 3. Revisar distribución de componentes
# → Si ya existe en tux_framework/crc, reutilízala (no duplicar)
# → Si falta, determinar la capa correcta según la tabla de distribución

# 4. Si es nuevo, obtener referencia
get_code_snippet(project="tux-framework-src", pattern="catalog.mojo")
```

---

## 8. Recursos Adicionales

- **Índice activo**: `codebase-memory-mcp` con proyecto `tux-framework-src`
- **Servidores MCP complementarios**:
  - `mojo-project`: toolchain, tests, build, ejecución local
  - `modular-mcp`: documentación `mojolang.org`/`std`
  - `mojo-shelf`: descubrimiento de tins (bibliotecas Mojo)
- **Archivos de referencia en project.md**:
  - "Guía de Consulta por Módulo" (sección posterior)
  - "Regla de Optimización del MCP y Flujos de Trabajo" (sección 98-130)
  - "Servidores MCP" (línea 223+)
- **Comandos Pixi para validación**:
  ```bash
  pixi run check          # Incluye check_traceability, check_abi_versions
  pixi run test           # 69 suites Mojo
  pixi run test-modes     # 3 modos de consumo
  ```

---

**Nota importante**: Esta regla está diseñada para ser autosuficiente. Cualquier proyecto nuevo que la adopte debe:
1. Tener el MCP `codebase-memory-mcp` configurado y indexado
2. Usar el índice `tux-framework-src` como autoridad para consultas al código del framework
3. Integrar los patrones aquí descritos con los protocolos del project.md correspondiente
4. Actualizar el índice tras cualquier alta/baja/movimiento de módulos (checklist §2 del project.md)
