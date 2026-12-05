add_library(relay_documents STATIC
    src/document_model.cpp
    src/document_store.cpp
    src/project_tree.cpp
    src/find_engine.cpp
)
target_include_directories(relay_documents PUBLIC
    "${CMAKE_CURRENT_SOURCE_DIR}/include"
)
target_link_libraries(relay_documents PUBLIC
    relay_core
    nlohmann_json
)

add_executable(relay_documents_tests
    tests/documents_tests.cpp
)
target_link_libraries(relay_documents_tests PRIVATE
    relay_documents
)
add_test(NAME relay_documents_tests COMMAND relay_documents_tests)
