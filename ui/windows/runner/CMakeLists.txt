cmake_minimum_required(VERSION 3.14)
project(runner LANGUAGES CXX)

add_executable(${BINARY_NAME} WIN32
  "flutter_window.cpp"
  "lae_bridge.cpp"
  "lae_hud_overlay.cpp"
  "lae_recorder.cpp"
  "lae_shm_texture.cpp"
  "main.cpp"
  "utils.cpp"
  "win32_window.cpp"
  "${FLUTTER_MANAGED_DIR}/generated_plugin_registrant.cc"
  "Runner.rc"
)

apply_standard_settings(${BINARY_NAME})

# Manifest is embedded in Runner.rc as RT_MANIFEST (1 24 "runner.exe.manifest").
target_link_options(${BINARY_NAME} PRIVATE "/MANIFEST:NO")

target_compile_definitions(${BINARY_NAME} PRIVATE "FLUTTER_VERSION=\"${FLUTTER_VERSION}\"")
target_compile_definitions(${BINARY_NAME} PRIVATE "FLUTTER_VERSION_MAJOR=${FLUTTER_VERSION_MAJOR}")
target_compile_definitions(${BINARY_NAME} PRIVATE "FLUTTER_VERSION_MINOR=${FLUTTER_VERSION_MINOR}")
target_compile_definitions(${BINARY_NAME} PRIVATE "FLUTTER_VERSION_PATCH=${FLUTTER_VERSION_PATCH}")
target_compile_definitions(${BINARY_NAME} PRIVATE "FLUTTER_VERSION_BUILD=${FLUTTER_VERSION_BUILD}")
target_compile_definitions(${BINARY_NAME} PRIVATE "NOMINMAX")

target_link_libraries(${BINARY_NAME} PRIVATE
  flutter
  flutter_wrapper_app
  flutter_wrapper_plugin
  "dwmapi.lib"
  "windowscodecs.lib"
  "ole32.lib"
  "comdlg32.lib"
  "shell32.lib"
  "mfplat.lib"
  "mfreadwrite.lib"
  "mfuuid.lib"
)

target_include_directories(${BINARY_NAME} PRIVATE
  "${CMAKE_SOURCE_DIR}"
  "${CMAKE_CURRENT_SOURCE_DIR}/../../../src/maa-ipc/include"
)

add_dependencies(${BINARY_NAME} flutter_assemble)
