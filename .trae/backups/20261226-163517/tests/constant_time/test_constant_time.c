/**
 * @file test_constant_time.c
 * @brief Pruebas de tiempo constante para CRC y criptografía.
 * @note Cumple con ISO/IEC 9899:2024 (C23).
 * @note Requisito: p99 - p50 < 1%
 */

#define _POSIX_C_SOURCE 199309L

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include "hal.h"
#include "src/crc/catalog.h"

#define ITERATIONS 10000
#define MAX_BUFFER_SIZE 256

/* Helper: sort array for percentile calculation */
static void sort_times(uint64_t *times, size_t n) {
    for (size_t i = 0; i < n - 1; i++) {
        for (size_t j = 0; j < n - 1 - i; j++) {
            if (times[j] > times[j + 1]) {
                uint64_t tmp = times[j];
                times[j] = times[j + 1];
                times[j + 1] = tmp;
            }
        }
    }
}

static int test_constant_time_crc32c(void) {
    uint8_t data[] = "123456789";
    size_t len = sizeof(data) - 1;

    printf("=== CRC-32C Tiempo Constante ===\n\n");

    uint64_t times[ITERATIONS];
    for (size_t i = 0; i < ITERATIONS; i++) {
        struct timespec start, end;
        uint32_t crc = 0;
        clock_gettime(CLOCK_MONOTONIC, &start);
        crc = hal_crc32c(crc, data, len);
        clock_gettime(CLOCK_MONOTONIC, &end);
        int64_t sec_diff = (int64_t)end.tv_sec - (int64_t)start.tv_sec;
        int64_t nsec_diff = (int64_t)end.tv_nsec - (int64_t)start.tv_nsec;
        times[i] = (uint64_t)(sec_diff * 1000000000LL + nsec_diff);
    }

    sort_times(times, ITERATIONS);

    size_t p50_idx = (size_t)(ITERATIONS * 0.50);
    size_t p99_idx = (size_t)(ITERATIONS * 0.99);
    if (p50_idx >= ITERATIONS) p50_idx = ITERATIONS - 1;
    if (p99_idx >= ITERATIONS) p99_idx = ITERATIONS - 1;

    uint64_t p50 = times[p50_idx];
    uint64_t p99 = times[p99_idx];

    double variance = (double)(int64_t)(p99 - p50) / (double)(int64_t)p50 * 100.0;
    printf("CRC-32C: p50=%llu ns, p99=%llu ns, variance=%.4f%%\n",
           (unsigned long long)p50, (unsigned long long)p99, variance);

    if (variance < 1.0) {
        printf("Tiempo constante CRC-32C: PASADO\n\n");
        return 0;
    } else {
        printf("Tiempo constante CRC-32C: FALLADO (variance >= 1%%)\n\n");
        return 1;
    }
}

static int test_constant_time_crc64(void) {
    const hal_crc_params_t *params = hal_get_crc_params("CRC-64/ECMA-182");
    if (!params) {
        printf("FALLO: No se encontraron parametros para CRC-64/ECMA-182\n");
        return 1;
    }

    uint8_t data[] = "123456789";
    size_t len = sizeof(data) - 1;

    printf("=== CRC-64/ECMA-182 Tiempo Constante ===\n\n");

    uint64_t times[ITERATIONS];
    for (size_t i = 0; i < ITERATIONS; i++) {
        struct timespec start, end;
        uint64_t crc = 0;
        clock_gettime(CLOCK_MONOTONIC, &start);
        crc = hal_crc_generic(params, crc, data, len);
        clock_gettime(CLOCK_MONOTONIC, &end);
        int64_t sec_diff = (int64_t)end.tv_sec - (int64_t)start.tv_sec;
        int64_t nsec_diff = (int64_t)end.tv_nsec - (int64_t)start.tv_nsec;
        times[i] = (uint64_t)(sec_diff * 1000000000LL + nsec_diff);
    }

    sort_times(times, ITERATIONS);

    size_t p50_idx = (size_t)(ITERATIONS * 0.50);
    size_t p99_idx = (size_t)(ITERATIONS * 0.99);
    if (p50_idx >= ITERATIONS) p50_idx = ITERATIONS - 1;
    if (p99_idx >= ITERATIONS) p99_idx = ITERATIONS - 1;

    uint64_t p50 = times[p50_idx];
    uint64_t p99 = times[p99_idx];

    double variance = (double)(int64_t)(p99 - p50) / (double)(int64_t)p50 * 100.0;
    printf("CRC-64/ECMA-182: p50=%llu ns, p99=%llu ns, variance=%.4f%%\n",
           (unsigned long long)p50, (unsigned long long)p99, variance);

    if (variance < 1.0) {
        printf("Tiempo constante CRC-64/ECMA-182: PASADO\n\n");
        return 0;
    } else {
        printf("Tiempo constante CRC-64/ECMA-182: FALLADO (variance >= 1%%)\n\n");
        return 1;
    }
}

int main(void) {
    int failed = 0;

    printf("=== Pruebas de Tiempo Constante ===\n");
    printf("Iteraciones: %d\n\n", ITERATIONS);

    if (hal_init() != 0) {
        printf("FALLO: hal_init() falló\n");
        return 1;
    }
    printf("HAL inicializado correctamente\n\n");

    failed |= test_constant_time_crc32c();
    failed |= test_constant_time_crc64();

    printf("=== Resultados ===\n");
    if (failed == 0) {
        printf("Todas las pruebas de tiempo constante pasadas.\n");
        return 0;
    }
    printf("%d pruebas fallidas.\n", failed);
    return 1;
}
