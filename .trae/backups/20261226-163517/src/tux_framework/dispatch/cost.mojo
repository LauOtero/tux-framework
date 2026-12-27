"""Modelo de coste para el umbral de rentabilidad del offload.

El modelo analítico conservador se calibra empíricamente mediante
`measure_empirical`, que consume un `GpuCalibrator` runtime-agnóstico
(`contracts.gpu_iface`). Así, el componente Mojo sólo mide la CPU y el
backend GPU (MAX) aporta sus mediciones sin que esta capa importe `max.*`.
"""

from std.math import max, min
from std.time import perf_counter_ns

from memory.arena import ArenaAllocator
from contracts.gpu_iface import GpuCalibrator
from tux_framework.dispatch.specialization import scale_f32_dispatch


@fieldwise_init
struct CostModel(Copyable, Movable, ImplicitlyCopyable):
    """Modelo analítico conservador; calibrable en `init` en fases posteriores."""

    var cpu_bw_mb_s: Int
    var accel_bw_mb_s: Int
    var link_mb_s: Int
    var launch_us: Int
    var sync_us: Int

    @staticmethod
    def calibrated() -> CostModel:
        return CostModel(
            cpu_bw_mb_s=20_000,
            accel_bw_mb_s=300_000,
            link_mb_s=12_000,
            launch_us=10,
            sync_us=5,
        )

    def break_even_elements(self, bytes_per_elem: Int = 4) -> Int:
        """Devuelve el número mínimo de elementos para que el offload sea rentable.

        T_cpu(n)   = n*bpe / B_cpu
        T_accel(n) = 2*n*bpe / B_link + n*bpe / B_accel + L_launch + L_sync

        Si el enlace de staging no deja ventaja neta frente a la CPU, se devuelve
        el umbral conservador por defecto (16384).
        """
        var bpe = max(bytes_per_elem, 1)
        var cpu_b = max(self.cpu_bw_mb_s, 1)
        var accel_b = max(self.accel_bw_mb_s, 1)
        var link_b = max(self.link_mb_s, 1)
        # Numerador de la ventaja neta por byte: 1/cpu - 1/accel - 2/link.
        var num = accel_b * link_b - cpu_b * link_b - 2 * cpu_b * accel_b
        guard num > 0 else:
            return 16384
        var overhead = max(self.launch_us + self.sync_us, 1)
        var elements = (overhead * cpu_b * accel_b * link_b) // (bpe * num)
        return min(max(elements, 1024), 1_048_576)

    def estimated_cpu_us(self, elems: Int, bytes_per_elem: Int = 4) -> Int:
        var total_bytes = elems * max(bytes_per_elem, 1)
        return (total_bytes // max(self.cpu_bw_mb_s, 1)) + 1

    def estimated_accel_us(self, elems: Int, bytes_per_elem: Int = 4) -> Int:
        var total_bytes = elems * max(bytes_per_elem, 1)
        return (
            (total_bytes // max(self.accel_bw_mb_s, 1))
            + ((2 * total_bytes) // max(self.link_mb_s, 1))
            + self.launch_us
            + self.sync_us
        )

    @staticmethod
    def measure_empirical[P: GpuCalibrator](mut provider: P) -> CostModel:
        """Calibra B_cpu y, si el proveedor los aporta, B_accel/B_link/L_* (< 2 ms).

        Mide el ancho de banda real de `scale_f32_dispatch` sobre 256 KiB en
        arena y consulta al proveedor GPU (`provider.measure_gpu`) la latencia
        de sincronización, lanzamiento de `map_mul`, copia host→device (B_link)
        y copia device→device (B_accel). Devuelve un `CostModel` con los valores
        medidos; `break_even_elements()` se recalcula con ellos.
        """
        var base = CostModel.calibrated()
        comptime N_CPU = 32768  # 128 KiB por buffer (256 KiB de tráfico/iter)
        var arena = ArenaAllocator(capacity=N_CPU * 8, alignment=64)
        var src = arena.allocate_unchecked(N_CPU * 4, 64).unsafe_bitcast[
            Float32
        ]()
        var dst = arena.allocate_unchecked(N_CPU * 4, 64).unsafe_bitcast[
            Float32
        ]()
        for i in range(N_CPU):
            src.unsafe_store(i, Float32(Float64(i & 63) * 0.25))
        scale_f32_dispatch(src, dst, N_CPU, 2.0)
        var t0 = perf_counter_ns()
        var iters = 0
        while iters < 2 or (
            (perf_counter_ns() - t0) < 200_000 and iters < 64
        ):
            scale_f32_dispatch(src, dst, N_CPU, 2.0)
            iters += 1
        var elapsed_ns = perf_counter_ns() - t0
        if elapsed_ns < 1:
            elapsed_ns = 1
        var traffic = UInt64(iters) * UInt64(N_CPU) * UInt64(8)
        var cpu_bw = Int((traffic * UInt64(1000)) // UInt64(elapsed_ns))
        cpu_bw = max(cpu_bw, 1)

        var accel_bw = base.accel_bw_mb_s
        var link_bw = base.link_mb_s
        var launch_us = base.launch_us
        var sync_us = base.sync_us
        var gpu = provider.measure_gpu(src.as_imm())
        if gpu.available:
            if gpu.link_bw > 0:
                link_bw = max(gpu.link_bw, 1)
            if gpu.accel_bw > 0:
                accel_bw = gpu.accel_bw
            if gpu.launch_us > 0:
                launch_us = gpu.launch_us
            if gpu.sync_us > 0:
                sync_us = gpu.sync_us
        # Mantener la arena viva hasta este punto: `src`/`dst` son punteros sin
        # origen rastreado y Mojo destruiría la arena antes del final de la
        # medición, dejando los punteros apuntando a memoria liberada.
        _ = arena.capacity_bytes()
        return CostModel(
            cpu_bw_mb_s=cpu_bw,
            accel_bw_mb_s=accel_bw,
            link_mb_s=link_bw,
            launch_us=launch_us,
            sync_us=sync_us,
        )
