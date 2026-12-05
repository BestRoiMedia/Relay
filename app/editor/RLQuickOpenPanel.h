#pragma once

#import <Cocoa/Cocoa.h>
#include <relay/documents/project_tree.hpp>
#include <string>
#include <vector>

NS_ASSUME_NONNULL_BEGIN

@interface RLQuickOpenPanel : NSPanel

@property (nonatomic, copy, nullable) void (^onSelectFilePath)(const std::string &fullPath);

- (void)presentWithProjectTree:(const relay::documents::ProjectTree &)tree
                  parentWindow:(nullable NSWindow *)parentWindow;

@end

NS_ASSUME_NONNULL_END
