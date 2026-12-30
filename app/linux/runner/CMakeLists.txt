cmake_minimum_required(VERSION 3.13)
project(runner LANGUAGES CXX)

# Define the application target. To change its name, change BINARY_NAME in the
# top-level CMakeLists.txt, not the value here, or `flutter run` will no longer
# work.
#
# Any new source files that you add to the application should be added here.
add_executable(${BINARY_NAME}
  "main.cc"
  "my_application.cc"
  "wayland_channel.cc"
  "${FLUTTER_MANAGED_DIR}/generated_plugin_registrant.cc"
)

# Apply the standard set of build settings. This can be removed for applications
# that need different build settings.
apply_standard_settings(${BINARY_NAME})

# Add preprocessor definitions for the application ID.
add_definitions(-DAPPLICATION_ID="${APPLICATION_ID}")

# Add dependency libraries. Add any application-specific dependencies here.
target_link_libraries(${BINARY_NAME} PRIVATE flutter)
target_link_libraries(${BINARY_NAME} PRIVATE PkgConfig::GTK)

# Los cuadros de Wayland se entregan directamente a WebRTC.
set(WEBRTC_PLUGIN "${FLUTTER_MANAGED_DIR}/ephemeral/.plugin_symlinks/flutter_webrtc")
target_include_directories(${BINARY_NAME} PRIVATE "${WEBRTC_PLUGIN}/linux/flutter/include")
target_link_libraries(${BINARY_NAME} PRIVATE
  "${WEBRTC_PLUGIN}/third_party/libwebrtc/lib/libwebrtc.so" ${CMAKE_DL_LIBS})
# La misma marca del complemento: cambia la tabla de métodos de WebRTC, y sin
# ella se llamaría al método equivocado.
target_compile_definitions(${BINARY_NAME} PRIVATE RTC_DESKTOP_DEVICE)
target_compile_options(${BINARY_NAME} PRIVATE -include cstdint)
target_compile_features(${BINARY_NAME} PRIVATE cxx_std_17)

target_include_directories(${BINARY_NAME} PRIVATE "${CMAKE_SOURCE_DIR}")
