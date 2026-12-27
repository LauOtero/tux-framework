"""Detección extendida de capacidades de CPU para Linux y macOS.

Mojo 1.3 expone en ``CompilationTarget`` predicados para AVX/AVX2/AVX-512,
NEON, SVE y extensiones RISC-V, pero no para otras características relevantes
en criptografía (VAES, VPCLMULQDQ, SHA-NI/SHA-512). Este módulo extiende
``sys`` con:

1. **Predicados en tiempo de compilación** con la misma forma que
   ``CompilationTarget.has_*``: ``has_vaes()``, ``has_vpclmulqdq()`` y
   ``has_sha_ni()``. Se activan mediante ``-D`` (``-Dvaes=true``,
   ``-Dvpclmulqdq=true``, ``-Dsha_ni=true``) además de exigir la característica
   real en el objetivo (``--target-features=+vaes`` etc.).
2. **Sondeo en tiempo de ejecución** multiplataforma:
   - Linux x86: ``/proc/cpuinfo`` (tokens ``aes``, ``vaes``, ``vpclmulqdq``,
     ``sha_ni``, ``sha512``, ``pclmulqdq``, ``sse4_2``, ``avx*``...).
   - Linux ARM64: ``/proc/cpuinfo`` ``Features:`` (``aes``, ``pmull``,
     ``sha2``, ``sha512``, ``crc32``...).
   - Linux RISC-V: ``/proc/cpuinfo`` ``isa`` (``zkne``, ``zknd``, ``zknh``,
     ``rvv``...).
   - macOS x86: ``sysctl machdep.cpu.features`` y ``machdep.cpu.leaf7_features``
     vía libc ``sysctlbyname`` (FFI); respaldo con predicados de compilación.
   - macOS Apple Silicon: extensiones criptográficas estándar (AES/SHA2/PMULL/
     CRC32) y ``hw.optional.arm.FEAT_SHA512`` vía ``sysctl``.

Las funciones ``parse_*_text`` son puras y se validan con fixtures sintéticos.
"""

from std.collections import Array
from std.ffi import c_int, c_size_t, external_call
from std.sys.defines import get_defined_bool
from std.sys.info import CompilationTarget

from contracts.capabilities import CapabilitySet
from tux_framework.sys.fs import read_text_or_empty

comptime IS_X86 = CompilationTarget.is_x86()
comptime IS_ARM = CompilationTarget.is_arm()
comptime IS_RISCV = CompilationTarget.is_riscv()
comptime IS_MACOS = CompilationTarget.is_macos()
comptime IS_LINUX = CompilationTarget.is_linux()
comptime IS_LOONGARCH = (
    IS_LINUX and not (IS_X86 or IS_ARM or IS_RISCV)
)

# Compuertas de compilación de intrínsecos ausentes en CompilationTarget.
# La característica debe estar en el objetivo (`--target-features=+vaes`, ...)
# y habilitarse explícitamente con `-Dvaes=true`; si no, el binario omite la
# ruta y usa la implementación portable.
comptime X86_AVX2 = IS_X86 and CompilationTarget.has_avx2()
comptime VAES_COMPILED = X86_AVX2 and get_defined_bool["vaes"]()
comptime VPCLMUL_COMPILED = X86_AVX2 and get_defined_bool["vpclmulqdq"]()
comptime SHA_NI_COMPILED = (
    IS_X86 and CompilationTarget.has_sse4() and get_defined_bool["sha_ni"]()
)


@inline(.always)
def has_vaes() -> Bool:
    """Extensión VAES (AES vectorial 256/512 bits) compilada en este binario."""
    return VAES_COMPILED


@inline(.always)
def has_vpclmulqdq() -> Bool:
    """Extensión VPCLMULQDQ (CLMUL vectorial 256/512 bits) compilada."""
    return VPCLMUL_COMPILED


@inline(.always)
def has_sha_ni() -> Bool:
    """Extensión SHA-NI (SHA-256 hardware x86) compilada en este binario."""
    return SHA_NI_COMPILED


