include(editor/sources.cmake)
include(observatory/sources.cmake)
include(integration/sources.cmake)

add_executable(Relay MACOSX_BUNDLE
    ${RELAY_EDITOR_SOURCES}
    ${RELAY_OBSERVATORY_SOURCES}
    ${RELAY_INTEGRATION_SOURCES}
)

target_include_directories(Relay PRIVATE
    "${CMAKE_CURRENT_SOURCE_DIR}/include"
    "${CMAKE_CURRENT_SOURCE_DIR}/editor"
    "${CMAKE_CURRENT_SOURCE_DIR}/observatory"
    "${CMAKE_CURRENT_SOURCE_DIR}/integration"
)

target_link_libraries(Relay PRIVATE
    relay_documents
    relay_syntax
    relay_bridge
    "-framework Cocoa"
    "-framework AppKit"
    "-framework Foundation"
    "-framework CoreServices"
    "-framework QuartzCore"
    "-framework UniformTypeIdentifiers"
)

set_target_properties(Relay PROPERTIES
    MACOSX_BUNDLE_BUNDLE_NAME "Relay"
    MACOSX_BUNDLE_ICON_FILE "Relay"
    MACOSX_BUNDLE_GUI_IDENTIFIER "io.relayeditor.Relay"
    MACOSX_BUNDLE_BUNDLE_VERSION "1"
    MACOSX_BUNDLE_SHORT_VERSION_STRING "1.0.0"
    MACOSX_BUNDLE_INFO_PLIST "${CMAKE_CURRENT_SOURCE_DIR}/resources/Info.plist.in"
)

add_dependencies(Relay relay relay-helper relay-hook)

# Copy app icon, bundled fixtures, tree-sitter queries, and CLI helpers into Relay.app
add_custom_command(TARGET Relay POST_BUILD
    COMMAND ${CMAKE_COMMAND} -E make_directory "$<TARGET_BUNDLE_CONTENT_DIR:Relay>/Resources"
    COMMAND ${CMAKE_COMMAND} -E copy_if_different
        "${CMAKE_CURRENT_SOURCE_DIR}/resources/Relay.icns"
        "$<TARGET_BUNDLE_CONTENT_DIR:Relay>/Resources/Relay.icns"
    COMMAND ${CMAKE_COMMAND} -E make_directory "$<TARGET_BUNDLE_CONTENT_DIR:Relay>/Resources/Fixtures"
    COMMAND ${CMAKE_COMMAND} -E copy_directory
        "${CMAKE_SOURCE_DIR}/Resources/Fixtures"
        "$<TARGET_BUNDLE_CONTENT_DIR:Relay>/Resources/Fixtures"
    COMMAND ${CMAKE_COMMAND} -E make_directory "$<TARGET_BUNDLE_CONTENT_DIR:Relay>/Resources/Queries/swift"
    COMMAND ${CMAKE_COMMAND} -E copy_if_different
        "${CMAKE_SOURCE_DIR}/third_party/tree-sitter-swift/queries/highlights.scm"
        "$<TARGET_BUNDLE_CONTENT_DIR:Relay>/Resources/Queries/swift/highlights.scm"
    COMMAND ${CMAKE_COMMAND} -E make_directory "$<TARGET_BUNDLE_CONTENT_DIR:Relay>/Resources/Queries/json"
    COMMAND ${CMAKE_COMMAND} -E copy_if_different
        "${CMAKE_SOURCE_DIR}/third_party/tree-sitter-json/queries/highlights.scm"
        "$<TARGET_BUNDLE_CONTENT_DIR:Relay>/Resources/Queries/json/highlights.scm"
    COMMAND ${CMAKE_COMMAND} -E make_directory "$<TARGET_BUNDLE_CONTENT_DIR:Relay>/Helpers"
    COMMAND ${CMAKE_COMMAND} -E copy_if_different "$<TARGET_FILE:relay>" "$<TARGET_BUNDLE_CONTENT_DIR:Relay>/Helpers/relay"
    COMMAND ${CMAKE_COMMAND} -E copy_if_different "$<TARGET_FILE:relay-helper>" "$<TARGET_BUNDLE_CONTENT_DIR:Relay>/Helpers/relay-helper"
    COMMAND ${CMAKE_COMMAND} -E copy_if_different "$<TARGET_FILE:relay-hook>" "$<TARGET_BUNDLE_CONTENT_DIR:Relay>/Helpers/relay-hook"
    COMMAND codesign --force --deep --sign - "$<TARGET_BUNDLE_DIR:Relay>"
)
