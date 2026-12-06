#pragma once

#import <Cocoa/Cocoa.h>
#include <relay/core/types.hpp>
#include <relay/documents/document_store.hpp>
#include <string>

@class RLObservatoryController;
@class RLIntegrationController;

NS_ASSUME_NONNULL_BEGIN

@interface RLMainWindowController : NSWindowController

@property (nonatomic, readonly) RLObservatoryController *observatoryController;
@property (nonatomic, readonly) RLIntegrationController *integrationController;
@property (nonatomic, readonly) relay::core::ViewMode currentViewMode;

- (instancetype)initWithRestoreState:(BOOL)restoreState;

- (void)setViewMode:(relay::core::ViewMode)mode;
- (void)openFileOrFolderAtPath:(NSString *)path switchToWorkspaceIfFolder:(BOOL)preferWorkspace;
- (void)openTidepoolDemo;
- (void)saveWorkspaceState;
- (BOOL)confirmCloseDirtyDocuments;
- (BOOL)captureScreenshotToPath:(NSString *)pngPath;

// Menu & Responder Actions
- (IBAction)newDocument:(nullable id)sender;
- (IBAction)openDocument:(nullable id)sender;
- (IBAction)saveDocument:(nullable id)sender;
- (IBAction)saveDocumentAs:(nullable id)sender;
- (IBAction)closeActiveTab:(nullable id)sender;
- (IBAction)performFindAction:(nullable id)sender;
- (IBAction)quickOpen:(nullable id)sender;

- (IBAction)switchToEditorMode:(nullable id)sender;
- (IBAction)switchToWorkspaceMode:(nullable id)sender;
- (IBAction)switchToObservatoryMode:(nullable id)sender;
- (IBAction)toggleDetachObservatory:(nullable id)sender;
- (IBAction)toggleKeepCompanionOnTop:(nullable id)sender;
- (IBAction)clearObservatoryHistory:(nullable id)sender;
- (IBAction)openTidepoolDemoAction:(nullable id)sender;
- (IBAction)stepSimulatedEventAction:(nullable id)sender;
- (IBAction)connectTerminalAction:(nullable id)sender;
- (IBAction)enableProjectHooksAction:(nullable id)sender;

@end

NS_ASSUME_NONNULL_END
