# bloodflow-clean: the small language model behind "Clean-up: on this computer", as a program of its own.
# packaging/mac/helper.sh and packaging/windows/helper.ps1 fetch llama.cpp at the pinned commit and build this.
cmake_minimum_required(VERSION 3.21)
project(bloodflow-clean C CXX)

set(LLAMA_SOURCE "" CACHE PATH "The unpacked llama.cpp source")
if (NOT EXISTS "${LLAMA_SOURCE}/include/llama.h")
    message(FATAL_ERROR "Set LLAMA_SOURCE to the llama.cpp source")
endif()

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_MSVC_RUNTIME_LIBRARY "MultiThreaded")
set(CMAKE_POLICY_DEFAULT_CMP0091 NEW)

# One program without libraries beside it, for any computer of its kind and not just the one it was built on.
set(BUILD_SHARED_LIBS OFF CACHE BOOL "" FORCE)
set(GGML_NATIVE OFF CACHE BOOL "" FORCE)
set(GGML_OPENMP OFF CACHE BOOL "" FORCE)
set(GGML_BLAS OFF CACHE BOOL "" FORCE)
set(GGML_LLAMAFILE OFF CACHE BOOL "" FORCE)
set(GGML_CCACHE OFF CACHE BOOL "" FORCE)
# A repacked copy of the weights would double the memory.
set(GGML_CPU_REPACK OFF CACHE BOOL "" FORCE)
if (APPLE)
    set(GGML_METAL ON CACHE BOOL "" FORCE)
    set(GGML_METAL_EMBED_LIBRARY ON CACHE BOOL "" FORCE)
endif()
set(LLAMA_BUILD_IS_DEV OFF CACHE BOOL "" FORCE)
set(LLAMA_BUILD_NUMBER 13842)
set(LLAMA_BUILD_COMMIT 627e27c6)
add_subdirectory("${LLAMA_SOURCE}" llama EXCLUDE_FROM_ALL)

# Of llama.cpp's "common" only the chat template engine is needed.
set(COMMON "${LLAMA_SOURCE}/common")
file(GLOB JINJA "${COMMON}/jinja/*.cpp")
add_executable(bloodflow-clean main.cpp model.cpp chat.cpp prepare.cpp ${JINJA} "${COMMON}/json.cpp" "${COMMON}/unicode.cpp")
target_include_directories(bloodflow-clean PRIVATE "${COMMON}")
target_link_libraries(bloodflow-clean PRIVATE llama vendor::nlohmann vendor::hash)
if (WIN32)
    target_compile_definitions(bloodflow-clean PRIVATE NOMINMAX WIN32_LEAN_AND_MEAN)
endif()
if (APPLE)
    target_link_options(bloodflow-clean PRIVATE -Wl,-dead_strip)
endif()
