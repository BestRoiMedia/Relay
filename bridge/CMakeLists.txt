add_library(relay_bridge STATIC
    src/registration.cpp
    src/journal.cpp
    src/socket_server.cpp
    src/socket_client.cpp
    src/bridge_client.cpp
    src/workspace_observer.cpp
)
target_include_directories(relay_bridge PUBLIC
    "${CMAKE_CURRENT_SOURCE_DIR}/include"
)
target_link_libraries(relay_bridge PUBLIC relay_core nlohmann_json)

add_executable(relay_bridge_tests tests/bridge_tests.cpp)
target_link_libraries(relay_bridge_tests PRIVATE relay_bridge relay_core)
add_test(NAME relay_bridge_tests COMMAND relay_bridge_tests)
