"""Sonda x86_64: CPUID nativo (Fase V) con respaldo de `/proc/cpuinfo`.

La instrucción `cpuid` se emite con `std.sys.inlined_assembly`; los tokens de
texto quedan como respaldo para sistemas restringidos y fixtures de prueba.
"""

from std.sys import inlined_assembly
from std.sys.info import CompilationTarget
from std.memory import MutPointer, unsafe_stack_allocation
from std.origin import MutUntrackedOrigin

from contracts.capabilities import CapabilitySet, DeviceDescriptor
from contracts.domain import Arch, BackendId, MicroArch, Vendor
from tux_framework.sys.fs import read_text_or_empty
from tux_framework.sys.hwcaps import parse_x86_features_text


def _cpuid(
    leaf: UInt32, sub: UInt32, out_ptr: MutPointer[UInt32, MutUntrackedOrigin]
):
    """Ejecuta `cpuid` y escribe eax, ebx, ecx, edx en `out_ptr`."""
    comptime if CompilationTarget.is_x86():
        inlined_assembly[
            "movl $1, %eax\n\t"
            "movl $2, %ecx\n\t"
            "cpuid\n\t"
            "movl %eax, ($0)\n\t"
            "movl %ebx, 4($0)\n\t"
            "movl %ecx, 8($0)\n\t"
            "movl %edx, 12($0)",
            NoneType,
            constraints="r,r,r,~{eax},~{ebx},~{ecx},~{edx}",
            has_side_effect=True,
        ](out_ptr, leaf, sub)
    else:
        out_ptr.unsafe_store(0, UInt32(0))
        out_ptr.unsafe_store(1, UInt32(0))
        out_ptr.unsafe_store(2, UInt32(0))
        out_ptr.unsafe_store(3, UInt32(0))


def _vendor_from_regs(ebx: UInt32, ecx: UInt32, edx: UInt32) -> String:
    var out = String()
    for i in range(4):
        out += chr(Int((ebx >> UInt32(8 * i)) & UInt32(0xFF)))
    for i in range(4):
        out += chr(Int((edx >> UInt32(8 * i)) & UInt32(0xFF)))
    for i in range(4):
        out += chr(Int((ecx >> UInt32(8 * i)) & UInt32(0xFF)))
    return out^


def _apply_uarch(mut desc: DeviceDescriptor, family: Int, model: Int):
    if desc.vendor == Vendor.intel and family == 6:
        if model >= 0xAA:
            desc.uarch = MicroArch.intel_meteor_arrow_lunar
        elif model >= 0x97:
            desc.uarch = MicroArch.intel_alder_raptor
        elif model >= 0x7D:
            desc.uarch = MicroArch.intel_skylake_comet
        elif model >= 0x3C:
            desc.uarch = MicroArch.intel_haswell_broadwell
    elif desc.vendor == Vendor.amd:
        if family == 0x1A:
            desc.uarch = MicroArch.amd_zen5
        elif family == 0x19:
            if model >= 0x60:
                desc.uarch = MicroArch.amd_zen4
            else:
                desc.uarch = MicroArch.amd_zen3
        else:
            desc.uarch = MicroArch.generic


def _apply_x86_simd(mut desc: DeviceDescriptor):
    if desc.caps.has(CapabilitySet.AVX512):
        desc.simd_bytes = 64
        desc.backend = BackendId.cpu_simd
    elif desc.caps.has(CapabilitySet.AVX) or desc.caps.has(
        CapabilitySet.AVX2
    ):
        desc.simd_bytes = 32
        desc.backend = BackendId.cpu_simd


