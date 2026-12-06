cmake_minimum_required(VERSION 3.22)
project(ClashHog LANGUAGES CXX)

set(CMAKE_CXX_STANDARD 20)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_CXX_EXTENSIONS OFF)
set(CMAKE_POSITION_INDEPENDENT_CODE ON)

add_library(crh_engine STATIC
    engine/src/cards.cpp
    engine/src/config_file.cpp
    engine/src/elixir_phase.cpp
    engine/src/korean.cpp
    engine/src/hog_policy.cpp
    engine/src/opponent_model.cpp
    engine/src/play_detector.cpp)
target_include_directories(crh_engine PUBLIC engine/include)
if(CMAKE_CXX_COMPILER_ID MATCHES "Clang|GNU")
    target_compile_options(crh_engine PRIVATE -Wall -Wextra -Wpedantic)
endif()

if(ANDROID)
    # Internal module for libg.so's process. Build with the NDK toolchain, ABI arm64-v8a.
    add_library(crhelper SHARED
        android/src/entry.cpp
        android/src/bot.cpp
        android/src/battle_reader.cpp
        android/src/process_memory.cpp
        android/src/game_offsets.cpp)
    target_link_libraries(crhelper PRIVATE crh_engine log android)
    target_compile_options(crhelper PRIVATE -Wall -Wextra -fvisibility=hidden)
    target_link_options(crhelper PRIVATE -Wl,--gc-sections -Wl,-z,max-page-size=16384)
endif()
