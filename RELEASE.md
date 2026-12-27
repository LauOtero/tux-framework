# Guía de Releases

## Versionado

tux-framework sigue [Semantic Versioning 2.0.0](https://semver.org/):

- **MAJOR** (X.0.0): Cambios rotundos en ABI/API
- **MINOR** (0.Y.0): Nuevas funcionalidades compatibles
- **PATCH** (0.0.Z): Fixes de bugs, parches de seguridad

## Versiones actuales

- **v0.1.0** (current): Mojo 1.3.0, MAX 26.8.0
- **v0.0.0** (inicial): Mojo 1.2.x, MAX 26.7.x

## Proceso de release

### 1. Preparación

```bash
# Actualizar versión en:
# - pixi.toml
# - BUILD.toml de cada componente
# - docs/ESPECIFICACION-FRAMEWORK-TUX-HETEROGENEO.md
# - CHANGELOG.md

# Verificar compilación
pixi run check
pixi run test
pixi run test-modes
pixi run doc-gate
pixi run build
pixi run sdk
```

### 2. Cross-compile verification

```bash
# Verificar todas las arquitecturas soportadas
pixi run mojo build --emit llvm --target-triple x86_64-unknown-linux-gnu
pixi run mojo build --emit llvm --target-triple aarch64-unknown-linux-gnu
pixi run mojo build --emit llvm --target-triple aarch64-apple-macos14
pixi run mojo build --emit llvm --target-triple riscv64-unknown-linux-gnu
pixi run mojo build --emit llvm --target-triple loongarch64-unknown-linux-gnu
```

### 3. Tag y push

```bash
git tag v0.1.0
git push origin v0.1.0
```

### 4. GitHub Release

1. Crear release en GitHub
2. Adjuntar artifacts:
   - `sdk/`
   - `examples/`
   - `tux-framework-*.tar.gz`
3. Incluir changelog en la descripción

### 5. Notificaciones

- [ ] Update `docs/ESPECIFICACION-FRAMEWORK-TUX-HETEROGENEO.md` versión
- [ ] Update `docs/MANUAL-*` si aplica
- [ ] Notify users via GitHub Discussions
- [ ] Update `/docs/guides/` si hay cambios breaking

## Checklist de release

| ✅ | Tarea |
|----|-------|
| [ ] | `pixi run check` - 4/4 compuertas |
| [ ] | `pixi run test` - 67 suites |
| [ ] | `pixi run test-modes` - 3 modos |
| [ ] | `pixi run test-constant-time` - jitter < 1% |
| [ ] | `pixi run test-arch` - todas las arquitecturas |
| [ ] | `pixi run doc-gate` - 12 documentos |
| [ ] | `pixi run build` - SDK + ejemplos |
| [ ] | `pixi run sdk` - empaquetado |
| [ ] | Cross-compile: x86_64, ARM64 Linux/macOS, RISC-V, LoongArch64 |
| [ ] | ABI version: 1 (incrementar si cambia) |
| [ ] | Traceability: 210 rutas verificadas |
| [ ] | No allocations in hot paths |
|- [ ] | PolyForm Noncommercial License 1.0.0 (uso comercial requiere acuerdo financiero) |

## Historico de releases

### v0.1.0 (2026-12-27)

- Mojo 1.3.0, MAX 26.8.0
- DBBridge completo con PostgreSQL/MariaDB/SQLite
- T-203: Escáner SQL SIMD + fuzz 50,000 casos
- T-208: Caché de sentencias en PG/MariaDB
- T-209/T-210: RowView zero-copy, binario PostgreSQL, COPY streaming
- T-401 a T-503: Fases completadas (estrés, multiarquitectura, docs, cutover)
- **Licencia comercial: contribución financiera obligatoria (acuerdo bilateral, sin mínimo mensual)**
- 425 archivos .mojo (99,954 líneas)
- 67 suites de tests
- 4 compuertas CI
- 3 modos de consumo
- 5 arquitecturas soportadas

---

*Este documento se actualiza en cada release mayor.*