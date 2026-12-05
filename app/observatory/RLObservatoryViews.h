#pragma once

#import <Cocoa/Cocoa.h>
#include <relay/core/types.hpp>
#include <string>
#include <vector>

@class RLTopologyCanvasView;

NS_ASSUME_NONNULL_BEGIN

@interface RLObservatoryPaneView : NSView

@property (nonatomic, readonly) BOOL expandedObservatory;
@property (nonatomic, readonly) RLTopologyCanvasView *topologyCanvas;

@property (nonatomic, copy, nullable) void (^onSelectActor)(const std::string &actorId);
@property (nonatomic, copy, nullable) void (^onSelectEvent)(const std::string &eventId);
@property (nonatomic, copy, nullable) void (^onSelectSession)(const std::string &runId);
@property (nonatomic, copy, nullable) void (^onOpenSourceReference)(void);
@property (nonatomic, copy, nullable) void (^onOpenTerminal)(void);
@property (nonatomic, copy, nullable) void (^onNextOrClear)(void);
@property (nonatomic, copy, nullable) void (^onDetachRequested)(void);

- (instancetype)initWithExpandedObservatory:(BOOL)expanded;
- (void)updateWithSnapshot:(const relay::core::SessionSnapshot &)snapshot
               allSessions:(const std::vector<relay::core::SessionSnapshot> &)sessions;

@end

@interface RLCompanionWindowController : NSWindowController <NSWindowDelegate>

@property (nonatomic, assign) BOOL keepOnTop;
@property (nonatomic, copy, nullable) void (^onNextOrClear)(void);
@property (nonatomic, copy, nullable) void (^onRedockRequested)(void);
@property (nonatomic, copy, nullable) void (^onKeepOnTopChanged)(BOOL keepOnTop);
@property (nonatomic, copy, nullable) void (^onDidClose)(void);

- (void)updateWithSnapshot:(const relay::core::SessionSnapshot &)snapshot;
- (void)showCompanionStealingFocus:(BOOL)stealFocus;

@end

NS_ASSUME_NONNULL_END