# ---------------------------------------------------------------------------
# Utilidades de tokenización y sysctl
# ---------------------------------------------------------------------------
@inline(.always)
def _token_present(text: String, token: String, uppercase: Bool) -> Bool:
    """Comprueba si `token` aparece como palabra aislada en `text`.

    `uppercase=False` busca en minúsculas (cpuinfo Linux). Con
    `uppercase=True` compara literalmente (sysctl macOS, tokens en mayúsculas).
    """
    for raw in text.split("\n"):
        var line = raw.strip()
        for chunk in line.split(" "):
            for tok in chunk.split("\t"):
                if uppercase:
                    if tok == token:
                        return True
                else:
                    if tok == token:
                        return True
    return False


def _sysctl_string(name: StringLiteral) -> String:
    """Lee una cadena de `sysctl` (macOS) mediante libc `sysctlbyname`."""
    comptime if IS_MACOS:
        var buf = Array[UInt8, 256](fill=UInt8(0))
        var sz = Array[c_size_t, 1](fill=c_size_t(256))
        var nstr = String(name)
        var rc = external_call["sysctlbyname", c_int](
            nstr.as_c_string_span(),
            buf.unsafe_ptr(),
            sz.unsafe_ptr(),
            c_size_t(0),
            c_size_t(0),
        )
        if rc != 0:
            return String("")
        var n = Int(sz[0])
        if n > 256:
            n = 256
        if n > 0 and buf[n - 1] == UInt8(0):
            n -= 1
        var out = String("")
        for i in range(n):
            out += chr(Int(buf[i]))
        return out^
    else:
        return String("")


def sysctl_int64(name: StringLiteral) -> Int64:
    """Lee un entero de 64 bits de `sysctl` (macOS); 0 si no existe."""
    comptime if IS_MACOS:
        var buf = Array[Int64, 1](fill=Int64(0))
        var sz = Array[c_size_t, 1](fill=c_size_t(8))
        var nstr = String(name)
        var rc = external_call["sysctlbyname", c_int](
            nstr.as_c_string_span(),
            buf.unsafe_ptr(),
            sz.unsafe_ptr(),
            c_size_t(0),
            c_size_t(0),
        )
        if rc != 0:
            return Int64(0)
        return buf[0]
    else:
        return Int64(0)


def sysctl_string(name: StringLiteral) -> String:
    """Lee una cadena de `sysctl` (macOS); cadena vacía si no existe."""
    return _sysctl_string(name)


def _sysctl_int(name: StringLiteral) -> Int64:
    """Lee un entero de `sysctl` (macOS); devuelve 0 si no existe."""
    return sysctl_int64(name)


# ---------------------------------------------------------------------------
# Parsers puros (validables con fixtures)
# ---------------------------------------------------------------------------
def parse_x86_features_text(text: String) -> CapabilitySet:
    """Traduce tokens de ``/proc/cpuinfo`` x86 a `CapabilitySet`."""
    var caps = CapabilitySet(0)
    if _token_present(text, "sse4_2", False):
        caps = caps.add(CapabilitySet.CRC32_HW)
    if _token_present(text, "pclmulqdq", False):
        caps = caps.add(CapabilitySet.PCLMUL)
    if _token_present(text, "avx", False):
        caps = caps.add(CapabilitySet.AVX)
    if _token_present(text, "avx2", False):
        caps = caps.add(CapabilitySet.AVX2)
    if _token_present(text, "avx512f", False):
        caps = caps.add(CapabilitySet.AVX512)
    if _token_present(text, "avx10", False):
        caps = caps.add(CapabilitySet.AVX10)
    if _token_present(text, "amx_tile", False) or _token_present(
        text, "amx_bf16", False
    ):
        caps = caps.add(CapabilitySet.AMX)
    if _token_present(text, "aes", False):
        caps = caps.add(CapabilitySet.AES_HW)
    if _token_present(text, "vaes", False):
        caps = caps.add(CapabilitySet.AES_HW).add(CapabilitySet.VAES)
    if _token_present(text, "vpclmulqdq", False):
        caps = caps.add(CapabilitySet.PCLMUL).add(
            CapabilitySet.VPCLMUL
        )
    if _token_present(text, "sha_ni", False):
        caps = caps.add(CapabilitySet.SHA_HW)
    if _token_present(text, "sha512", False):
        caps = caps.add(CapabilitySet.SHA512_HW)
    if _token_present(text, "sha3", False):
        caps = caps.add(CapabilitySet.SHA3)
    if _token_present(text, "vnni", False) or _token_present(
        text, "avx_vnni", False
    ):
        caps = caps.add(CapabilitySet.DOTPROD)
    return caps


