cmake_minimum_required(VERSION 3.18)
project(tend_android_native LANGUAGES C CXX)

add_subdirectory(
    "${CMAKE_CURRENT_LIST_DIR}/../../../../../native"
    "${CMAKE_CURRENT_BINARY_DIR}/tend_native_build"
)
