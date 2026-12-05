#pragma once

#import <Cocoa/Cocoa.h>
#include <relay/core/types.hpp>
#include <string>
#include <vector>

NS_ASSUME_NONNULL_BEGIN

@interface RLTopologyCanvasView : NSView

@property (nonatomic, assign) BOOL expandedMode; // NO = Workspace (27pt nodes), YES = Observatory (36pt nodes)
@property (nonatomic, assign) BOOL motionSuppressed;
@property (nonatomic, readonly) NSUInteger animationStartCount;
@property (nonatomic, copy, nullable) void (^onSelectActor)(const std::string &actorId);

- (void)updateWithSnapshot:(const relay::core::SessionSnapshot &)snapshot;
- (void)triggerHandoffPulseForActor:(const std::string &)actorId;
- (void)cancelActiveAnimations;
- (void)resetAnimationStartCount;

@end

NS_ASSUME_NONNULL_END