def parse_macos_features_text(text: String) -> CapabilitySet:
    """Traduce cadenas de ``sysctl`` macOS (tokens en mayúsculas) a capacidades."""
    var caps = CapabilitySet(0)
    if _token_present(text, "SSE4.2", True):
        caps = caps.add(CapabilitySet.CRC32_HW)
    if _token_present(text, "PCLMULQDQ", True):
        caps = caps.add(CapabilitySet.PCLMUL)
    if _token_present(text, "AVX1.0", True) or _token_present(text, "AVX", True):
        caps = caps.add(CapabilitySet.AVX)
    if _token_present(text, "AVX2", True):
        caps = caps.add(CapabilitySet.AVX2)
    if _token_present(text, "AVX512F", True):
        caps = caps.add(CapabilitySet.AVX512)
    if _token_present(text, "AES", True):
        caps = caps.add(CapabilitySet.AES_HW)
    if _token_present(text, "VAES", True):
        caps = caps.add(CapabilitySet.AES_HW).add(CapabilitySet.VAES)
    if _token_present(text, "VPCLMULQDQ", True):
        caps = caps.add(CapabilitySet.PCLMUL).add(
            CapabilitySet.VPCLMUL
        )
    if _token_present(text, "SHA", True):
        caps = caps.add(CapabilitySet.SHA_HW)
    if _token_present(text, "SHA512", True):
        caps = caps.add(CapabilitySet.SHA512_HW)
    if _token_present(text, "SHA3", True):
        caps = caps.add(CapabilitySet.SHA3)
    if _token_present(text, "DOTPROD", True):
        caps = caps.add(CapabilitySet.DOTPROD)
    return caps


def parse_arm_features_text(text: String) -> CapabilitySet:
    """Traduce tokens de ``Features`` ARM64 Linux a `CapabilitySet`."""
    var caps = CapabilitySet(0)
    if _token_present(text, "asimd", False) or _token_present(
        text, "neon", False
    ):
        caps = caps.add(CapabilitySet.NEON)
    if _token_present(text, "sve", False):
        caps = caps.add(CapabilitySet.SVE)
    if _token_present(text, "sve2", False):
        caps = caps.add(CapabilitySet.SVE).add(CapabilitySet.SVE2)
    if _token_present(text, "crc32", False):
        caps = caps.add(CapabilitySet.CRC32_HW)
    if _token_present(text, "pmull", False):
        caps = caps.add(CapabilitySet.PMULL)
    if _token_present(text, "aes", False):
        caps = caps.add(CapabilitySet.AES_HW)
    if _token_present(text, "sha2", False):
        caps = caps.add(CapabilitySet.SHA_HW)
    if _token_present(text, "sha512", False):
        caps = caps.add(CapabilitySet.SHA512_HW)
    if _token_present(text, "sme", False):
        caps = caps.add(CapabilitySet.SME)
    if _token_present(text, "sha3", False):
        caps = caps.add(CapabilitySet.SHA3)
    if _token_present(text, "asimddp", False) or _token_present(
        text, "dotprod", False
    ):
        caps = caps.add(CapabilitySet.DOTPROD)
    return caps


def parse_riscv_isa_text(text: String) -> CapabilitySet:
    """Traduce la línea ``isa``/``features`` de RISC-V a `CapabilitySet`."""
    var caps = CapabilitySet(0)
    if "rv64gcv" in text or " rvv" in text or "vector" in text or (
        "isa" in text and "rv64" in text and " v" in text
    ):
        caps = caps.add(CapabilitySet.RVV)
    if "zkne" in text and "zknd" in text:
        caps = caps.add(CapabilitySet.AES_HW)
    if "zknh" in text:
        caps = caps.add(CapabilitySet.SHA_HW)
    if "zbc" in text:
        caps = caps.add(CapabilitySet.ZBC)
    if "zvbc" in text:
        caps = caps.add(CapabilitySet.ZVBC)
    return caps


