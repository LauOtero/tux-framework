/**
 * @file test_crc_benchmark.c
 * @brief Benchmarks de rendimiento para implementaciones CRC.
 * @note Cumple con ISO/IEC 9899:2024 (C23). Sin asignación dinámica en runtime.
 */

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include "hal.h"
#include "crc/catalog.h"
#include "crc/crc_backends.h"

/* Tamaños de prueba: pequeño, medio, grande */
#define SMALL_LEN  64
#define MEDIUM_LEN 4096
#define LARGE_LEN  65536

#define N_ITERS    10000

static uint8_t test_data_small[SMALL_LEN];
static uint8_t test_data_medium[MEDIUM_LEN];
static uint8_t test_data_large[LARGE_LEN];

/* Inicializar datos de prueba */
static void init_test_data(void) {
    for (size_t i = 0; i < SMALL_LEN; i++) test_data_small[i] = (uint8_t)(i & 0xFF);
    for (size_t i = 0; i < MEDIUM_LEN; i++) test_data_medium[i] = (uint8_t)((i * 7) & 0xFF);
    for (size_t i = 0; i < LARGE_LEN; i++) test_data_large[i] = (uint8_t)((i * 31) & 0xFF);
}

/* Función auxiliar: medir tiempo en nanosegundos */
static long long get_ns(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (long long)ts.tv_sec * 1000000000LL + ts.tv_nsec;
}

/* Benchmark genérico */
static void run_benchmark(const char *name, uint32_t (*fn)(uint32_t, const void*, size_t),
                          uint32_t init_crc, size_t len) {
    uint64_t t0, t1;
    uint32_t result;
    int i;

    t0 = get_ns();
    for (i = 0; i < N_ITERS; i++) {
        result = fn(init_crc, test_data_small, SMALL_LEN);
    }
    t1 = get_ns();

    /* Evitar que el compilador elimine el resultado */
    if (result == 0) result = 1;

    printf("%s (%-5u bytes): %lld ns total, %lld ns/iter, %.1f MB/s\n",
           name, (unsigned)SMALL_LEN,
           (long long)(t1 - t0),
           (long long)((t1 - t0) / N_ITERS),
           /* bytes processed = N_ITERS * SMALL_LEN */
           (double)(N_ITERS * SMALL_LEN * 1e-6) / ((double)(t1 - t0) * 1e-9));
}

int main(void) {
    hal_crc_params_t params;
    uint32_t result;

    printf("=== Benchmarks de CRC (C23 Framework) ===\n\n");

    init_test_data();

    /* CRC-32/ISO-HDLC (SSE4.2) */
    params = (hal_crc_params_t){32, 0x04c11db7, 0xffffffff, true, true, 0xffffffff, 0xcbf43926};
    printf("--- CRC-32/ISO-HDLC ---\n");
    run_benchmark("SSE4.2", hal_crc32_sse42, 0xffffffff, 32);

    /* CRC-32C/iSCSI (PCLMULQDQ) */
    params = (hal_crc_params_t){32, 0x1edc6f41, 0xffffffff, true, true, 0xffffffff, 0xe3069283};
    printf("--- CRC-32C/iSCSI ---\n");
    run_benchmark("PCLMULQDQ", hal_crc32_pclmul, 0xffffffff, 32);

    /* CRC-64/ECMA-182 (software) */
    params = (hal_crc_params_t){64, 0x42f0e1eba9ea3693, 0, false, false, 0, 0x6c40df5f0b497347};
    printf("--- CRC-64/ECMA-182 ---\n");
    /* Para CRC-64 usamos la función genérica */
    {
        uint64_t t0, t1;
        uint64_t result64;
        int i;

        t0 = get_ns();
        for (i = 0; i < N_ITERS; i++) {
            result64 = hal_crc_generic_sw(&params, 0, test_data_small, SMALL_LEN);
        }
        t1 = get_ns();

        printf("Generic (%-5u bytes): %lld ns total, %lld ns/iter\n",
               (unsigned)SMALL_LEN,
               (long long)(t1 - t0),
               (long long)((t1 - t0) / N_ITERS));
    }

    /* CRC-64/ECMA-182 (VPCLMULQDQ si disponible) */
    {
        uint64_t t0, t1;
        uint64_t result64;
        int i;

        t0 = get_ns();
        for (i = 0; i < N_ITERS; i++) {
            result64 = hal_crc64_vpclmul(0, test_data_small, SMALL_LEN);
        }
        t1 = get_ns();

        printf("VPCLMULQDQ (%-5u bytes): %lld ns total, %lld ns/iter\n",
               (unsigned)SMALL_LEN,
               (long long)(t1 - t0),
               (long long)((t1 - t0) / N_ITERS));
    }

    printf("\n=== Benchmarks completados ===\n");

    return 0;
}
