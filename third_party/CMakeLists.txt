add_library(nlohmann_json INTERFACE)
target_include_directories(nlohmann_json INTERFACE "${CMAKE_CURRENT_SOURCE_DIR}")

add_library(tree_sitter STATIC
    tree-sitter/src/lib.c
)
target_include_directories(tree_sitter
    PUBLIC "${CMAKE_CURRENT_SOURCE_DIR}/tree-sitter/include"
    PRIVATE "${CMAKE_CURRENT_SOURCE_DIR}/tree-sitter/src"
)
target_compile_options(tree_sitter PRIVATE -w)

add_library(tree_sitter_swift STATIC
    tree-sitter-swift/src/parser.c
    tree-sitter-swift/src/scanner.c
)
target_include_directories(tree_sitter_swift
    PRIVATE "${CMAKE_CURRENT_SOURCE_DIR}/tree-sitter-swift/src"
)
target_compile_options(tree_sitter_swift PRIVATE -w)

add_library(tree_sitter_json STATIC
    tree-sitter-json/src/parser.c
)
target_include_directories(tree_sitter_json
    PRIVATE "${CMAKE_CURRENT_SOURCE_DIR}/tree-sitter-json/src"
)
target_compile_options(tree_sitter_json PRIVATE -w)
