#pragma once

#import <Cocoa/Cocoa.h>
#include <relay/documents/document_store.hpp>
#include <relay/documents/project_tree.hpp>
#include <relay/syntax/syntax_engine.hpp>
#include <memory>

NS_ASSUME_NONNULL_BEGIN

@interface RLEditorWorkspaceView : NSView

@property (nonatomic, copy, nullable) void (^onDocumentStateChanged)(void);
@property (nonatomic, copy, nullable) void (^onRequestCloseDocument)(uint64_t documentId);
@property (nonatomic, copy, nullable) void (^onRequestSaveAs)(uint64_t documentId);

- (instancetype)initWithDocumentStore:(relay::documents::DocumentStore *)store
                          projectTree:(relay::documents::ProjectTree *)tree
                         syntaxEngine:(std::shared_ptr<relay::syntax::SyntaxEngine>)engine;

- (void)reloadActiveDocument;
- (void)refreshTabsOnly;
- (void)syncActiveEditorStateToModel;

- (void)showFindBar;
- (void)hideFindBar;
- (void)findNext;
- (void)findPrevious;

- (void)revealLine1Based:(NSUInteger)line1Based;
- (void)focusEditor;
- (void)clearUndoManagerForDocumentId:(uint64_t)documentId;

@end

NS_ASSUME_NONNULL_END
