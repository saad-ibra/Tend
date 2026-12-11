cmake_minimum_required(VERSION 3.18)
project(tend_ai LANGUAGES C CXX)

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_C_STANDARD 11)
set(CMAKE_C_STANDARD_REQUIRED ON)
set(CMAKE_POSITION_INDEPENDENT_CODE ON)

# Always optimize GGML / Whisper / Llama kernels (-O3) even during Debug integration tests
add_compile_options(-O3)
set(CMAKE_C_FLAGS_DEBUG "${CMAKE_C_FLAGS_DEBUG} -O3")
set(CMAKE_CXX_FLAGS_DEBUG "${CMAKE_CXX_FLAGS_DEBUG} -O3")

# Static libraries so we can bundle everything into a single self-contained libtend_ai
set(BUILD_SHARED_LIBS OFF CACHE BOOL "" FORCE)

# GGML options optimized for mobile arm64 & deterministic CPU tests
set(GGML_STATIC ON CACHE BOOL "" FORCE)
set(GGML_OPENMP OFF CACHE BOOL "" FORCE)
set(GGML_NATIVE OFF CACHE BOOL "" FORCE)
set(GGML_LLAMAFILE OFF CACHE BOOL "" FORCE)
set(GGML_METAL OFF CACHE BOOL "" FORCE)
set(GGML_CUDA OFF CACHE BOOL "" FORCE)
set(GGML_VULKAN OFF CACHE BOOL "" FORCE)
set(GGML_RPC OFF CACHE BOOL "" FORCE)
set(GGML_CCACHE OFF CACHE BOOL "" FORCE)

if (ANDROID)
    # Safe armv8.2-a+dotprod optimization for arm64-v8a
    if (CMAKE_ANDROID_ARCH_ABI STREQUAL "arm64-v8a" OR ANDROID_ABI STREQUAL "arm64-v8a")
        set(GGML_CPU_ARM_ARCH "armv8.2-a+dotprod" CACHE STRING "" FORCE)
    endif()
endif()

# llama.cpp options
set(LLAMA_BUILD_COMMON OFF CACHE BOOL "" FORCE)
set(LLAMA_BUILD_TESTS OFF CACHE BOOL "" FORCE)
set(LLAMA_BUILD_TOOLS OFF CACHE BOOL "" FORCE)
set(LLAMA_BUILD_EXAMPLES OFF CACHE BOOL "" FORCE)
set(LLAMA_BUILD_SERVER OFF CACHE BOOL "" FORCE)
set(LLAMA_BUILD_APP OFF CACHE BOOL "" FORCE)
set(LLAMA_OPENSSL OFF CACHE BOOL "" FORCE)
set(LLAMA_CURL OFF CACHE BOOL "" FORCE)
set(LLAMA_ALL_WARNINGS OFF CACHE BOOL "" FORCE)

# whisper.cpp options
set(WHISPER_BUILD_TESTS OFF CACHE BOOL "" FORCE)
set(WHISPER_BUILD_EXAMPLES OFF CACHE BOOL "" FORCE)
set(WHISPER_BUILD_SERVER OFF CACHE BOOL "" FORCE)
set(WHISPER_CURL OFF CACHE BOOL "" FORCE)
set(WHISPER_SDL2 OFF CACHE BOOL "" FORCE)
set(WHISPER_ALL_WARNINGS OFF CACHE BOOL "" FORCE)

set(TEND_THIRD_PARTY_DIR "${CMAKE_CURRENT_LIST_DIR}/../third_party")

# Build llama.cpp first (initializes ggml target shared with whisper.cpp)
add_subdirectory("${TEND_THIRD_PARTY_DIR}/llama.cpp" "${CMAKE_CURRENT_BINARY_DIR}/llama_build" EXCLUDE_FROM_ALL)

# Build whisper.cpp second (automatically reuses ggml target)
add_subdirectory("${TEND_THIRD_PARTY_DIR}/whisper.cpp" "${CMAKE_CURRENT_BINARY_DIR}/whisper_build" EXCLUDE_FROM_ALL)

add_library(tend_ai SHARED
    "${CMAKE_CURRENT_LIST_DIR}/tend_ai_common.cpp"
    "${CMAKE_CURRENT_LIST_DIR}/tend_whisper_bridge.cpp"
    "${CMAKE_CURRENT_LIST_DIR}/tend_llama_bridge.cpp"
)

target_include_directories(tend_ai PRIVATE
    "${CMAKE_CURRENT_LIST_DIR}"
    "${TEND_THIRD_PARTY_DIR}/llama.cpp/include"
    "${TEND_THIRD_PARTY_DIR}/llama.cpp/ggml/include"
    "${TEND_THIRD_PARTY_DIR}/whisper.cpp/include"
)

set_target_properties(tend_ai PROPERTIES
    C_VISIBILITY_PRESET hidden
    CXX_VISIBILITY_PRESET hidden
)

target_compile_options(tend_ai PRIVATE -O3)

target_link_libraries(tend_ai PRIVATE
    whisper
    llama
    ggml
    ggml-base
    ggml-cpu
)

if (ANDROID)
    find_library(log-lib log)
    find_library(android-lib android)
    target_link_libraries(tend_ai PRIVATE ${log-lib} ${android-lib})
endif()
