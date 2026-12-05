#pragma once

#import <Cocoa/Cocoa.h>

@class RLMainWindowController;

NS_ASSUME_NONNULL_BEGIN

@interface RLAppDelegate : NSObject <NSApplicationDelegate>

@property (nonatomic, strong, readonly) RLMainWindowController *mainWindowController;

@end

NS_ASSUME_NONNULL_END
