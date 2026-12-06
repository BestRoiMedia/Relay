#import "RLObservatoryController.h"
#import "RLObservatoryViews.h"
#import "RLTopologyCanvasView.h"

#include <relay/core/fixture_replay.hpp>
#include <relay/core/reducer.hpp>

#include <map>
#include <string>

@interface RLObservatoryController () {
    relay::core::FixtureReplay _simulatedReplay;
    BOOL _hasSimulatedFixture;
    std::map<std::string, relay::core::SessionReducer> _liveReducers;
    std::string _selectedRunId;
    std::string _activeProjectRoot;
    relay::core::ViewMode _viewMode;

    RLObservatoryPaneView *_workspacePane;
    RLObservatoryPaneView *_fullObservatoryView;
    RLCompanionWindowController *_companionController;

    BOOL _isDetached;
    BOOL _coalescePending;
    BOOL _pendingPulse;
    std::string _pendingPulseActorId;
}
@end

@implementation RLObservatoryController

- (instancetype)init {
    self = [super init];
    if (self) {
        _viewMode = relay::core::ViewMode::Workspace;
        _selectedRunId = "tidepool-01";

        [NSWorkspace.sharedWorkspace.notificationCenter
            addObserver:self
               selector:@selector(handleSystemMotionOrPowerChanged:)
                   name:NSWorkspaceAccessibilityDisplayOptionsDidChangeNotification
                 object:nil];
        [NSNotificationCenter.defaultCenter
            addObserver:self
               selector:@selector(handleSystemMotionOrPowerChanged:)
                   name:NSProcessInfoPowerStateDidChangeNotification
                 object:nil];
    }
    return self;
}

- (void)dealloc {
    [NSWorkspace.sharedWorkspace.notificationCenter removeObserver:self];
    [NSNotificationCenter.defaultCenter removeObserver:self];
}

- (BOOL)isDetached {
    return _isDetached;
}

- (void)setKeepCompanionOnTop:(BOOL)keepCompanionOnTop {
    _keepCompanionOnTop = keepCompanionOnTop;
    if (_companionController) {
        _companionController.keepOnTop = keepCompanionOnTop;
    }
}

- (void)setIsMainWindowOccluded:(BOOL)isMainWindowOccluded {
    _isMainWindowOccluded = isMainWindowOccluded;
    BOOL suppress = isMainWindowOccluded;
    _workspacePane.topologyCanvas.motionSuppressed = suppress;
    _fullObservatoryView.topologyCanvas.motionSuppressed = suppress;
    if (suppress) {
        [_workspacePane.topologyCanvas cancelActiveAnimations];
        [_fullObservatoryView.topologyCanvas cancelActiveAnimations];
    }
}

- (void)handleSystemMotionOrPowerChanged:(NSNotification *)notification {
    BOOL suppress = self.isMainWindowOccluded ||
                    NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceMotion ||
                    NSProcessInfo.processInfo.isLowPowerModeEnabled;
    if (suppress) {
        [_workspacePane.topologyCanvas cancelActiveAnimations];
        [_fullObservatoryView.topologyCanvas cancelActiveAnimations];
    }
}

- (void)wirePaneCallbacks:(RLObservatoryPaneView *)pane {
    __weak __typeof__(self) weakSelf = self;
    pane.onSelectActor = ^(const std::string &actorId) {
        [weakSelf selectActorInActiveSession:actorId];
    };
    pane.onSelectEvent = ^(const std::string &eventId) {
        [weakSelf selectEventInActiveSession:eventId];
    };
    pane.onSelectSession = ^(const std::string &runId) {
        NSString *nsId = [NSString stringWithUTF8String:runId.c_str()];
        if (nsId) [weakSelf selectSessionWithRunId:nsId];
    };
    pane.onOpenSourceReference = ^{
        auto snap = [weakSelf activeSnapshot];
        if (snap.selected_file_reference.has_value() && weakSelf.onOpenFileReference) {
            weakSelf.onOpenFileReference(*snap.selected_file_reference);
        }
    };
    pane.onOpenTerminal = ^{
        if (weakSelf.onOpenTerminal) {
            weakSelf.onOpenTerminal([weakSelf activeSnapshot]);
        }
    };
    pane.onNextOrClear = ^{
        auto snap = [weakSelf activeSnapshot];
        if (snap.origin == relay::core::SessionOrigin::Simulated) {
            [weakSelf stepSimulatedNextEvent];
        } else {
            [weakSelf clearActiveSessionHistory];
        }
    };
    pane.onDetachRequested = ^{
        [weakSelf detachObservatoryStealingFocus:YES];
    };
}

