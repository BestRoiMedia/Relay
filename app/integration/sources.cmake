# Owned by @integration
set(RELAY_INTEGRATION_SOURCES
    integration/RLIntegrationController.mm
)

set_source_files_properties(${RELAY_INTEGRATION_SOURCES} PROPERTIES
    COMPILE_OPTIONS "-fobjc-arc"
)
