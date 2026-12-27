# Contribuyendo a tux-framework

> **Nota importante**: tux-framework se publica bajo la **[PolyForm Noncommercial License 1.0.0](https://polyformproject.org/licenses/noncommercial/1.0.0)**.  
> - **Uso no comercial**: Libre bajo la licencia actual  
> - **Uso comercial**: **Requisito obligatorio: contribución financiera al proyecto** (código, documentación, tests, bugs, o soporte financiero - **acuerdo bilateral, sin mínimo mensual**)

---

## Cómo contribuir

### 1. Reportar issues
- Usa la plantilla de [Bug Report](#bug-report) o [Feature Request](#feature-request)
- Incluye: versión de Mojo, arquitectura (x86_64/ARM64/RISC-V/LoongArch64), OS (Linux/macOS)
- Para issues de seguridad, contacta a `security@tux-framework.dev` directamente

### 2. Fork y Pull Requests
```bash
git fork tux-framework
git clone https://github.com/tu-usuario/tux-framework.git
cd tux-framework
git checkout -b feature/nueva-funcionalidad
```

### 3. Código y estilo
- **Mojo 1.3.0**: Usa `enum`, `union`, `@fieldwise_init`, `comptime`, `guard`, `where`, `not Trait`
- **Zero allocations**: En rutas críticas, usa `Array[T, N]`, `ArenaAllocator`, `BufferPool`
- **Sin `__async`/`__await`**: Solo en `exec/coro_ops.mojo` (frontera de migración)
- **Errores tipados**: `HalError`/`HalErrorKind`, `DbError`/`DbErrorKind` — nunca `abort`
- **Formato**: `mojo fmt` (built-in)

### 4. Tests y benchmarks
- **Unit tests**: `tests/unit/test_<módulo>.mojo`
- **KAT (Known Answer Tests)**: `tests/kat/` para crypto/CRC
- **Integration**: `tests/integration/`
- **Stress/Constant-time**: `tests/stress/`, `tests/constant_time/`
- **Architecture**: `tests/arch/` para cross-compile verification
- **Benchmarks**: `tests/benchmark/bench_*.mojo`

### 5. Compilación y CI
```bash
# Verificación rápida
pixi run check           # 4 compuertas CI
pixi run test            # 67 suites (excluye live DB)
pixi run test-modes      # 3 modos de consumo

# Cross-compile verificación
pixi run mojo build --emit llvm --target-triple aarch64-unknown-linux-gnu
pixi run mojo build --emit llvm --target-triple aarch64-apple-macos14
pixi run mojo build --emit llvm --target-triple riscv64-unknown-linux-gnu
pixi run mojo build --emit llvm --target-triple loongarch64-unknown-linux-gnu
```

### 6. Documentación
- Actualiza `docs/` y `.trae/rules/arquitectura-tuxhal.md` en el mismo cambio
- Ejecuta `pixi run doc-gate` para validar
- Mantén `__init__.mojo` y `BUILD.toml` actualizados

### 7. Criterios de aceptación
- ✅ 4/4 compuertas CI en verde
- ✅ 3/3 modos de consumo validados (Mojo-only, MAX-only, combinado)
- ✅ 210 rutas verificadas en `check_traceability.py`
- ✅ `check_no_malloc` en verde (sin asignación dinámica en rutas críticas)
- ✅ ABI coherente entre núcleo, SDK y plugins
- ✅ Frontera de corrutinas preparada para Structured Async

---

## Modelo de licencia

### Uso no comercial (gratuito)
- Proyectos personales, académicos, open source
- No generar ingresos directos o indirectos
- Licencia: [PolyForm Noncommercial 1.0.0](LICENSE)

### Uso comercial (requiere contribución financiera obligatoria)
**Para usar tux-framework en productos comerciales, la contribución financiera es obligatoria y debe completarse antes de usarlo en producción.**

**Tipos de contribuciones aceptadas (solo una es suficiente):**
| Tipo | Criterio |
|------|----------|
| **Código** | Pull request aceptado (feature, bugfix, optimización) |
| **Documentación** | Docs mejoradas, guías, ejemplos, tutoriales |
| **Tests** | Tests unitarios, integración, stress, constant-time |
| **Fuzz/Security** | Fuzzing, auditorías, reporte de vulnerabilidades |
| **Soporte financiero** | **OBLIGATORIO** - Sponsorship via GitHub Sponsors o directo (**acuerdo bilateral, sin mínimo mensual**) |
| **Infraestructura** | CI runners, hardware para cross-compile, hosting |

**Proceso:**
1. Fork el repositorio
2. Contribuye (PR, issue, **o sponsorship financiero**)
3. Espera confirmación de mantenedor
4. Usa en producción bajo la misma licencia

> **Importante**: La **contribución financiera es el único requisito que garantiza automáticamente la licencia comercial** (acuerdo bilateral, sin mínimo mensual). Las contribuciones de código/docs/tests deben ser revisadas y aprobadas por el mantenedor antes de que se conceda la licencia comercial.

### Verificación
El mantenedor verificará que la contribución sea **sustancial y valiosa** para el proyecto antes de otorgar la licencia comercial.

---

## Código de conducta

Tux-framework sigue el [Código de Conducta de Contribuidores](https://www.contributor-covenant.org/version/2/1/code_of_conduct/).

---

## Preguntas frecuentes

**Q: ¿Puedo usar tux-framework en mi startup sin contribuir?**  
A: No. Uso comercial requiere contribución previa. Considera el uso no comercial para prototipos/POC.

**Q: ¿Qué cuenta como "contribución sustancial"?**  
A: Un PR que añada funcionalidad, corrija bugs críticos, o mejore rendimiento/seguridad. La cantidad no es tan importante como el valor al proyecto.

**Q: ¿Puedo pagar por una licencia comercial?**  
A: No vendemos licencias. Solo aceptamos contribuciones que mejoren el proyecto (código, docs, tests, infraestructura).

**Q: ¿Necesito firmar un CLA?**  
A: No. Contribuir al repositorio implica aceptación de la licencia PolyForm Noncommercial.

---

## Contacto

- **Mantenedores**: `@mojolang` en GitHub
- **Seguridad**: `security@tux-framework.dev`
- **Discusión**: GitHub Discussions
- **Issues**: GitHub Issues