- (NSView *)workspacePaneView {
    if (!_workspacePane) {
        _workspacePane = [[RLObservatoryPaneView alloc] initWithExpandedObservatory:NO];
        _workspacePane.topologyCanvas.motionSuppressed = self.isMainWindowOccluded;
        [self wirePaneCallbacks:_workspacePane];
        [self flushUIUpdate];
    }
    return _workspacePane;
}

- (NSView *)fullObservatoryView {
    if (!_fullObservatoryView) {
        _fullObservatoryView = [[RLObservatoryPaneView alloc] initWithExpandedObservatory:YES];
        _fullObservatoryView.topologyCanvas.motionSuppressed = self.isMainWindowOccluded;
        [self wirePaneCallbacks:_fullObservatoryView];
        [self flushUIUpdate];
    }
    return _fullObservatoryView;
}

#pragma mark - Simulated Fixture Replay

- (void)loadSimulatedFixtureAtPath:(NSString *)ndjsonPath {
    if (!ndjsonPath) return;
    if (_simulatedReplay.load_from_file(ndjsonPath.UTF8String)) {
        _hasSimulatedFixture = YES;
        if (_liveReducers.empty()) {
            _selectedRunId = _simulatedReplay.current_snapshot().run_id;
        }
        [self flushUIUpdate];
    }
}

- (void)stepSimulatedNextEvent {
    if (!_hasSimulatedFixture) return;
    _simulatedReplay.step_next();
    auto snap = _simulatedReplay.current_snapshot();
    if (!snap.selected_actor_id.empty()) {
        _pendingPulse = YES;
        _pendingPulseActorId = snap.selected_actor_id;
    }
    [self flushUIUpdate];
}

- (void)resetSimulatedToCheckpoint {
    if (!_hasSimulatedFixture) return;
    _simulatedReplay.reset_to_checkpoint();
    [self flushUIUpdate];
}

- (void)resetSimulatedToEmpty {
    if (!_hasSimulatedFixture) return;
    _simulatedReplay.reset_to_empty();
    [self flushUIUpdate];
}

#pragma mark - Live Session Ingestion

- (void)upsertLiveSessionRegistration:(const relay::bridge::RunRegistration &)registration
                            connected:(BOOL)connected {
    if (registration.run_id.empty()) return;

    const bool isNew = (_liveReducers.find(registration.run_id) == _liveReducers.end());
    auto &reducer = _liveReducers[registration.run_id];
    if (isNew) {
        reducer = relay::core::SessionReducer(registration.run_id, registration.origin);
    }

    std::string projectName;
    if (!registration.project_root.empty()) {
        std::filesystem::path p(registration.project_root);
        projectName = p.filename().string();
    }
    reducer.set_session_metadata(
        projectName.empty() ? "Live Session" : projectName,
        projectName,
        registration.project_root,
        registration.terminal_app,
        registration.tty,
        registration.started_at,
        registration.origin,
        registration.capabilities);

    if (connected) {
        reducer.mark_connected();
    } else {
        reducer.mark_disconnected("");
    }

    // Switch to newly started/detected live session if currently on none, simulated, or mismatched project
    bool currentMatchesProject = false;
    if (!_activeProjectRoot.empty()) {
        auto curIt = _liveReducers.find(_selectedRunId);
        if (curIt != _liveReducers.end() && curIt->second.snapshot().project_root == _activeProjectRoot) {
            currentMatchesProject = true;
        }
    }
    bool newMatchesProject = !_activeProjectRoot.empty() && registration.project_root == _activeProjectRoot;
    bool currentIsFallbackWatcher = (_selectedRunId.rfind("workspace-fs-", 0) == 0);
    bool newIsFallbackWatcher = (registration.run_id.rfind("workspace-fs-", 0) == 0);
    if (isNew && (_selectedRunId.empty() || _selectedRunId == "tidepool-01" ||
                  _liveReducers.find(_selectedRunId) == _liveReducers.end() ||
                  (newMatchesProject && !currentMatchesProject) ||
                  (newMatchesProject && currentIsFallbackWatcher && !newIsFallbackWatcher))) {
        _selectedRunId = registration.run_id;
    }

    if (isNew && self.showCompanionOnSessionStart) {
        [self detachObservatoryStealingFocus:NO];
    }

    [self scheduleCoalescedUIUpdate];
}

