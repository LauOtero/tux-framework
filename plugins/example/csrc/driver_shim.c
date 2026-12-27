/*
 * ABI C del plugin de ejemplo tux-framework (ISO C23, sin asignación dinámica).
 *
 * Implementa un acelerador síncrono de ejemplo respaldado por una arena fija
 * estática: `probe` registra un dispositivo lógico, `mem_alloc` reparte
 * bloques alineados a 64 B sin malloc y `kernel_launch` reenvía la llamada al
 * callback del host. Los errores se devuelven como códigos `int` negativos.
 */

#include "tux_framework/tux_framework_abi.h"

#define EXAMPLE_DEVICE_COUNT 1u
#define EXAMPLE_ARENA_BYTES (64u * 1024u)
#define EXAMPLE_ALIGN 64u

typedef int (*ExampleKernelFn)(void **args, uint32_t nargs);

/* Estado del dispositivo de ejemplo (estático: la vtable es inmutable). */
struct tux_frameworkDriver {
    uint32_t device_count;
    size_t arena_offset;
    uint32_t launches;
};

alignas(64) static uint8_t example_arena[EXAMPLE_ARENA_BYTES];
static struct tux_frameworkDriver example_driver = {0u, 0u, 0u};

static int example_probe(tux_frameworkDriver **out) {
    if (out == NULL) {
        return -1;
    }
    example_driver.device_count = EXAMPLE_DEVICE_COUNT;
    example_driver.arena_offset = 0u;
    example_driver.launches = 0u;
    *out = &example_driver;
    return 0;
}

static int example_context_create(tux_frameworkDriver *d, uint32_t dev, void **ctx) {
    if (d != &example_driver || dev >= EXAMPLE_DEVICE_COUNT || ctx == NULL) {
        return -1;
    }
    *ctx = (void *)&example_driver;
    return 0;
}

static int example_queue_create(void *ctx, bool async, void **q) {
    (void)async; /* la cola de ejemplo es síncrona */
    if (ctx == NULL || q == NULL) {
        return -1;
    }
    *q = ctx;
    return 0;
}

static int example_mem_alloc(void *ctx, size_t bytes, void **ptr) {
    if (ctx == NULL || ptr == NULL || bytes == 0u) {
        return -1;
    }
    size_t aligned = (example_driver.arena_offset + (EXAMPLE_ALIGN - 1u)) &
                     ~(size_t)(EXAMPLE_ALIGN - 1u);
    if (bytes > EXAMPLE_ARENA_BYTES || aligned > EXAMPLE_ARENA_BYTES) {
        return -2;
    }
    if (bytes > EXAMPLE_ARENA_BYTES - aligned) {
        return -2;
    }
    example_driver.arena_offset = aligned + bytes;
    *ptr = (void *)(example_arena + aligned);
    return 0;
}

static int example_mem_free(void *ctx, void *ptr) {
    (void)ptr; /* la arena se recupera colectivamente en destroy() */
    if (ctx == NULL) {
        return -1;
    }
    return 0;
}

static int example_mem_copy(void *q, void *dst, const void *src, size_t bytes) {
    if (q == NULL) {
        return -1;
    }
    if (bytes == 0u) {
        return 0;
    }
    if (dst == NULL || src == NULL) {
        return -1;
    }
    unsigned char *d = (unsigned char *)dst;
    const unsigned char *s = (const unsigned char *)src;
    for (size_t i = 0u; i < bytes; ++i) {
        d[i] = s[i];
    }
    return 0;
}

static int example_kernel_launch(void *q, const void *func, void **args,
                                 uint32_t nargs) {
    if (q == NULL || func == NULL) {
        return -1;
    }
    union {
        const void *obj;
        ExampleKernelFn fn;
    } cast = {.obj = func};
    if (cast.fn == NULL) {
        return -1;
    }
    int rc = cast.fn(args, nargs);
    if (rc == 0) {
        example_driver.launches++;
    }
    return rc;
}

static int example_event_create(void *q, void **ev) {
    if (q == NULL || ev == NULL) {
        return -1;
    }
    *ev = q;
    return 0;
}

static int example_event_sync(void *ev) {
    if (ev == NULL) {
        return -1;
    }
    return 0;
}

static int example_event_query(void *ev, bool *ready) {
    if (ev == NULL || ready == NULL) {
        return -1;
    }
    *ready = true;
    return 0;
}

static void example_destroy(tux_frameworkDriver *d) {
    if (d != &example_driver) {
        return;
    }
    d->device_count = 0u;
    d->arena_offset = 0u;
    d->launches = 0u;
}

static const tux_frameworkDriverVTable EXAMPLE_VTABLE = {
    .name = "example-accelerator",
    .device_count = EXAMPLE_DEVICE_COUNT,
    .probe = example_probe,
    .context_create = example_context_create,
    .queue_create = example_queue_create,
    .mem_alloc = example_mem_alloc,
    .mem_free = example_mem_free,
    .mem_copy = example_mem_copy,
    .kernel_launch = example_kernel_launch,
    .event_create = example_event_create,
    .event_sync = example_event_sync,
    .event_query = example_event_query,
    .destroy = example_destroy,
};

const tux_frameworkDriverVTable *tux_framework_example_vtable(void) {
    return &EXAMPLE_VTABLE;
}
