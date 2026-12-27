"""Carga dinámica de bibliotecas compartidas del sistema (``dlopen``).

Utilidad común para SQLite, PostgreSQL y MariaDB: localiza la biblioteca por
plataforma (``.so`` en Linux y ``.dylib`` en macOS), prueba candidatas en un
orden determinista y resuelve símbolos C tipados con ``dlsym``.

Orden de búsqueda:

1. ``$CONDA_PREFIX/lib/<file>`` y, si se indica ``lib_subdir``,
   ``$CONDA_PREFIX/lib/<lib_subdir>/<file>`` (p. ej. ``lib/mariadb``).
2. ``<dir del ejecutable>/<file>`` y ``<dir del ejecutable>/../lib/<file>``.
3. El nombre desnudo ``<file>`` (rpath del binario, ``LD_LIBRARY_PATH`` /
   ``DYLD_LIBRARY_PATH`` y directorios del sistema).

No busca en el directorio de trabajo. Los errores son ``HalError`` tipados para
cumplir la política de errores del framework.
"""

from std.ffi import OwnedDLHandle, default_rtld, external_call
from std.memory import Pointer
from std.os import getenv
from std.os.path import dirname, exists, realpath
from std.sys import CompilationTarget

from contracts.errors import HalError, HalErrorKind


def executable_dir() -> String:
    """Directorio del ejecutable en ejecución, con enlaces resueltos.

    Returns:
        Ruta absoluta del directorio, o ``""`` si no se puede determinar.
    """
    try:
        comptime if CompilationTarget.is_macos():
            var buf = List[UInt8](length=4096, fill=0)
            var size = List[UInt32](length=1, fill=4095)
            var rc = external_call["_NSGetExecutablePath", Int32](
                buf.unsafe_ptr(), size.unsafe_ptr()
            )
            if rc != 0:
                return String("")
            var n = 0
            while n < len(buf) and buf[n] != 0:
                n += 1
            var path = String(unsafe_from_utf8=Span(buf)[:n])
            return dirname(realpath(path))
        else:
            return dirname(realpath("/proc/self/exe"))
    except:
        return String("")


def _join(dir: String, file: String) -> String:
    """Une ``dir`` y ``file`` con ``/`` sin aliasar buffers."""
    var out = String("")
    out += dir
    out += "/"
    out += file
    return out^


def library_candidates(file: String, lib_subdir: String = "") -> List[String]:
    """Rutas que ``open_library`` prueba para ``file``, en orden.

    Args:
        file: Nombre del fichero de biblioteca.
        lib_subdir: Subdirectorio opcional bajo ``lib``.

    Returns:
        Candidatas absolutas (existan o no) y, como última, el nombre desnudo
        ``file`` para la búsqueda del enlazador dinámico.
    """
    var out = List[String]()
    var prefix = getenv("CONDA_PREFIX", "")
    if prefix.startswith("/"):
        out.append(_join(_join(prefix, "lib"), file))
        if lib_subdir.byte_length() > 0:
            out.append(_join(_join(_join(prefix, "lib"), lib_subdir), file))
    var exe = executable_dir()
    if exe.startswith("/"):
        out.append(_join(exe, file))
        out.append(_join(_join(dirname(exe), "lib"), file))
    out.append(file.copy())
    return out^


def find_library(file: String, lib_subdir: String = "") -> String:
    """Primera candidata absoluta para ``file`` que existe, o ``file``.

    Args:
        file: Nombre de la biblioteca.
        lib_subdir: Subdirectorio opcional bajo ``lib``.

    Returns:
        Ruta absoluta existente o el nombre desnudo ``file``.
    """
    for path in library_candidates(file, lib_subdir):
        if path.startswith("/") and exists(path):
            return path
    return file.copy()


def open_library(
    tin: StaticString,
    file: String,
    flags: Int = default_rtld,
    lib_subdir: String = "",
) raises HalError -> OwnedDLHandle:
    """Ejecuta ``dlopen`` sobre la primera candidata de ``file`` que carga.

    Args:
        tin: Nombre del componente, para el mensaje de error.
        file: Nombre del fichero de biblioteca (soname de la plataforma).
        flags: Flags de ``dlopen``.
        lib_subdir: Subdirectorio opcional bajo ``$CONDA_PREFIX/lib``.

    Returns:
        Handle abierto de la biblioteca.

    Raises:
        HalError: Si ninguna candidata carga; el detalle nombra la biblioteca,
            las rutas probadas y el último error de ``dlopen``.
    """
    var tried = String("")
    var last = String("")
    for path in library_candidates(file, lib_subdir):
        if path.startswith("/") and not exists(path):
            tried += "\n  " + path + " (no such file)"
            continue
        try:
            return OwnedDLHandle(path, flags)
        except e:
            last = String(e)
            if path.startswith("/"):
                tried += "\n  " + path + " (dlopen failed)"
            else:
                tried += (
                    "\n  "
                    + path
                    + " on the dynamic linker's search path (rpath, LD_LIBRARY_PATH /"
                    " DYLD_LIBRARY_PATH, system directories)"
                )
    var msg = String(tin) + ": cannot load " + file + "; looked in:" + tried
    if not getenv("CONDA_PREFIX", "").startswith("/"):
        msg += "\nCONDA_PREFIX is not set."
    var lib_hint = String("lib/") + file
    if lib_subdir.byte_length() > 0:
        lib_hint = String("lib/") + lib_subdir + "/" + file
    msg += (
        "\nSet CONDA_PREFIX to the pixi or conda environment that has "
        + lib_hint
        + ", or put "
        + file
        + " next to the executable."
    )
    if last:
        msg += "\nLast dlopen error: " + last
    raise HalError(
        kind=HalErrorKind.not_found, detail=msg, device=-1
    )


def resolve_symbol[
    FT: TrivialRegisterPassable
](lib: OwnedDLHandle, name: String, tin: StaticString = "") raises HalError -> FT:
    """Resuelve el símbolo C ``name`` como función invocable ``FT``.

    Args:
        lib: Handle de la biblioteca abierta.
        name: Símbolo a resolver.
        tin: Nombre del componente para el mensaje de error.

    Returns:
        Función C tipada lista para invocar.

    Raises:
        HalError: Si el símbolo no existe en la biblioteca.
    """
    var opt = lib.get_symbol[FT](name)
    if not opt:
        var prefix = String("")
        if tin.byte_length() > 0:
            prefix = String(tin) + ": "
        raise HalError(
            kind=HalErrorKind.plugin_load_failed,
            detail=prefix + "símbolo FFI no encontrado: " + name,
            device=-1,
        )
    var addr: Int = Int(opt.value())
    return Pointer(to=addr).unsafe_bitcast[FT]()[]
