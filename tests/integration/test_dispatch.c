/**
 * @file test_dispatch.c
 * @brief Test de dispatch del framework
 * @copyright ISO/IEC 9899:2024 (C23)
 */

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "hal.h"

int main(void) {
    printf("=== Dispatch Integration Tests ===\n");

    if (hal_init() != 0) {
        printf("FALLO: hal_init() falló\n");
        return 1;
    }

    const hal_backend_t *backend = hal_get_active_backend();
    if (!backend) {
        printf("FALLO: No se obtuvo backend\n");
        return 1;
    }

    printf("Backend activo: %s\n", backend->name);
    printf("Capacidades: 0x%08x\n", backend->caps);

    if (backend->wcet_ns) {
        printf("WCET (100 bytes): %zu ciclos\n", backend->wcet_ns(100));
    }

    if (backend->selftest) {
        if (backend->selftest() != 0) {
            printf("FALLO: Selftest del backend\n");
            return 1;
        }
        printf("Selftest: PASADO\n");
    }

    printf("\nDispatch integration tests passed.\n");
    return 0;
}