- (void)ingestLiveEvents:(const std::vector<relay::core::EventEnvelope> &)events {
    std::string lastActor;
    for (const auto &ev : events) {
        if (ev.run_id.empty()) continue;
        auto it = _liveReducers.find(ev.run_id);
        if (it == _liveReducers.end()) {
            auto [inserted, _] = _liveReducers.emplace(
                ev.run_id,
                relay::core::SessionReducer(ev.run_id, relay::core::SessionOrigin::Live));
            it = inserted;
        }
        if (it->second.ingest(ev) && ev.run_id == _selectedRunId && !ev.actor_id.empty()) {
            lastActor = ev.actor_id;
        }
    }
    if (!lastActor.empty()) {
        _pendingPulse = YES;
        _pendingPulseActorId = lastActor;
    }
    [self scheduleCoalescedUIUpdate];
}

- (void)markSessionDisconnected:(NSString *)runId observedAt:(NSString *)isoTimestamp {
    if (!runId) return;
    auto it = _liveReducers.find(runId.UTF8String);
    if (it != _liveReducers.end()) {
        it->second.mark_disconnected(isoTimestamp ? isoTimestamp.UTF8String : "");
        [self scheduleCoalescedUIUpdate];
    }
}

- (void)selectSessionWithRunId:(NSString *)runId {
    if (!runId) return;
    _selectedRunId = runId.UTF8String;
    [self flushUIUpdate];
}

- (void)selectSessionMatchingProjectRoot:(nullable NSString *)projectRootPath {
    _activeProjectRoot = (projectRootPath && projectRootPath.length > 0) ? projectRootPath.UTF8String : "";
    if (!_activeProjectRoot.empty()) {
        // Prefer a connected live session whose project_root matches the opened folder
        std::string fallbackRun;
        for (const auto &[runId, reducer] : _liveReducers) {
            auto snap = reducer.snapshot();
            if (snap.project_root == _activeProjectRoot) {
                if (snap.is_connected) {
                    _selectedRunId = runId;
                    [self flushUIUpdate];
                    return;
                }
                if (fallbackRun.empty()) fallbackRun = runId;
            }
        }
        if (!fallbackRun.empty()) {
            _selectedRunId = fallbackRun;
        }
    }
    [self flushUIUpdate];
}

- (void)clearActiveSessionHistory {
    if (_selectedRunId == "tidepool-01" && _hasSimulatedFixture) {
        _simulatedReplay.clear_history();
    } else {
        auto it = _liveReducers.find(_selectedRunId);
        if (it != _liveReducers.end()) {
            it->second.clear_history();
        }
    }
    [self flushUIUpdate];
}

- (void)selectActorInActiveSession:(const std::string &)actorId {
    if (_selectedRunId == "tidepool-01" && _hasSimulatedFixture) {
        _simulatedReplay.select_actor(actorId);
    } else {
        auto it = _liveReducers.find(_selectedRunId);
        if (it != _liveReducers.end()) {
            it->second.select_actor(actorId);
        }
    }
    [self flushUIUpdate];
}

- (void)selectEventInActiveSession:(const std::string &)eventId {
    if (_selectedRunId == "tidepool-01" && _hasSimulatedFixture) {
        _simulatedReplay.select_event(eventId);
    } else {
        auto it = _liveReducers.find(_selectedRunId);
        if (it != _liveReducers.end()) {
            it->second.select_event(eventId);
        }
    }
    [self flushUIUpdate];
}

#pragma mark - Detach / Redock

