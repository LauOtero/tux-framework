#!/usr/bin/env python3
"""
Herramienta de WCET por construcción
Verifica que el tiempo de ejecución en el peor caso esté dentro de los umbrales
"""

import argparse
import sys

def check_wcet(kernel_cycles, budget_ns, frequency_mhz):
    """Verificar WCET"""
    budget_cycles = budget_ns * frequency_mhz

    print(f"Kernel cycles: {kernel_cycles}")
    print(f"Budget cycles: {budget_cycles:.0f}")
    print(f"Budget ns: {budget_ns}")
    print(f"Frequency: {frequency_mhz} MHz")

    if kernel_cycles <= budget_cycles * 0.9:
        print("WCET: PASS")
        return 0
    else:
        print("WCET: FAIL")
        return 1

def main():
    parser = argparse.ArgumentParser(description='WCET Validator')
    parser.add_argument('--cycles', type=int, required=True,
                        help='Cycle count from worst case analysis')
    parser.add_argument('--budget', type=float, required=True,
                        help='Budget in nanoseconds')
    parser.add_argument('--frequency', type=float, default=1000.0,
                        help='CPU frequency in MHz (default: 1000)')

    args = parser.parse_args()
    sys.exit(check_wcet(args.cycles, args.budget, args.frequency))

if __name__ == '__main__':
    main()