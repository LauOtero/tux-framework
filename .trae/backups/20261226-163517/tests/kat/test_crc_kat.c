/**
 * @file test_crc_kat.c
 * @brief Known Answer Tests para implementaciones CRC
 * @note Cumple con ISO/IEC 9899:2024 (C23). Sin asignación dinámica en runtime.
 */

#include <stdio.h>
#include <stdint.h>
#include <string.h>
#include "crc/catalog.h"

/* Funciones CRC software - definidas en crc_software.c */
extern uint64_t hal_crc_compute_sw(const hal_crc_params_t *p, const void *buf, size_t len);
extern uint32_t hal_crc32_sw(uint32_t crc, const void *buf, size_t len);
extern uint32_t hal_crc32c_sw(uint32_t crc, const void *buf, size_t len);
extern uint32_t hal_crc32_autosar_sw(uint32_t crc, const void *buf, size_t len);
extern uint16_t hal_crc16_sw(uint16_t crc, const void *buf, size_t len);
extern uint8_t  hal_crc8_sw(uint8_t crc, const void *buf, size_t len);

/* Datos de prueba KAT (9 bytes para estándar "123456789") */
static const uint8_t kat_input[9] = {'1', '2', '3', '4', '5', '6', '7', '8', '9'};

/* Nombres de variantes a testear con sus KATs esperados */
static const struct { const char *name; uint64_t expected; } kat_results[] = {
    /* CRC-32 */
    {"CRC-32/ISO-HDLC", 0xCBF43926},
    {"CRC-32C/iSCSI", 0xE3069283},
    {"CRC-32/AUTOSAR", 0x1697D06A},
    /* CRC-16 */
    {"CRC-16/ARC", 0xBB3D},
    {"CRC-16/Modbus", 0x4B37},
    {"CRC-16/CCITT-FALSE", 0x29B1},
    {"CRC-16/XMODEM", 0x31C3},
    /* CRC-8 */
    {"CRC-8/SAE-J1850", 0x4B},
    {"CRC-8/AUTOSAR", 0x3E},
    {"CRC-8/H2F", 0xDF},
};

/* Función auxiliar de test usando la función genérica parametrizada */
static int test_kat_generic(const char *name, uint64_t expected) {
    const hal_crc_params_t *params = hal_get_crc_params(name);
    if (!params) {
        printf("%s: FALLÓ (parámetros no encontrados)\n", name);
        return 0;
    }

    uint64_t result = hal_crc_compute_sw(params, kat_input, 9);

    if (result == expected) {
        printf("%s: PASADO\n", name);
        return 1;
    } else {
        printf("%s: FALLÓ (got 0x%08llX, expected 0x%08llX)\n", name, result, expected);
        return 0;
    }
}

/* Main */
int main(void) {
    int passed = 0;
    size_t total = sizeof(kat_results) / sizeof(kat_results[0]);

    printf("=== KATs CRC (Software Fallback) ===\n\n");

    /* Test all variants using generic parameterized function */
    for (size_t i = 0; i < total; i++) {
        passed += test_kat_generic(kat_results[i].name, kat_results[i].expected);
    }

    printf("\n=== %d/%zu KATs pasados ===\n", passed, total);

    return (passed == total) ? 0 : 1;
}