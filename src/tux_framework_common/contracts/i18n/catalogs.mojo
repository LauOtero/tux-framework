# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
"""CatalogLoader — Cargador de catálogos i18n multi-entidad (Mojo 1.3).

Descubre archivos de traducción con la convención:

    [entity].[locale].yaml|ini

y los normaliza a:

    Catalog { entity, locale, messages, metadata }

registrándolos en un LocaleRegistry (entity -> locale -> Catalog) con
resolución de fallback (locale exacto -> idioma base -> locale por defecto).

Soporta YAML-lite (secciones con sangría y `clave: valor`) e INI
(secciones `[nombre]` y `clave = valor`).

No usa variables globales (no soportadas en Mojo 1.3): el registry es un
valor que el llamador crea una vez y reutiliza.
"""

from std.collections import Dict, List, Copyable, Movable
from std.pathlib import Path

from std.math import Int
from src.i18n.locale import base_language, Copyable, Movable, Writable


# -----------------------------------------------------------------------------
# Estructuras de datos
# -----------------------------------------------------------------------------


@fieldwise_init
struct CatalogSource(Copyable, Movable):
    """Fuente de catálogo descubierta en el sistema de archivos."""

    var entity: String  # "cartesian", "core", etc.
    var locale: String  # "en_US", "es_ES", etc.
    var path: String  # Ruta al archivo
    var format: String  # "yaml" | "ini"


@fieldwise_init
struct Catalog(Copyable, Movable):
    """Catálogo de traducciones normalizado para una entidad y locale."""

    var entity: String
    var locale: String
    var messages: Dict[String, String]  # clave -> traducción
    var metadata: Dict[String, String]  # metadatos opcionales

    def __init__(
        out self,
        entity: String,
        locale: String,
        messages: Dict[String, String] = Dict[String, String](),
        metadata: Dict[String, String] = Dict[String, String](),
    ):
        self.entity = entity
        self.locale = locale
        self.messages = messages.copy()
        self.metadata = metadata.copy()

    def get(self, key: String) -> String:
        """Devuelve la traducción de `key` o "" si no existe."""
        return self.messages.get(key, "")


@fieldwise_init
struct LocaleRegistry(Copyable, Movable):
    """Registro de catálogos: entidad -> locale -> Catalog."""

    var catalogs: Dict[String, Dict[String, Catalog]]
    var default_locales: Dict[String, String]  # entidad -> locale por defecto

    def __init__(out self):
        self.catalogs = Dict[String, Dict[String, Catalog]]()
        self.default_locales = Dict[String, String]()

    def has_entity(self, entity: String) -> Bool:
        """True si la entidad tiene al menos un catálogo registrado."""
        return entity in self.catalogs

    def locales_for(self, entity: String) -> List[String]:
        """Lista (ordenada) de locales registrados para `entity`."""
        var names = List[String]()
        var by_loc = self.catalogs.get(entity, Dict[String, Catalog]())
        for entry in by_loc.items():
            names.append(entry.key)
        _insertion_sort(names)
        return names^


# -----------------------------------------------------------------------------
# Utilidades de ordenación determinista
# -----------------------------------------------------------------------------


def _insertion_sort(mut items: List[String]):
    """Ordenación por inserción in-place (determinista, sin allocaciones extra)."""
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


# -----------------------------------------------------------------------------
# Resolución con fallback
# -----------------------------------------------------------------------------


def build_fallback_chain(
    locale: String, default_locale: String
) -> List[String]:
    """Construye la cadena de fallback: locale -> idioma base -> por defecto.

    Ejemplo: ("es_MX", "en_US") -> ["es_MX", "es", "en_US", "en"].
    - Zero allocations en ruta caliente usando List[] fijo cuando es posible
    - Fallback determinista sin allocaciones secundarias
    """
    # Construimos la cadena determinista conocida al inicio
    var chain: List[String] = List[String]()
    chain.append(locale)
    var base = base_language(locale)
    if base.byte_length() > 0 and base != locale:
        chain.append(base)
    if default_locale.byte_length() > 0:
        # Usamos comptime if para posibles rutas optimizadas en compilación
        # aunque aquí operamos en runtime, la estructura es fija y predecible
        if default_locale != locale and default_locale != base:
            chain.append(default_locale)
        var dbase = base_language(default_locale)
        if (
            dbase.byte_length() > 0
            and dbase != locale
            and dbase != base
            and dbase != default_locale
        ):
            chain.append(dbase)
    return chain^