def parse_arm_hwcaps(hwcap: UInt64, hwcap2: UInt64) -> CapabilitySet:
    """Decodifica AT_HWCAP/AT_HWCAP2 de ARM64 Linux (bits ELF)."""
    var caps = CapabilitySet(0)
    if (hwcap & UInt64(1 << 1)) != 0:  # ASIMD/NEON
        caps = caps.add(CapabilitySet.NEON)
    if (hwcap & UInt64(1 << 3)) != 0:  # AES
        caps = caps.add(CapabilitySet.AES_HW)
    if (hwcap & UInt64(1 << 4)) != 0:  # PMULL
        caps = caps.add(CapabilitySet.PMULL)
    if (hwcap & UInt64(1 << 6)) != 0:  # SHA2
        caps = caps.add(CapabilitySet.SHA_HW)
    if (hwcap & UInt64(1 << 7)) != 0:  # CRC32
        caps = caps.add(CapabilitySet.CRC32_HW)
    if (hwcap & UInt64(1 << 17)) != 0:  # SHA3
        caps = caps.add(CapabilitySet.SHA3)
    if (hwcap & UInt64(1 << 20)) != 0:  # ASIMDDP (DotProd)
        caps = caps.add(CapabilitySet.DOTPROD)
    if (hwcap & UInt64(1 << 21)) != 0:  # SHA512
        caps = caps.add(CapabilitySet.SHA512_HW)
    if (hwcap & UInt64(1 << 22)) != 0:  # SVE
        caps = caps.add(CapabilitySet.SVE)
    if (hwcap2 & UInt64(1 << 1)) != 0:  # SVE2
        caps = caps.add(CapabilitySet.SVE).add(CapabilitySet.SVE2)
    if (hwcap2 & UInt64(1 << 23)) != 0:  # SME
        caps = caps.add(CapabilitySet.SME)
    return caps


def parse_riscv_hwprobe_ima_ext_0(value: UInt64) -> CapabilitySet:
    """Decodifica RISCV_HWPROBE_KEY_IMA_EXT_0 (Linux riscv_hwprobe)."""
    var caps = CapabilitySet(0)
    if (value & UInt64(1 << 2)) != 0:  # EXT_V (RVV 1.0)
        caps = caps.add(CapabilitySet.RVV)
    if (value & UInt64(1 << 7)) != 0:  # EXT_ZBC
        caps = caps.add(CapabilitySet.ZBC)
    if (value & UInt64(1 << 11)) != 0 and (value & UInt64(1 << 12)) != 0:
        caps = caps.add(CapabilitySet.AES_HW)  # ZKND + ZKNE
    if (value & UInt64(1 << 13)) != 0:  # EXT_ZKNH
        caps = caps.add(CapabilitySet.SHA_HW)
    if (value & UInt64(1 << 18)) != 0:  # EXT_ZVBC
        caps = caps.add(CapabilitySet.ZVBC)
    return caps


def parse_loongarch_hwcaps(hwcap: UInt64) -> CapabilitySet:
    """Decodifica AT_HWCAP de LoongArch64 Linux."""
    var caps = CapabilitySet(0)
    if (hwcap & UInt64(1 << 4)) != 0:  # LSX
        caps = caps.add(CapabilitySet.LSX)
    if (hwcap & UInt64(1 << 5)) != 0:  # LASX
        caps = caps.add(CapabilitySet.LASX)
    if (hwcap & UInt64(1 << 6)) != 0:  # CRC32
        caps = caps.add(CapabilitySet.CRC32_HW)
    return caps


def detect_arm_hwcaps_native() -> CapabilitySet:
    """Lee AT_HWCAP/AT_HWCAP2 vía getauxval (ARM64 Linux)."""
    comptime if IS_ARM and IS_LINUX:
        var hw = external_call["getauxval", UInt64](UInt64(16))
        var hw2 = external_call["getauxval", UInt64](UInt64(26))
        return parse_arm_hwcaps(hw, hw2)
    return CapabilitySet(0)


