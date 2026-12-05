cmake_minimum_required(VERSION 3.24)
project(Relay VERSION 1.0.0 LANGUAGES C CXX OBJCXX)

set(CMAKE_CXX_STANDARD 20)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_CXX_EXTENSIONS OFF)

set(CMAKE_OBJCXX_STANDARD 20)
set(CMAKE_OBJCXX_STANDARD_REQUIRED ON)

if(APPLE)
    set(CMAKE_OSX_DEPLOYMENT_TARGET "14.0" CACHE STRING "Minimum macOS deployment version")
    if(NOT CMAKE_OSX_ARCHITECTURES)
        set(CMAKE_OSX_ARCHITECTURES "arm64" CACHE STRING "Target macOS architecture")
    endif()
endif()

enable_testing()

add_subdirectory(third_party)
add_subdirectory(core)
add_subdirectory(documents)
add_subdirectory(syntax)
add_subdirectory(bridge)
add_subdirectory(cli)
add_subdirectory(app)
