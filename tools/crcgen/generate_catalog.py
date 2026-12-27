#!/usr/bin/env python3
"""
Generador de catálogo de CRC a partir de definiciones csv
Uso: python3 generate_catalog.py input.csv > catalog.c
"""

import csv
import sys

def generate_catalog(csv_file):
    reader = csv.DictReader(csv_file)

    print("/* Auto-generated CRC catalog - DO NOT EDIT */")
    print("#include \"catalog.h\"")
    print()
    print("static const hal_crc_catalog_entry_t g_crc_catalog[] = {")

    for row in reader:
        name = row['name']
        width = int(row['width'])
        poly = row['poly']
        init = row['init']
        refin = row['refin'].upper() == 'TRUE'
        refout = row['refout'].upper() == 'TRUE'
        xorout = row['xorout']
        check = row['check']

        print(f'    {{"{name}", {{{width}, {poly}, {init}, {str(refin).upper()}, {str(refout).upper()}, {xorout}, {check}}}},')

    print('};')
    print()
    print('const hal_crc_catalog_entry_t* hal_get_catalog(size_t *count) {')
    print('    *count = sizeof(g_crc_catalog) / sizeof(g_crc_catalog[0]);')
    print('    return g_crc_catalog;')
    print('}')

if __name__ == '__main__':
    if len(sys.argv) > 1:
        with open(sys.argv[1], 'r') as f:
            generate_catalog(f)
    else:
        generate_catalog(sys.stdin)