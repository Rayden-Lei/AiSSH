cmake_minimum_required(VERSION 3.5.0)
project(AiSSH)

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_POSITION_INDEPENDENT_CODE ON)

set(NATIVERENDER_ROOT_PATH ${CMAKE_CURRENT_SOURCE_DIR})

# HAP builds never invoke `cmake --install`. Override install() to a no-op so
# vendored CMakeLists' install(EXPORT ...) rules don't trip over inter-package
# target dependencies (libssh2 1.11.1's install(EXPORT) would otherwise demand
# mbedcrypto be in libssh2's export set, which add_subdirectory can't satisfy).
function(install)
endfunction()
function(export)
endfunction()

# ============ vendored mbedtls 3.6.2 ============
set(ENABLE_TESTING            OFF CACHE BOOL "" FORCE)
set(ENABLE_PROGRAMS           OFF CACHE BOOL "" FORCE)
set(USE_SHARED_MBEDTLS_LIBRARY OFF CACHE BOOL "" FORCE)
set(USE_STATIC_MBEDTLS_LIBRARY ON  CACHE BOOL "" FORCE)
set(MBEDTLS_FATAL_WARNINGS    OFF CACHE BOOL "" FORCE)
add_subdirectory(thirdparty/mbedtls EXCLUDE_FROM_ALL)

# ============ vendored libssh2 1.11.1 ============
# Point libssh2's FindMbedTLS at our in-tree CMake targets by name,
# so its find_library() short-circuits and uses the static targets above.
set(CRYPTO_BACKEND       mbedTLS                                                        CACHE STRING "" FORCE)
set(MBEDTLS_INCLUDE_DIR  "${CMAKE_CURRENT_SOURCE_DIR}/thirdparty/mbedtls/include"       CACHE PATH   "" FORCE)
set(MBEDCRYPTO_LIBRARY   mbedcrypto                                                     CACHE STRING "" FORCE)
set(MBEDTLS_LIBRARY      mbedtls                                                        CACHE STRING "" FORCE)
set(MBEDX509_LIBRARY     mbedx509                                                       CACHE STRING "" FORCE)
set(BUILD_SHARED_LIBS         OFF CACHE BOOL "" FORCE)
set(BUILD_STATIC_LIBS         ON  CACHE BOOL "" FORCE)
set(BUILD_EXAMPLES            OFF CACHE BOOL "" FORCE)
set(BUILD_TESTING             OFF CACHE BOOL "" FORCE)
set(ENABLE_ZLIB_COMPRESSION   OFF CACHE BOOL "" FORCE)
add_subdirectory(thirdparty/libssh2 EXCLUDE_FROM_ALL)

# ============ AiSSH native module ============
include_directories(${NATIVERENDER_ROOT_PATH}
                    ${NATIVERENDER_ROOT_PATH}/include)

add_library(sshnapi SHARED
    napi/module_init.cpp
    napi/probe_bindings.cpp
    napi/ssh_bindings.cpp
    platform/SocketPosix.cpp
    core/SshSession.cpp
)

target_include_directories(sshnapi PRIVATE
    "${CMAKE_CURRENT_SOURCE_DIR}/thirdparty/libssh2/include"
    "${CMAKE_CURRENT_SOURCE_DIR}/thirdparty/mbedtls/include"
)

target_link_libraries(sshnapi
    PUBLIC  libace_napi.z.so
    PRIVATE libssh2_static mbedtls mbedx509 mbedcrypto
)
