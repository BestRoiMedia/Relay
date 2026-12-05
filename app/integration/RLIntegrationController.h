#pragma once

#import <Cocoa/Cocoa.h>
#include <relay/core/types.hpp>
#include <relay/bridge/registration.hpp>
#include <string>
#include <vector>

@class RLObservatoryController;

struct RLTerminalAppInfo {
    std::string bundle_id;
    std::string display_name;
    int32_t pid = 0;
};

struct RLTerminalActivationResult {
    bool activated = false;
    bool selected_exact_tab = false;
    std::string detail_message;
};

NS_ASSUME_NONNULL_BEGIN

@interface RLIntegrationController : NSObject

- (instancetype)initWithObservatory:(RLObservatoryController *)observatory;

@property (nonatomic, copy, nullable) void (^onTerminalsChanged)(const std::vector<RLTerminalAppInfo> &terminals);

- (void)start;
- (void)stop;

- (void)setActiveProjectRoot:(nullable NSString *)projectRootPath;
- (void)setObservationPaused:(BOOL)paused;
- (void)notifySelfSavedFilePath:(NSString *)filePath;

- (std::vector<RLTerminalAppInfo>)runningTerminals;
- (RLTerminalActivationResult)openTerminalForSnapshot:(const relay::core::SessionSnapshot &)snapshot;
- (void)presentConnectTerminalSheetFromWindow:(nullable NSWindow *)window;
- (void)presentTerminalRecordsSheetForSnapshot:(const relay::core::SessionSnapshot &)snapshot fromWindow:(nullable NSWindow *)window;

@end

NS_ASSUME_NONNULL_END
