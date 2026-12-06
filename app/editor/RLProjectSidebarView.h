#pragma once

#import <Cocoa/Cocoa.h>
#include <relay/documents/project_tree.hpp>
#include <string>
#include <vector>

NS_ASSUME_NONNULL_BEGIN

@interface RLProjectSidebarView : NSView

@property (nonatomic, copy, nullable) void (^onOpenFilePath)(const std::string &fullPath);
@property (nonatomic, copy, nullable) void (^onToggleDirectory)(const std::string &relativePath);
@property (nonatomic, copy, nullable) void (^onOpenFolderRequested)(void);
@property (nonatomic, copy, nullable) void (^onOpenTerminalRequested)(void);
@property (nonatomic, copy, nullable) void (^onEnableHooksRequested)(void);

- (void)reloadWithProjectName:(NSString *)projectName
                      entries:(const std::vector<relay::documents::ProjectEntry> &)entries
               activeFilePath:(nullable NSString *)activeFilePath;

- (void)updateSessionSourceTitle:(NSString *)title subtitle:(NSString *)subtitle;
- (void)updateHooksButtonVisible:(BOOL)visible enabled:(BOOL)hooksEnabled;

@end

NS_ASSUME_NONNULL_END