- (void)ensureCompanionController {
    if (_companionController) return;
    _companionController = [[RLCompanionWindowController alloc] init];
    _companionController.keepOnTop = self.keepCompanionOnTop;

    __weak __typeof__(self) weakSelf = self;
    _companionController.onNextOrClear = ^{
        auto snap = [weakSelf activeSnapshot];
        if (snap.origin == relay::core::SessionOrigin::Simulated) {
            [weakSelf stepSimulatedNextEvent];
        } else {
            [weakSelf clearActiveSessionHistory];
        }
    };
    _companionController.onRedockRequested = ^{
        [weakSelf redockObservatory];
        if (weakSelf.onModeChangeRequested) {
            weakSelf.onModeChangeRequested(relay::core::ViewMode::Observatory);
        }
    };
    _companionController.onKeepOnTopChanged = ^(BOOL keepOnTop) {
        weakSelf.keepCompanionOnTop = keepOnTop;
    };
    _companionController.onDidClose = ^{
        __strong __typeof__(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) return;
        strongSelf->_isDetached = NO;
        if (strongSelf.onDetachedStateChanged) {
            strongSelf.onDetachedStateChanged(NO);
        }
    };
}

- (void)detachObservatoryStealingFocus:(BOOL)stealFocus {
    [self ensureCompanionController];
    _isDetached = YES;
    [_companionController updateWithSnapshot:[self activeSnapshot]];
    [_companionController showCompanionStealingFocus:stealFocus];
    if (self.onDetachedStateChanged) {
        self.onDetachedStateChanged(YES);
    }
}

- (void)redockObservatory {
    _isDetached = NO;
    if (_companionController) {
        [_companionController.window orderOut:nil];
    }
    if (self.onDetachedStateChanged) {
        self.onDetachedStateChanged(NO);
    }
}

- (void)setActiveViewMode:(relay::core::ViewMode)mode {
    _viewMode = mode;
}

#pragma mark - Coalesced UI Updates (Zero idle timers)

- (void)scheduleCoalescedUIUpdate {
    if (_coalescePending) return;
    _coalescePending = YES;
    __weak __typeof__(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(20 * NSEC_PER_MSEC)),
                   dispatch_get_main_queue(), ^{
        __strong __typeof__(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) return;
        strongSelf->_coalescePending = NO;
        [strongSelf flushUIUpdate];
    });
}

- (void)flushUIUpdate {
    auto snap = [self activeSnapshot];
    auto all = [self allSessionSnapshots];

    if (_workspacePane) {
        [_workspacePane updateWithSnapshot:snap allSessions:all];
    }
    if (_fullObservatoryView) {
        [_fullObservatoryView updateWithSnapshot:snap allSessions:all];
    }
    if (_companionController && _isDetached) {
        [_companionController updateWithSnapshot:snap];
    }

    if (_pendingPulse && !_pendingPulseActorId.empty()) {
        if (_viewMode == relay::core::ViewMode::Workspace && _workspacePane) {
            [_workspacePane.topologyCanvas triggerHandoffPulseForActor:_pendingPulseActorId];
        } else if (_viewMode == relay::core::ViewMode::Observatory && _fullObservatoryView) {
            [_fullObservatoryView.topologyCanvas triggerHandoffPulseForActor:_pendingPulseActorId];
        }
    }
    _pendingPulse = NO;
    _pendingPulseActorId.clear();

    if (self.onActiveSessionChanged) {
        self.onActiveSessionChanged(snap);
    }
}

#pragma mark - Read-only Queries

- (relay::core::SessionSnapshot)activeSnapshot {
    auto it = _liveReducers.find(_selectedRunId);
    if (it != _liveReducers.end()) {
        return it->second.snapshot();
    }
    if (_hasSimulatedFixture) {
        return _simulatedReplay.current_snapshot();
    }
    if (!_liveReducers.empty()) {
        return _liveReducers.begin()->second.snapshot();
    }
    return relay::core::SessionSnapshot{};
}

- (std::vector<relay::core::SessionSnapshot>)allSessionSnapshots {
    std::vector<relay::core::SessionSnapshot> result;
    for (const auto &[_, reducer] : _liveReducers) {
        result.push_back(reducer.snapshot());
    }
    if (_hasSimulatedFixture) {
        result.push_back(_simulatedReplay.current_snapshot());
    }
    return result;
}

- (NSUInteger)animationStartCount {
    return _workspacePane.topologyCanvas.animationStartCount +
           _fullObservatoryView.topologyCanvas.animationStartCount;
}

- (void)resetAnimationStartCount {
    [_workspacePane.topologyCanvas resetAnimationStartCount];
    [_fullObservatoryView.topologyCanvas resetAnimationStartCount];
}

- (nullable NSWindow *)companionWindow {
    return _companionController.window;
}

@end
