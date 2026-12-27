# Pull Request Template

## Resumen

Describe brevemente lo que hace este PR y por qué es necesario.

## Tipo de cambio

Marcar con `x` lo que corresponda:

- [ ] Bug fix (cambio que corrige un problema existente)
- [ ] Nueva feature (cambio que añade funcionalidad)
- [ ] Breaking change (cambio que rompe compatibilidad)
- [ ] Refactorización (cambio que no añade ni corrige, solo mejora estructura)
- [ ] Documentación
- [ ] Tests
- [ ] Rendimiento / Optimización
- [ ] Seguridad
- [ ] CI / Infrastructure

## Checklist

Marcar con `x` cuando se complete:

- [ ] Código sigue las convenciones de Mojo 1.3.0 (comptime, enum, union, guard, where, not Trait)
- [ ] Sin `__async`/`__await`/`Coroutine` en código (solo en `exec/coro_ops.mojo`)
- [ ] Errores tipados: `HalError`/`HalErrorKind`, `DbError`/`DbErrorKind` — nunca `abort`
- [ ] Zero allocations en rutas críticas (Array[T,N], ArenaAllocator, BufferPool)
- [ ] Alineación 64 B (128 B Apple Silicon) en descriptores y buffers
- [ ] `mojo fmt` aplicado
- [ ] Tests unitarios agregados/actualizados en `tests/unit/`
- [ ] Tests KAT agregados/actualizados en `tests/kat/` (si aplica crypto/CRC)
- [ ] Tests de integración agregados/actualizados en `tests/integration/`
- [ ] Tests de estrés/constant-time agregados/actualizados (si aplica)
- [ ] Benchmarks agregados/actualizados en `tests/benchmark/`
- [ ] Cross-compile verificado: `--target-triple` para x86_64, ARM64, RISC-V, LoongArch64
- [ ] `pixi run check` pasa (4 compuertas CI)
- [ ] `pixi run test-modes` pasa (3 modos: Mojo-only, MAX-only, combinado)
- [ ] `pixi run doc-gate` pasa
- [ ] `check_traceability.py` incluye nuevas rutas (si aplica)
- [ ] Documentación actualizada en `docs/` y `.trae/rules/arquitectura-tuxhal.md`
- [ ] `BUILD.toml` y `__init__.mojo` actualizados
- [ ] ABI coherente entre núcleo, SDK y plugins
- [ ] PolyForm Noncommercial License 1.0.0 respetada

## Tests ejecutados

Listar qué tests se ejecutaron y resultados:

```bash
pixi run check
pixi run test
pixi run test-modes
pixi run test-constant-time
pixi run test-arch
pixi run bench
```

## Impacto

- [ ] Cambio en ABI / versión de plugin
- [ ] Cambio en API pública
- [ ] Cambio en contrato `tux_framework_common`
- [ ] Cambio en HAL `tux_framework`
- [ ] Cambio en GPU/MAX `tux_framework_gpu`
- [ ] Cambio en DBBridge `tux_framework_db`
- [ ] Ninguno de los anteriores

## Comentarios adicionales

Cualquier información adicional para los revisores.

---

*Este PR debe cumplir con el [CONTRIBUTING.md](CONTRIBUTING.md) y la [Política de Licencia PolyForm Noncommercial 1.0.0](LICENSE).*