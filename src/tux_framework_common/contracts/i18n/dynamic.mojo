# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
"""DynamicI18n — Descubrimiento y recarga dinámica de catálogos (Mojo 1.3).

Este módulo ofrece funcionalidad auxiliar sobre `catalog_loader`:

- `discover_supported_locales(base_dir)`: qué locales existen por entidad.
- `get_i18n_config(registry)`: configuración i18n derivada de los catálogos.
- `reload_catalogs(registry, base_dir)`: recarga en caliente (hot-reload).

No contiene código roto ni tablas ISO embebidas: reutiliza el cargador real
de catálogos y las utilidades de `locale_detector`.
"""

from std.collections import Dict, List, Copyable, Movable

from std.math import Int
from src.i18n.catalogs import CatalogLoader, CatalogSource, LocaleRegistry, Copyable, Movable, Writable
from src.i18n.locale import (
    NormalizedLocale,
    base_language,
    normalize_locale,
    Copyable, Movable, Writable
)


# -----------------------------------------------------------------------------
# Utilidades internas deterministas
# -----------------------------------------------------------------------------


def _sort(mut items: List[String]):
    """Ordenación por inserción in-place (determinista)."""
    var n = len(items)
    var i = 1
    while i < n:
        var key = items[i].copy()
        var j = i - 1
        while j >= 0 and items[j] > key:
            items[j + 1] = items[j].copy()
            j -= 1
        items[j + 1] = key.copy()
        i += 1


def _contains(items: List[String], value: String) -> Bool:
    """True si `value` está en `items`."""
    for item in items:
        if item == value:
            return True
    return False


def _join(items: List[String], sep: String) -> String:
    """Une los elementos de `items` con `sep`."""
    var out = String("")
    for idx in range(len(items)):
        if idx > 0:
            out += sep
        out += items[idx]
    return out


# -----------------------------------------------------------------------------
# Descubrimiento
# -----------------------------------------------------------------------------


def parse_catalog_filename(path: String) -> CatalogSource:
    """Extrae entity, locale y formato del nombre `[entity].[locale].yaml|ini`.

    Args:
        path: Ruta (o nombre) del archivo de catálogo.

    Returns:
        CatalogSource; con entity/locale vacíos si el nombre no coincide.
    """
    var last = -1
    var i = 0
    while i < path.byte_length():
        if path[byte=i] == "/":
            last = i
        i += 1
    var name = path
    if last >= 0:
        name = String(path[byte = last + 1 : path.byte_length()])
    var parts = name.split(".")
    if len(parts) < 3:
        return CatalogSource("", "", path, "")
    var entity = String(parts[0])
    var locale = String(parts[1])
    var fmt = String(parts[len(parts) - 1])
    return CatalogSource(entity, locale, path, fmt)


def discover_supported_locales(
    base_dir: String,
) raises -> Dict[String, List[String]]:
    """Descubre los locales soportados por cada entidad en `base_dir`.

    Args:
        base_dir: Directorio con archivos `[entity].[locale].yaml|ini`.

    Returns:
        Dict: entidad -> lista ordenada de locales.
    """
    var result = Dict[String, List[String]]()
    var loader = CatalogLoader(base_dir)
    var sources = loader.discover()
    for src in sources:
        if src.entity.byte_length() == 0:
            continue
        var lst = result.get(src.entity, List[String]())
        if not _contains(lst, src.locale):
            lst.append(src.locale)
        result[src.entity] = lst^
    # Ordenar determinísticamente los locales de cada entidad.
    var keys = List[String]()
    for entry in result.items():
        keys.append(entry.key)
    _sort(keys)
    for k in keys:
        var lst = result[k].copy()
        _sort(lst)
        result[k] = lst^
    return result^


# -----------------------------------------------------------------------------
# Configuración derivada
# -----------------------------------------------------------------------------


def get_i18n_config(registry: LocaleRegistry) -> Dict[String, String]:
    """Deriva la configuración i18n a partir del registro de catálogos.

    Los idiomas y regiones soportados se obtienen de los locales cargados y
    se devuelven ordenados (determinista).

    Args:
        registry: Registro de catálogos ya poblado.

    Returns:
        Diccionario de configuración (clave -> valor).
    """
    var langs = List[String]()
    var regions = List[String]()
    for entry in registry.catalogs.items():
        for le in entry.value.items():
            var loc = le.key
            var base = base_language(loc)
            if base.byte_length() > 0 and not _contains(langs, base):
                langs.append(base)
            var us = loc.find("_")
            if us >= 0:
                var region = String(loc[byte = us + 1 : loc.byte_length()])
                if region.byte_length() > 0 and not _contains(regions, region):
                    regions.append(region)
    _sort(langs)
    _sort(regions)

    var config = Dict[String, String]()
    config["enabled"] = "true"
    config["default_locale"] = "en_US"
    config["fallback_locale"] = "en_US"
    config["supported_languages"] = _join(langs, ",")
    config["supported_regions"] = _join(regions, ",")
    config["cache_enabled"] = "true"
    return config^


# -----------------------------------------------------------------------------
# Recarga en caliente
# -----------------------------------------------------------------------------


def reload_catalogs(
    mut registry: LocaleRegistry, base_dir: String, entity_filter: String = ""
) raises:
    """Recarga los catálogos desde disco en el mismo registro (hot-reload).

    Descarta el contenido actual y vuelve a descubrir/cargar desde `base_dir`.

    Args:
        registry: Registro a vaciar y repoblar.
        base_dir: Directorio con los catálogos.
        entity_filter: Si no es vacío, sólo carga esa entidad.
    """
    registry = LocaleRegistry()
    var loader = CatalogLoader(base_dir, entity_filter)
    loader.load_all(registry)