"""Carga y validación de manifiestos de plugin (ABI y capacidades)."""

from std.pathlib import Path
from std.sys.info import CompilationTarget

from contracts.domain import BackendId, DeviceKind
from contracts.errors import HalError, HalErrorKind
from tux_framework.plugin.driver_abi import PluginManifest, tux_framework_ABI_VERSION


def _parse_backend(name: String) -> BackendId:
    if name == "cuda":
        return BackendId.cuda
    if name == "rocm":
        return BackendId.rocm
    if name == "level_zero":
        return BackendId.level_zero
    if name == "metal":
        return BackendId.metal
    if name == "vaapi":
        return BackendId.vaapi
    if name == "rkmpp":
        return BackendId.rkmpp
    if name == "v4l2_stateless":
        return BackendId.v4l2_stateless
    if name == "cedrus":
        return BackendId.cedrus
    if name == "nvdec":
        return BackendId.nvdec
    if name == "cann":
        return BackendId.cann
    if name == "sophon":
        return BackendId.sophon
    if name == "opencl":
        return BackendId.opencl
    if name == "xrt":
        return BackendId.xrt
    if name == "cpu_simd":
        return BackendId.cpu_simd
    return BackendId.unknown


def _platform_extension() -> String:
    """Extensión de biblioteca compartida del SO de compilación."""
    comptime if CompilationTarget.is_macos():
        return ".dylib"
    else:
        return ".so"


def _platform_lib_filename(stem: String) -> String:
    """``lib<stem><ext>`` según `CompilationTarget`."""
    return "lib" + stem + _platform_extension()


def resolve_library_path(library: String) raises HalError -> String:
    """Resuelve `library` del manifiesto a una ruta cargable por `dlopen`.

    Si `library` es un nombre sin separadores se busca `lib<name>.so` (Linux)
    o `lib<name>.dylib` (macOS) en `build/lib/` y `sdk/lib/`. Si contiene `/`
    se trata como ruta explícita y se completa la extensión si falta.
    """
    guard library.byte_length() > 0 else:
        raise HalError(
            kind=HalErrorKind.plugin_load_failed,
            detail="manifiesto de plugin sin campo library",
            device=-1,
        )
    var ext = _platform_extension()
    var name = String(library)
    if "/" in name:
        if not (name.endswith(".so") or name.endswith(".dylib")):
            name = name + ext
        return name
    var filename = _platform_lib_filename(name)
    for candidate in ["build/lib/" + filename, "sdk/lib/" + filename]:
        if Path(candidate).exists():
            return candidate
    return "build/lib/" + filename


def load_manifest(path: String) raises HalError -> PluginManifest:
    """Lee `plugin.toml`, valida la versión ABI y devuelve el manifiesto."""
    var manifest = PluginManifest(
        name="unknown",
        abi_version=0,
        kind=DeviceKind.accelerator,
        backend=BackendId.unknown,
        wcet_ns=0,
        library="",
        entry_symbol="",
    )
    try:
        var text = Path(path).read_text()
        for raw in text.split("\n"):
            var line = String(raw)
            if line.startswith("name="):
                manifest.name = String(line.removeprefix("name="))
            elif line.startswith("abi_version="):
                manifest.abi_version = Int(
                    String(line.removeprefix("abi_version="))
                )
            elif line.startswith("kind="):
                var kind = String(line.removeprefix("kind="))
                if kind == "gpu":
                    manifest.kind = DeviceKind.gpu
                elif kind == "fpga":
                    manifest.kind = DeviceKind.fpga
                elif kind == "dsp":
                    manifest.kind = DeviceKind.dsp
                elif kind == "accelerator":
                    manifest.kind = DeviceKind.accelerator
                else:
                    manifest.kind = DeviceKind.cpu
            elif line.startswith("backend="):
                var backend = String(line.removeprefix("backend="))
                manifest.backend = _parse_backend(backend)
            elif line.startswith("wcet_ns="):
                manifest.wcet_ns = UInt32(
                    Int(String(line.removeprefix("wcet_ns=")))
                )
            elif line.startswith("library="):
                manifest.library = String(line.removeprefix("library="))
            elif line.startswith("entry_symbol="):
                manifest.entry_symbol = String(
                    line.removeprefix("entry_symbol=")
                )

        guard manifest.abi_version == tux_framework_ABI_VERSION else:
            raise HalError(
                kind=HalErrorKind.plugin_load_failed,
                detail="versión ABI incompatible",
                device=-1,
            )
        return manifest^
    except HalError as error:
        raise error^
    except:
        raise HalError(
            kind=HalErrorKind.plugin_load_failed,
            detail="manifiesto de plugin inválido o ilegible",
            device=-1,
        )
