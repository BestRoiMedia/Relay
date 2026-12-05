# Owned by @observatory
set(RELAY_OBSERVATORY_SOURCES
    observatory/RLTheme.mm
    observatory/RLTopologyCanvasView.mm
    observatory/RLObservatoryViews.mm
    observatory/RLObservatoryController.mm
)

set_source_files_properties(${RELAY_OBSERVATORY_SOURCES} PROPERTIES
    COMPILE_FLAGS "-fobjc-arc"
)
