# Owned by @editor
set(RELAY_EDITOR_SOURCES
    src/main.mm
    src/RLAppDelegate.mm
    src/RLMainWindowController.mm
    src/RLWindowStateStore.mm
    editor/RLCodeEditorView.mm
    editor/RLTabStripView.mm
    editor/RLProjectSidebarView.mm
    editor/RLFindBarView.mm
    editor/RLConflictBannerView.mm
    editor/RLQuickOpenPanel.mm
    editor/RLEditorWorkspaceView.mm
)

set_source_files_properties(${RELAY_EDITOR_SOURCES} PROPERTIES
    COMPILE_FLAGS "-fobjc-arc"
)
