# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
"""Internacionalización: locales, ICU, catálogos y plurales.

Reúne los módulos i18n del framework:
- `locale.mojo`: detección y normalización de locales.
- `catalogs.mojo`: catálogos por entidad y locale.
- `dynamic.mojo`: descubrimiento y recarga en caliente.
- `icu.mojo`: parser y validación ICU MessageFormat.
- `plural.mojo`: reglas CLDR y formateo numérico.
"""

from src.i18n.locale import (
    NormalizedLocale,
    base_language,
    ascii_lower,
    ascii_upper,
    normalize_locale_tag,
    normalize_locale,
    locale_to_string,
    parse_qvalue,
    pick_best_tag,
    LocaleDetector,
    detect_locale_from_accept_language,
    detect_locale,
    validate_icu_message_comptime,
    Copyable, Movable, Writable,
)

from src.i18n.catalogs import (
    CatalogSource,
    Catalog,
    LocaleRegistry,
    CatalogLoader,
    lookup_message,
)

from src.i18n.dynamic import (
    parse_catalog_filename,
    discover_supported_locales,
    get_i18n_config,
    reload_catalogs,
)

from src.i18n.icu import (
    IcuToken,
    IcuMessage,
    parse_icu_string,
    parse_icu,
    extract_arguments,
    icu_valid,
)

from src.i18n.plural import (
    get_plural_form,
    format_number,
    format_number_with_thousands,
)


# -----------------------------------------------------------------------------
# Re-exports y API pública
# -----------------------------------------------------------------------------


# API pública de i18n - re-exports from submodules
public API i18n_locale
    /// Módulo de detección y normalización de locales
    locale

public API i18n_catalogs
    /// Módulo de cargador y registro de catálogos
    catalogs

public API i18n_dynamic
    /// Módulo de descubrimiento y recarga dinámica
    dynamic

public API i18n_icu
    /// Módulo de parser y validación ICU
    icu

public API i18n_plural
    /// Módulo de reglas de pluralización
    plural

public API i18n_api
    /// Contexto i18n principal y funciones de traducción
    api