cmake_minimum_required(VERSION 3.21)
project(tux_framework_plugin_example C)

set(CMAKE_C_STANDARD 23)
set(CMAKE_C_STANDARD_REQUIRED ON)
set(CMAKE_C_EXTENSIONS OFF)

add_library(tux_framework_plugin_example SHARED csrc/driver_shim.c)
target_include_directories(tux_framework_plugin_example PRIVATE
    ${CMAKE_CURRENT_SOURCE_DIR}/../../sdk/include
)
target_compile_options(tux_framework_plugin_example PRIVATE
    -Wall -Wextra -Werror -Wpedantic
)