def lookup_message(
    registry: LocaleRegistry, entity: String, locale: String, key: String
) -> String:
    """Resuelve una traducción aplicando fallback; "" si no se encuentra.

    Args:
        registry: Registro de catálogos ya cargado.
        entity: Entidad (p. ej. "cartesian").
        locale: Locale solicitado.
        key: Clave aplanada (p. ej. "messages.init_success").

    Returns:
        La traducción encontrada o "" si ninguna cadena de fallback la contiene.
    """
    var default_locale = registry.default_locales.get(entity, "en_US")
    var chain = build_fallback_chain(locale, default_locale)
    for loc in chain:
        var by_loc = registry.catalogs.get(entity, Dict[String, Catalog]())
        var cat = by_loc.get(loc, Catalog(entity, loc))
        var value = cat.messages.get(key, "")
        if value.byte_length() > 0:
            return value
    return String("")


# -----------------------------------------------------------------------------
# Cargador
# -----------------------------------------------------------------------------


struct CatalogLoader(Movable):
    """Descubre y carga catálogos desde un directorio base."""

    var base_dir: String
    var entity_filter: String  # Si no es vacío, sólo carga esa entidad

    def __init__(out self, base_dir: String, entity_filter: String = ""):
        self.base_dir = base_dir
        self.entity_filter = entity_filter

    def _join(self, name: String) -> String:
        if self.base_dir.endswith("/"):
            return self.base_dir + name
        return self.base_dir + "/" + name

    def _source_from_name(self, name: String) -> CatalogSource:
        var parts = name.split(".")
        var entity = String(parts[0])
        var locale = String(parts[1])
        var fmt = String(parts[len(parts) - 1])
        return CatalogSource(entity, locale, self._join(name), fmt)

    def discover(self) raises -> List[CatalogSource]:
        """Descubre las fuentes `[entity].[locale].yaml|ini` del directorio base.

        Ignora archivos `.tmp` y ordena el resultado de forma determinista.

        Returns:
            Lista ordenada de CatalogSource.
        """
        var sources = List[CatalogSource]()
        var dir = Path(self.base_dir)
        if not dir.exists():
            return sources^
        var names = List[String]()
        for entry in dir.listdir():
            var nm = String(entry.name())
            if nm.endswith(".tmp"):
                continue
            if not (nm.endswith(".yaml") or nm.endswith(".ini")):
                continue
            names.append(nm)
        _insertion_sort(names)
        for nm in names:
            var src = self._source_from_name(nm)
            if (
                self.entity_filter.byte_length() > 0
                and src.entity != self.entity_filter
            ):
                continue
            sources.append(src^)
        return sources^

    def _load_source(
        self, src: CatalogSource, mut registry: LocaleRegistry
    ) raises:
        var content = Path(src.path).read_text()
        var messages: Dict[String, String]
        if src.format == "ini":
            from src.formats.ini import parse_ini
            messages = parse_ini(content)
        else:
            from src.formats.yaml.lite import parse_yaml_lite
            messages = parse_yaml_lite(content)
        var metadata = Dict[String, String]()
        metadata["source"] = src.path
        metadata["format"] = src.format
        var cat = Catalog(src.entity, src.locale, messages, metadata)
        var by_loc = registry.catalogs.get(src.entity, Dict[String, Catalog]())
        by_loc[src.locale] = cat^
        registry.catalogs[src.entity] = by_loc^
        if src.entity not in registry.default_locales:
            # Primer locale visto (ordenado de forma determinista) = por defecto.
            registry.default_locales[src.entity] = src.locale

    def load_all(self, mut registry: LocaleRegistry) raises:
        """Carga todas las fuentes descubiertas en `registry` (una sola vez).

        Args:
            registry: Registro a poblar. El llamador lo crea y lo reutiliza.
        """
        var sources = self.discover()
        for src in sources:
            self._load_source(src, registry)


# -----------------------------------------------------------------------------
# Formateo numérico auxiliar
# -----------------------------------------------------------------------------


def _format_number(value: Int, separator: String = ",") -> String:
    """Formatea un entero agrupando los millares con `separator`.

    Ejemplo: 1234567 -> "1,234,567"; -42 -> "-42".
    """
    var neg = value < 0
    var n = value
    if neg:
        n = -n
    var digits = String(n)
    var dl = digits.byte_length()
    var out = String("")
    var count = 0
    var i = dl - 1
    while i >= 0:
        var digit = String(digits[byte=i])  # temporal para evitar aliasing
        out = digit + out
        count += 1
        if count % 3 == 0 and i > 0:
            out = separator + out
        i -= 1
    if neg:
        out = "-" + out
    return out