# Configuración CMake de consumo para tux_framework.
# Define el objetivo importado tux_framework::plugins apuntando a los drivers C.
set(_tux_framework_root "${CMAKE_CURRENT_LIST_DIR}/../../..")
if(NOT TARGET tux_framework::plugins)
    file(GLOB _tux_framework_drivers LIST_DIRECTORIES false "${_tux_framework_root}/lib/*.so" "${_tux_framework_root}/lib/*.dylib")
    add_library(tux_framework::plugins INTERFACE IMPORTED)
    set_target_properties(tux_framework::plugins PROPERTIES
        INTERFACE_INCLUDE_DIRECTORIES "${_tux_framework_root}/include"
        INTERFACE_LINK_LIBRARIES "${_tux_framework_drivers}"
    )
endif()
unset(_tux_framework_root)
unset(_tux_framework_drivers)
