#pragma once

#import <Cocoa/Cocoa.h>
#include <relay/core/types.hpp>
#include <relay/documents/document_store.hpp>
#include <filesystem>
#include <optional>

NS_ASSUME_NONNULL_BEGIN

extern NSNotificationName const RLRecentItemsDidChangeNotification;

@interface RLWindowStateStore : NSObject

+ (std::filesystem::path)defaultStateFilePath;

+ (void)saveStore:(const relay::documents::DocumentStore &)store
      projectRoot:(const std::optional<std::filesystem::path> &)projectRoot
         viewMode:(relay::core::ViewMode)viewMode
      windowFrame:(NSRect)windowFrame
           toPath:(const std::filesystem::path &)path;

+ (BOOL)loadStore:(relay::documents::DocumentStore &)store
      projectRoot:(std::optional<std::filesystem::path> &)outProjectRoot
         viewMode:(relay::core::ViewMode &)outViewMode
      windowFrame:(NSRect &)outWindowFrame
         fromPath:(const std::filesystem::path &)path;

+ (void)loadWindowFrame:(NSRect &)outWindowFrame
               fromPath:(const std::filesystem::path &)path;

+ (NSArray<NSString *> *)recentPaths;
+ (void)recordRecentPath:(NSString *)path;
+ (void)clearRecentPaths;

@end

NS_ASSUME_NONNULL_END
