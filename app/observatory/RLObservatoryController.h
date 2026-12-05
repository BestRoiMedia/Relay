#pragma once

#import <Cocoa/Cocoa.h>
#include <relay/core/types.hpp>
#include <relay/bridge/registration.hpp>
#include <string>
#include <vector>

NS_ASSUME_NONNULL_BEGIN

@interface RLObservatoryController : NSObject

@property (nonatomic, copy, nullable) void (^onOpenFileReference)(const relay::core::FileReference &ref);
@property (nonatomic, copy, nullable) void (^onOpenTerminal)(const relay::core::SessionSnapshot &snapshot);
@property (nonatomic, copy, nullable) void (^onModeChangeRequested)(relay::core::ViewMode mode);
@property (nonatomic, copy, nullable) void (^onDetachedStateChanged)(BOOL detached);
@property (nonatomic, copy, nullable) void (^onActiveSessionChanged)(const relay::core::SessionSnapshot &snapshot);

@property (nonatomic, readonly) BOOL isDetached;
@property (nonatomic, assign) BOOL keepCompanionOnTop;
@property (nonatomic, assign) BOOL showCompanionOnSessionStart;
@property (nonatomic, assign) BOOL isMainWindowOccluded;

// Views embedded in the main window
- (NSView *)workspacePaneView;
- (NSView *)fullObservatoryView;

// Fixture replay (Simulated session)
- (void)loadSimulatedFixtureAtPath:(NSString *)ndjsonPath;
- (void)stepSimulatedNextEvent;
- (void)resetSimulatedToCheckpoint;
- (void)resetSimulatedToEmpty;

// Live session ingestion (called from integration adapter on main thread; never touches editor)
- (void)upsertLiveSessionRegistration:(const relay::bridge::RunRegistration &)registration connected:(BOOL)connected;
- (void)ingestLiveEvents:(const std::vector<relay::core::EventEnvelope> &)events;
- (void)markSessionDisconnected:(NSString *)runId observedAt:(NSString *)isoTimestamp;
- (void)selectSessionWithRunId:(NSString *)runId;
- (void)selectSessionMatchingProjectRoot:(nullable NSString *)projectRootPath;
- (void)clearActiveSessionHistory;

// Detach / Redock Companion Window
- (void)detachObservatoryStealingFocus:(BOOL)stealFocus;
- (void)redockObservatory;
- (void)setActiveViewMode:(relay::core::ViewMode)mode;

// Read-only state queries (for menus, status bar, verification)
- (relay::core::SessionSnapshot)activeSnapshot;
- (std::vector<relay::core::SessionSnapshot>)allSessionSnapshots;
- (NSUInteger)animationStartCount;
- (void)resetAnimationStartCount;
- (nullable NSWindow *)companionWindow;

@end

NS_ASSUME_NONNULL_END