def probe_x86_native(mut desc: DeviceDescriptor) -> Bool:
    """Rellena el descriptor x86_64 usando CPUID (sin leer ficheros)."""
    comptime if not CompilationTarget.is_x86():
        return False
    var out = unsafe_stack_allocation[4, UInt32]()
    _cpuid(UInt32(0), UInt32(0), out)
    var max_leaf = out.unsafe_load(0)
    if max_leaf == 0:
        return False
    var vendor = _vendor_from_regs(
        out.unsafe_load(1), out.unsafe_load(2), out.unsafe_load(3)
    )
    desc.arch = Arch.x86_64
    desc.simd_bytes = 16
    desc.cache_line = 64
    desc.backend = BackendId.software
    if vendor == "GenuineIntel":
        desc.vendor = Vendor.intel
    elif vendor == "AuthenticAMD":
        desc.vendor = Vendor.amd
    elif vendor == "HygonGenuine":
        desc.vendor = Vendor.hygon
    elif "Shanghai" in vendor:
        desc.vendor = Vendor.zhaoxin
    else:
        desc.vendor = Vendor.unknown

    var caps = CapabilitySet(0)
    if max_leaf >= UInt32(1):
        _cpuid(UInt32(1), UInt32(0), out)
        var eax = out.unsafe_load(0)
        var ecx = out.unsafe_load(2)
        var base_family = Int((eax >> UInt32(8)) & UInt32(0xF))
        var ext_family = Int((eax >> UInt32(20)) & UInt32(0xFF))
        var family = base_family
        if base_family == 0xF:
            family = base_family + ext_family
        var base_model = Int((eax >> UInt32(4)) & UInt32(0xF))
        var ext_model = Int((eax >> UInt32(16)) & UInt32(0xF))
        var model = base_model
        if base_family == 6 or base_family == 0xF:
            model = base_model | (ext_model << 4)
        _apply_uarch(desc, family, model)
        if (ecx & UInt32(0x00100000)) != 0:  # SSE4.2
            caps = caps.add(CapabilitySet.CRC32_HW)
        if (ecx & UInt32(0x00000002)) != 0:  # PCLMULQDQ
            caps = caps.add(CapabilitySet.PCLMUL)
        if (ecx & UInt32(0x02000000)) != 0:  # AES-NI
            caps = caps.add(CapabilitySet.AES_HW)
        if (ecx & UInt32(0x10000000)) != 0:  # AVX
            caps = caps.add(CapabilitySet.AVX)

    if max_leaf >= UInt32(7):
        _cpuid(UInt32(7), UInt32(0), out)
        var sub_max = out.unsafe_load(0)
        var ebx = out.unsafe_load(1)
        var ecx = out.unsafe_load(2)
        var edx = out.unsafe_load(3)
        if (ebx & UInt32(0x00000020)) != 0:  # AVX2
            caps = caps.add(CapabilitySet.AVX2)
        if (ebx & UInt32(0x00010000)) != 0:  # AVX512F
            caps = caps.add(CapabilitySet.AVX512)
        if (ebx & UInt32(0x20000000)) != 0:  # SHA-NI
            caps = caps.add(CapabilitySet.SHA_HW)
        if (ecx & UInt32(0x00000200)) != 0:  # VAES
            caps = caps.add(CapabilitySet.AES_HW).add(CapabilitySet.VAES)
        if (ecx & UInt32(0x00000400)) != 0:  # VPCLMULQDQ
            caps = caps.add(CapabilitySet.PCLMUL).add(
                CapabilitySet.VPCLMUL
            )
        if (edx & UInt32(0x03400000)) != 0:  # AMX (BF16/TILE/INT8)
            caps = caps.add(CapabilitySet.AMX)
        if sub_max >= UInt32(1):
            _cpuid(UInt32(7), UInt32(1), out)
            if (out.unsafe_load(0) & UInt32(1)) != 0:  # SHA512
                caps = caps.add(CapabilitySet.SHA512_HW)

    if max_leaf >= UInt32(0x24):
        _cpuid(UInt32(0x24), UInt32(0), out)
        if (out.unsafe_load(1) & UInt32(0xFF)) != 0:  # versión AVX10
            caps = caps.add(CapabilitySet.AVX10)

    desc.caps = desc.caps.join(caps)
    _apply_x86_simd(desc)
    return True


def _parse_int(value: StringSpan) -> Int:
    """Conversión tolerante a fallos de un campo numérico de cpuinfo."""
    try:
        return Int(String(value).strip())
    except:
        return 0


def _field(cpuinfo: String, key: String) -> Int:
    """Devuelve el entero que sigue a `key` en la primera línea coincidente."""
    for raw in cpuinfo.split("\n"):
        var line = raw.strip()
        if line.startswith(key):
            var parts = line.split(":")
            guard len(parts) >= 2 else:
                return 0
            return _parse_int(parts[1])
    return 0


def probe_x86_text(mut desc: DeviceDescriptor, cpuinfo: String):
    """Analiza texto de /proc/cpuinfo y rellena el descriptor x86_64.

    Se separa de la lectura de fichero para poder validar la detección con
    fixtures en las pruebas de arquitectura.
    """
    desc.arch = Arch.x86_64
    desc.simd_bytes = 16
    desc.cache_line = 64
    desc.backend = BackendId.software
    guard cpuinfo.byte_length() > 0 else:
        return

    # Marca de fabricante
    if "AuthenticAMD" in cpuinfo:
        desc.vendor = Vendor.amd
    elif "GenuineIntel" in cpuinfo:
        desc.vendor = Vendor.intel
    elif "HygonGenuine" in cpuinfo:
        desc.vendor = Vendor.hygon
    elif "Zhaoxin" in cpuinfo or "  Shanghai" in cpuinfo:
        desc.vendor = Vendor.zhaoxin
    else:
        desc.vendor = Vendor.unknown

    # Familia y modelo (la clave "model\t" evita coincidir con "model name")
    var family = _field(cpuinfo, "cpu family")
    var model = _field(cpuinfo, "model\t")
    _apply_uarch(desc, family, model)

    # Capacidades vectoriales, criptográficas y matriciales (vía hwcaps).
    var hw = parse_x86_features_text(cpuinfo)
    desc.caps = desc.caps.join(hw)
    _apply_x86_simd(desc)


def probe_x86(mut desc: DeviceDescriptor):
    """Rellena x86_64: CPUID nativo primario, texto como respaldo/extra."""
    var text = read_text_or_empty("/proc/cpuinfo")
    comptime if CompilationTarget.is_x86():
        if probe_x86_native(desc):
            if text.byte_length() > 0:
                desc.caps = desc.caps.join(parse_x86_features_text(text))
                _apply_x86_simd(desc)
            return
    probe_x86_text(desc, text)