def detect_riscv_hwcaps_native() -> CapabilitySet:
    """Consulta riscv_hwprobe (syscall 258) en RISC-V Linux."""
    comptime if IS_RISCV and IS_LINUX:
        # struct riscv_hwprobe { __s64 key; __u64 value; }; key 4 = IMA_EXT_0
        var pairs = Array[UInt64, 2](fill=UInt64(0))
        pairs[0] = UInt64(4)
        var rc = external_call["syscall", Int64, num_fixed_args=1](
            Int64(258),
            pairs.unsafe_ptr(),
            c_size_t(1),
            c_size_t(0),
            UInt64(0),
            UInt64(0),
        )
        if rc == 0:
            return parse_riscv_hwprobe_ima_ext_0(pairs[1])
    return CapabilitySet(0)


def detect_loongarch_hwcaps_native() -> CapabilitySet:
    """Lee AT_HWCAP vía getauxval (LoongArch64 Linux)."""
    comptime if IS_LOONGARCH:
        var hw = external_call["getauxval", UInt64](UInt64(16))
        return parse_loongarch_hwcaps(hw)
    return CapabilitySet(0)


# ---------------------------------------------------------------------------
# Sondeo por plataforma
# ---------------------------------------------------------------------------
def detect_cpu_caps() -> CapabilitySet:
    """Detecta las capacidades de CPU de la plataforma en ejecución."""
    var caps = CapabilitySet(0)
    comptime if IS_X86:
        comptime if IS_MACOS:
            var f1 = _sysctl_string("machdep.cpu.features")
            var f2 = _sysctl_string("machdep.cpu.leaf7_features")
            caps = caps.join(parse_macos_features_text(f1)).join(
                parse_macos_features_text(f2)
            )
            if caps.bits == 0:
                # Respaldo si sysctl no está disponible.
                comptime if CompilationTarget.has_sse4():
                    caps = caps.add(CapabilitySet.CRC32_HW)
                comptime if CompilationTarget.has_avx():
                    caps = caps.add(CapabilitySet.AVX).add(
                        CapabilitySet.AES_HW
                    ).add(CapabilitySet.PCLMUL)
                comptime if CompilationTarget.has_avx2():
                    caps = caps.add(CapabilitySet.AVX2)
                comptime if CompilationTarget.has_avx512f():
                    caps = caps.add(CapabilitySet.AVX512)
        else:
            caps = caps.join(
                parse_x86_features_text(read_text_or_empty("/proc/cpuinfo"))
            )
    elif IS_ARM:
        comptime if IS_MACOS:
            # Apple Silicon incorpora criptografía ARMv8 de serie.
            caps = caps.add(CapabilitySet.NEON).add(
                CapabilitySet.AES_HW
            ).add(CapabilitySet.SHA_HW).add(CapabilitySet.PMULL).add(
                CapabilitySet.CRC32_HW
            )
            if _sysctl_int("hw.optional.arm.FEAT_SHA512") != 0:
                caps = caps.add(CapabilitySet.SHA512_HW)
            if _sysctl_int("hw.optional.arm.FEAT_SHA3") != 0:
                caps = caps.add(CapabilitySet.SHA3)
            if _sysctl_int("hw.optional.arm.FEAT_DotProd") != 0:
                caps = caps.add(CapabilitySet.DOTPROD)
            if _sysctl_int("hw.optional.arm.FEAT_SME") != 0:
                caps = caps.add(CapabilitySet.SME)
        else:
            var native = detect_arm_hwcaps_native()
            var text = parse_arm_features_text(
                read_text_or_empty("/proc/cpuinfo")
            )
            if native.bits != 0:
                caps = caps.join(native).join(text)
            else:
                caps = caps.join(text)
    elif IS_RISCV:
        var native = detect_riscv_hwcaps_native()
        var text = parse_riscv_isa_text(
            read_text_or_empty("/proc/cpuinfo")
        )
        if native.bits != 0:
            caps = caps.join(native).join(text)
        else:
            caps = caps.join(text)
    elif IS_LOONGARCH:
        var native = detect_loongarch_hwcaps_native()
        if native.bits != 0:
            caps = caps.join(native)
    return caps
