add_library(relay_syntax STATIC
    src/syntax_types.cpp
    src/utf16_mapper.cpp
    src/syntax_engine.cpp
)
target_include_directories(relay_syntax PUBLIC
    "${CMAKE_CURRENT_SOURCE_DIR}/include"
)
target_link_libraries(relay_syntax PUBLIC
    tree_sitter
    tree_sitter_swift
    tree_sitter_json
)

add_executable(relay_syntax_tests
    tests/syntax_tests.cpp
)
target_link_libraries(relay_syntax_tests PRIVATE
    relay_syntax
)
target_compile_definitions(relay_syntax_tests PRIVATE
    RELAY_SOURCE_DIR="${CMAKE_SOURCE_DIR}"
)
add_test(NAME relay_syntax_tests COMMAND relay_syntax_tests)
