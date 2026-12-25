cmake_minimum_required(VERSION 3.20)
project(lae_maa_ipc LANGUAGES CXX)

set(CMAKE_CXX_STANDARD 20)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_MSVC_RUNTIME_LIBRARY "MultiThreaded")

add_library(external_renderer_ipc SHARED
    src/external_renderer_ipc.cpp
)
target_include_directories(external_renderer_ipc PRIVATE
    ${CMAKE_CURRENT_SOURCE_DIR}/include
)
target_compile_definitions(external_renderer_ipc PRIVATE
    NEMUEXTERNALRENDERERIPC_EXPORTS
    WIN32_LEAN_AND_MEAN
    NOMINMAX
    UNICODE
    _UNICODE
)
target_compile_options(external_renderer_ipc PRIVATE
    /W4
)

add_executable(lae_shm_bench
    tools/shm_bench.cpp
)
target_include_directories(lae_shm_bench PRIVATE
    ${CMAKE_CURRENT_SOURCE_DIR}/include
)
target_compile_definitions(lae_shm_bench PRIVATE
    WIN32_LEAN_AND_MEAN
    NOMINMAX
    UNICODE
    _UNICODE
)
target_compile_options(lae_shm_bench PRIVATE
    /W4
)

add_executable(lae_embed_test
    tools/embed_host_test.cpp
)
target_include_directories(lae_embed_test PRIVATE
    ${CMAKE_CURRENT_SOURCE_DIR}/include
)
target_compile_definitions(lae_embed_test PRIVATE
    WIN32_LEAN_AND_MEAN
    NOMINMAX
    UNICODE
    _UNICODE
)
target_compile_options(lae_embed_test PRIVATE
    /W4
)
target_link_libraries(lae_embed_test PRIVATE
    user32.lib
    gdi32.lib
)

add_executable(MuMuManager
    tools/mumu_manager_shim.cpp
)
target_compile_options(MuMuManager PRIVATE
    /W4
)
