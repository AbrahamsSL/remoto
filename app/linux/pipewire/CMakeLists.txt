# Captura de pantalla en Wayland. Biblioteca aparte: ver remoto_pipewire.h.
pkg_check_modules(PIPEWIRE REQUIRED IMPORTED_TARGET libpipewire-0.3)

add_library(remoto_pipewire SHARED "remoto_pipewire.cc")
apply_standard_settings(remoto_pipewire)
set_target_properties(remoto_pipewire PROPERTIES CXX_VISIBILITY_PRESET hidden)
# Las cabeceras de PipeWire usan extensiones de C99 en macros.
target_compile_options(remoto_pipewire PRIVATE -Wno-missing-field-initializers)
target_link_libraries(remoto_pipewire PRIVATE PkgConfig::PIPEWIRE)
