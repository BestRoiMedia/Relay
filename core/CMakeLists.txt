add_library(relay_core STATIC
    src/types.cpp
    src/reducer.cpp
    src/fixture_replay.cpp
)
target_include_directories(relay_core PUBLIC
    "${CMAKE_CURRENT_SOURCE_DIR}/include"
)
target_link_libraries(relay_core PUBLIC nlohmann_json)
target_compile_features(relay_core PUBLIC cxx_std_20)

add_executable(relay_core_tests
    tests/core_tests.cpp
)
target_link_libraries(relay_core_tests PRIVATE relay_core)
target_compile_definitions(relay_core_tests PRIVATE
    RELAY_TIDEPOOL_FIXTURE_PATH="${CMAKE_SOURCE_DIR}/Resources/Fixtures/tidepool.ndjson"
)
add_test(NAME relay_core_tests COMMAND relay_core_tests)
