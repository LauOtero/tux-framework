/**
 * @file bench_crc.c
 * @brief Benchmark de CRC
 * @copyright ISO/IEC 9899:2024 (C23)
 */

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include "hal.h"

#define ITERATIONS 10000

// Buffers estáticos para evitar asignación dinámica en runtime
static uint8_t data_64[64];
static uint8_t data_256[256];
static uint8_t data_1024[1024];
static uint8_t data_4096[4096];

static void bench_crc32(uint8_t *data, size_t len) {
    struct timespec start, end;
    clock_gettime(CLOCK_MONOTONIC, &start);

    uint32_t crc = 0;
    for (int i = 0; i < ITERATIONS; i++) {
        crc = hal_crc32(0, data, len);
    }

    clock_gettime(CLOCK_MONOTONIC, &end);

    uint64_t elapsed = (end.tv_sec - start.tv_sec) * 1000000000ULL +
                       (end.tv_nsec - start.tv_nsec);

    printf("  CRC-32 len=%zu: %llu ns (crc=0x%08X)\n",
           len, (unsigned long long)elapsed, crc);
}

int main(void) {
    printf("=== CRC Benchmarks ===\n");

    if (hal_init() != 0) {
        printf("FALLO: hal_init() falló\n");
        return 1;
    }

    // Initialize static buffers
    memset(data_64, 0xAA, sizeof(data_64));
    memset(data_256, 0xBB, sizeof(data_256));
    memset(data_1024, 0xCC, sizeof(data_1024));
    memset(data_4096, 0xDD, sizeof(data_4096));

    bench_crc32(data_64, 64);
    bench_crc32(data_256, 256);
    bench_crc32(data_1024, 1024);
    bench_crc32(data_4096, 4096);

    printf("\nBenchmarks completed.\n");
    return 0;
}