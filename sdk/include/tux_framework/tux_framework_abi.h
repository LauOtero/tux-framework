/*
 * ABI C estable de plugins tux-framework (ISO C23).
 *
 * Los drivers externos exponen una función que devuelve una vtable inmutable
 * compatible con la versión tux_framework_ABI_VERSION. El núcleo nunca asume
 * asignación dinámica ni bloqueos en las rutas críticas.
 */

#ifndef tux_framework_ABI_H
#define tux_framework_ABI_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#define tux_framework_ABI_VERSION 1u

typedef struct tux_frameworkDriver tux_frameworkDriver;

typedef struct tux_frameworkDriverVTable {
    const char *name;
    uint32_t device_count;
    int (*probe)(tux_frameworkDriver **out);
    int (*context_create)(tux_frameworkDriver *d, uint32_t dev, void **ctx);
    int (*queue_create)(void *ctx, bool async, void **q);
    int (*mem_alloc)(void *ctx, size_t bytes, void **ptr);
    int (*mem_free)(void *ctx, void *ptr);
    int (*mem_copy)(void *q, void *dst, const void *src, size_t bytes);
    int (*kernel_launch)(void *q, const void *func, void **args, uint32_t nargs);
    int (*event_create)(void *q, void **ev);
    int (*event_sync)(void *ev);
    int (*event_query)(void *ev, bool *ready);
    void (*destroy)(tux_frameworkDriver *d);
} tux_frameworkDriverVTable;

typedef const tux_frameworkDriverVTable *(*tux_frameworkVTableGetter)(void);

#endif /* tux_framework_ABI_H */
