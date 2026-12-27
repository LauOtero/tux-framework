---
name: Security Issue
about: Reportar una vulnerabilidad de seguridad
title: '[SECURITY] <descripción breve>'
labels: security, triage
assignees: ''
---

## Descripción

Descripción clara y concisa de la vulnerabilidad de seguridad.

## Pasos para reproducir

1. Ir a '...'
2. Ejecutar '....'
3. Ver vulnerabilidad

## Impacto

- [ ] Ejecución de código remoto (RCE)
- [ ] Divulgación de información sensible
- [ ] Escalada de privilegios
- [ ] Denegación de servicio (DoS)
- [ ] Bypass de autenticación/autorización
- [ ] Corrupción de memoria / UB
- [ ] Otro: __________

## Gravedad estimada

- [ ] Crítica (RCE, exposición de datos sensibles)
- [ ] Alta (Escalada de privilegios, DoS)
- [ ] Media (Bypass de autenticación, información limitada)
- [ ] Baja (Información no sensible, problemas menores)

## Entorno

- **Mojo version**: `mojo --version`
- **MAX version**: `max --version`
- **OS**: `uname -srm`
- **Architecture**: `x86_64` / `ARM64` / `RISC-V 64` / `LoongArch64`

## Información adicional

Cualquier otra información relevante. **IMPORTANTE**: No incluir información sensible (claves, tokens, contraseñas) en este reporte.

---

*Al reportar este problema de seguridad, aceptas que tu contribución esté sujeta a la [PolyForm Noncommercial License 1.0.0](LICENSE).*

## Para reportar de forma confidencial

Enviar un correo a: **security@tux-framework.dev**