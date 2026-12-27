cmake_minimum_required(VERSION 3.16)
project(hiddify LANGUAGES CXX)

if(NOT EXISTS "${CMAKE_CURRENT_SOURCE_DIR}/../../../libs/${OHOS_ARCH}/libhdygo.so")
    message(FATAL_ERROR "Run pwsh -File tools/Build-Core.ps1 from the application root first.")
endif()

add_library(hiddify SHARED bridge.cpp owner.cpp paste.cpp)
target_compile_features(hiddify PRIVATE cxx_std_17)
target_compile_options(hiddify PRIVATE -Wall -Wextra -Werror -Wno-unused-command-line-argument)
target_link_libraries(hiddify PRIVATE libace_napi.z.so libpasteboard.so libudmf.so dl)
