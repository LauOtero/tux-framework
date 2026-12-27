"""Acceso seguro y mínimo a rutas del sistema (sysfs/procfs)."""

from std.pathlib import Path


@inline(.always)
def path_exists(path: String) -> Bool:
    """Devuelve True si la ruta existe; nunca lanza."""
    return Path(path).exists()


def read_text_or_empty(path: String) -> String:
    """Lee un fichero de texto completo; devuelve cadena vacía si falla."""
    try:
        return Path(path).read_text()
    except:
        return String("")


def read_proc_or_sys(path: String) -> String:
    """Alias semántico para lecturas de /proc y /sys."""
    return read_text_or_empty(path)
