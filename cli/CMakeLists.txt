add_executable(relay src/relay_main.cpp)
target_link_libraries(relay PRIVATE relay_bridge relay_core)

add_executable(relay-helper src/helper_main.cpp)
target_link_libraries(relay-helper PRIVATE relay_bridge relay_core)

add_executable(relay-hook src/hook_main.cpp)
target_link_libraries(relay-hook PRIVATE relay_bridge relay_core)

add_executable(relay_cli_tests tests/cli_tests.cpp)
target_link_libraries(relay_cli_tests PRIVATE relay_bridge relay_core)
add_dependencies(relay_cli_tests relay relay-helper relay-hook)
add_test(NAME relay_cli_tests COMMAND relay_cli_tests)
set_tests_properties(relay_cli_tests PROPERTIES
    ENVIRONMENT "RELAY_CLI_BIN_DIR=$<TARGET_FILE_DIR:relay>"
)
