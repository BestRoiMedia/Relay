#import "RLIntegrationController.h"
#import "RLObservatoryController.h"
#import "RLTheme.h"

#import <CoreServices/CoreServices.h>

#include <chrono>
#include <filesystem>
#include <memory>
#include <mutex>
#include <unordered_map>
#include <unordered_set>
#include <relay/bridge/bridge_client.hpp>
#include <relay/bridge/registration.hpp>
#include <relay/bridge/workspace_observer.hpp>
#include <relay/core/types.hpp>

namespace {

constexpr const char *kTerminalBundleID = "com.apple.Terminal";
constexpr const char *kITermBundleID = "com.googlecode.iterm2";

bool is_supported_terminal_bundle(NSString *bundleID) {
    if (!bundleID) return false;
    return [bundleID isEqualToString:@(kTerminalBundleID)] ||
           [bundleID isEqualToString:@(kITermBundleID)];
}

std::string origin_display_label(relay::core::SessionOrigin origin) {
    switch (origin) {
        case relay::core::SessionOrigin::Simulated:
            return "Simulated (Tidepool Fixture)";
        case relay::core::SessionOrigin::Live:
            return "Live (Relay Bridge)";
        case relay::core::SessionOrigin::Instrumented:
            return "Instrumented (relay emit)";
    }
    return "Unknown";
}

NSString *bundled_relay_cli_path() {
    NSString *helpers = [[NSBundle mainBundle] bundlePath];
    if (helpers.length > 0) {
        NSString *candidate = [helpers stringByAppendingPathComponent:@"Contents/Helpers/relay"];
        if ([[NSFileManager defaultManager] isExecutableFileAtPath:candidate]) {
            return candidate;
        }
    }
    return @"relay";
}

} // namespace

struct TrackedDetectedSession {
    std::string run_id;
    std::string agent_key;
    std::string display_name;
    std::string tty;
    std::string project_root;
    int64_t next_seq = 1;
    std::unordered_map<int32_t, std::string> active_children; // child_pid -> actor_id
};

struct BridgeSessionMeta {
    int32_t target_pid = 0;
    std::string project_root;
};

static void rl_fsevents_callback(ConstFSEventStreamRef streamRef,
                                 void *clientCallBackInfo,
                                 size_t numEvents,
                                 void *eventPaths,
                                 const FSEventStreamEventFlags eventFlags[],
                                 const FSEventStreamEventId eventIds[]);

@interface RLIntegrationController () {
    __weak RLObservatoryController *_observatory;
    std::unique_ptr<relay::bridge::BridgeClient> _bridgeClient;
    id _launchObserver;
    id _terminateObserver;
    BOOL _started;

    // Automatic folder-scoped AI process & FSEvents workspace observer
    dispatch_queue_t _observerQueue;
    dispatch_source_t _scanTimer;
    FSEventStreamRef _fsEventStream;
    std::string _activeProjectRoot;
    BOOL _observationPaused;
    std::mutex _stateMutex;
    std::unordered_map<int32_t, TrackedDetectedSession> _detectedSessions;
    std::unordered_map<std::string, TrackedDetectedSession> _fsWatcherSessions; // project_root -> fallback FSEvents session
    std::unordered_map<std::string, BridgeSessionMeta> _bridgeSessions;
    std::unordered_map<std::string, std::chrono::steady_clock::time_point> _recentSelfSaves;
    std::unordered_map<std::string, std::chrono::steady_clock::time_point> _recentFsEvents;
}
- (void)handleFSEventsPaths:(NSArray<NSString *> *)paths flags:(const FSEventStreamEventFlags *)flags;
@end

static void rl_fsevents_callback(ConstFSEventStreamRef streamRef,
                                 void *clientCallBackInfo,
                                 size_t numEvents,
                                 void *eventPaths,
                                 const FSEventStreamEventFlags eventFlags[],
                                 const FSEventStreamEventId eventIds[]) {
    (void)streamRef;
    (void)eventIds;
    if (!clientCallBackInfo || !eventPaths || numEvents == 0) return;
    RLIntegrationController *ctrl = (__bridge RLIntegrationController *)clientCallBackInfo;
    char **paths = reinterpret_cast<char **>(eventPaths);
    NSMutableArray<NSString *> *nsPaths = [NSMutableArray arrayWithCapacity:numEvents];
    for (size_t i = 0; i < numEvents; ++i) {
        NSString *p = paths[i] ? [NSString stringWithUTF8String:paths[i]] : nil;
        [nsPaths addObject:(p ?: @"")];
    }
    [ctrl handleFSEventsPaths:nsPaths flags:eventFlags];
}

@implementation RLIntegrationController

- (instancetype)initWithObservatory:(RLObservatoryController *)observatory {
    self = [super init];
    if (self) {
        _observatory = observatory;
    }
    return self;
}

- (void)dealloc {
    [self stop];
}

- (void)start {
    if (_started) return;
    _started = YES;

    NSNotificationCenter *wsCenter = [[NSWorkspace sharedWorkspace] notificationCenter];
    __weak RLIntegrationController *weakSelf = self;

    _launchObserver = [wsCenter addObserverForName:NSWorkspaceDidLaunchApplicationNotification
                                            object:nil
                                             queue:[NSOperationQueue mainQueue]
                                        usingBlock:^(NSNotification *note) {
        NSRunningApplication *app = note.userInfo[NSWorkspaceApplicationKey];
        if (is_supported_terminal_bundle(app.bundleIdentifier)) {
            [weakSelf notifyTerminalsChanged];
        }
    }];

    _terminateObserver = [wsCenter addObserverForName:NSWorkspaceDidTerminateApplicationNotification
                                               object:nil
                                                queue:[NSOperationQueue mainQueue]
                                           usingBlock:^(NSNotification *note) {
        NSRunningApplication *app = note.userInfo[NSWorkspaceApplicationKey];
        if (is_supported_terminal_bundle(app.bundleIdentifier)) {
            [weakSelf notifyTerminalsChanged];
        }
    }];

    [self notifyTerminalsChanged];

    void (^handleSessionUpdated)(relay::bridge::RunRegistration, BOOL) = ^(relay::bridge::RunRegistration regCopy, BOOL connected) {
        RLIntegrationController *strongSelf = weakSelf;
        if (strongSelf) {
            std::lock_guard<std::mutex> lock(strongSelf->_stateMutex);
            if (connected) {
                strongSelf->_bridgeSessions[regCopy.run_id] = BridgeSessionMeta{regCopy.target_pid, regCopy.project_root};
            } else {
                strongSelf->_bridgeSessions.erase(regCopy.run_id);
            }
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            RLIntegrationController *s = weakSelf;
            RLObservatoryController *obs = s ? s->_observatory : nil;
            if (!obs) return;
            [obs upsertLiveSessionRegistration:regCopy connected:connected];
        });
    };
    void (^handleEventsBatch)(std::vector<relay::core::EventEnvelope>) = ^(std::vector<relay::core::EventEnvelope> batchCopy) {
        dispatch_async(dispatch_get_main_queue(), ^{
            RLIntegrationController *strongSelf = weakSelf;
            RLObservatoryController *obs = strongSelf ? strongSelf->_observatory : nil;
            if (!obs || batchCopy.empty()) return;
            [obs ingestLiveEvents:batchCopy];
        });
    };
    void (^handleSessionDisconnected)(std::string, std::string) = ^(std::string runCopy, std::string tsCopy) {
        dispatch_async(dispatch_get_main_queue(), ^{
            RLIntegrationController *strongSelf = weakSelf;
            RLObservatoryController *obs = strongSelf ? strongSelf->_observatory : nil;
            if (!obs) return;
            NSString *nsRun = [NSString stringWithUTF8String:runCopy.c_str()];
            NSString *nsTs = [NSString stringWithUTF8String:tsCopy.c_str()];
            [obs markSessionDisconnected:nsRun observedAt:nsTs];
        });
    };

    relay::bridge::BridgeClient::Callbacks cbs;
    cbs.on_session_updated = [handleSessionUpdated](const relay::bridge::RunRegistration &reg, bool connected) {
        handleSessionUpdated(reg, connected ? YES : NO);
    };
    cbs.on_events_batch = [handleEventsBatch](const std::string &, const std::vector<relay::core::EventEnvelope> &events) {
        handleEventsBatch(events);
    };
    cbs.on_session_disconnected = [handleSessionDisconnected](const std::string &run_id, const std::string &observed_at) {
        handleSessionDisconnected(run_id, observed_at);
    };
    cbs.on_session_removed = [handleSessionDisconnected](const std::string &run_id) {
        handleSessionDisconnected(run_id, relay::bridge::current_iso8601_utc());
    };

    _observerQueue = dispatch_queue_create("io.relayeditor.workspace-observer",
                                           dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_UTILITY, 0));

    _bridgeClient = std::make_unique<relay::bridge::BridgeClient>(
        relay::bridge::default_runs_directory(),
        std::move(cbs));
    _bridgeClient->start();
}

- (void)stop {
    if (!_started) return;
    _started = NO;

    [self stopWorkspaceObservers];

    NSNotificationCenter *wsCenter = [[NSWorkspace sharedWorkspace] notificationCenter];
    if (_launchObserver) {
        [wsCenter removeObserver:_launchObserver];
        _launchObserver = nil;
    }
    if (_terminateObserver) {
        [wsCenter removeObserver:_terminateObserver];
        _terminateObserver = nil;
    }
    if (_bridgeClient) {
        _bridgeClient->stop();
        _bridgeClient.reset();
    }
}

#pragma mark - Automatic Folder-Scoped AI & File Observer

- (void)stopWorkspaceObservers {
    if (_scanTimer) {
        dispatch_source_cancel(_scanTimer);
        _scanTimer = nil;
    }
    if (_fsEventStream) {
        FSEventStreamStop(_fsEventStream);
        FSEventStreamInvalidate(_fsEventStream);
        FSEventStreamRelease(_fsEventStream);
        _fsEventStream = nullptr;
    }
}

- (void)startScanTimerIfNeeded {
    if (!_started || _observationPaused || _activeProjectRoot.empty() || !_observerQueue) return;
    if (_scanTimer) return;

    dispatch_source_t timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, _observerQueue);
    dispatch_source_set_timer(timer,
                              dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2 * NSEC_PER_SEC)),
                              (uint64_t)(2 * NSEC_PER_SEC),
                              (uint64_t)(250 * NSEC_PER_MSEC));
    __weak RLIntegrationController *weakSelf = self;
    dispatch_source_set_event_handler(timer, ^{
        [weakSelf scanActiveProjectOnObserverQueue];
    });
    _scanTimer = timer;
    dispatch_resume(timer);
}

- (void)startFSEventsForRoot:(const std::string &)rootPath {
    if (rootPath.empty() || !_observerQueue) return;
    NSString *nsRoot = [NSString stringWithUTF8String:rootPath.c_str()];
    if (!nsRoot) return;

    FSEventStreamContext ctx{};
    ctx.info = (__bridge void *)self;
    CFArrayRef paths = (__bridge CFArrayRef)@[nsRoot];
    FSEventStreamRef stream = FSEventStreamCreate(
        kCFAllocatorDefault,
        &rl_fsevents_callback,
        &ctx,
        paths,
        kFSEventStreamEventIdSinceNow,
        0.25,
        kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagNoDefer);
    if (stream) {
        FSEventStreamSetDispatchQueue(stream, _observerQueue);
        FSEventStreamStart(stream);
        _fsEventStream = stream;
    }
}

- (void)setActiveProjectRoot:(nullable NSString *)projectRootPath {
    std::string newRoot;
    if (projectRootPath && projectRootPath.length > 0) {
        std::error_code ec;
        auto canon = std::filesystem::weakly_canonical(std::filesystem::path(projectRootPath.UTF8String), ec);
        newRoot = ec ? std::string(projectRootPath.UTF8String) : canon.string();
    }

    if (newRoot == _activeProjectRoot) {
        if (!newRoot.empty() && _observerQueue) {
            __weak RLIntegrationController *weakSelf = self;
            dispatch_async(_observerQueue, ^{
                [weakSelf scanActiveProjectOnObserverQueue];
            });
        }
        return;
    }

    [self stopWorkspaceObservers];
    {
        std::lock_guard<std::mutex> lock(_stateMutex);
        _activeProjectRoot = newRoot;
        _recentFsEvents.clear();
    }

    if (!newRoot.empty() && _started && _observerQueue) {
        [self startFSEventsForRoot:newRoot];
        [self startScanTimerIfNeeded];
        __weak RLIntegrationController *weakSelf = self;
        dispatch_async(_observerQueue, ^{
            [weakSelf scanActiveProjectOnObserverQueue];
        });
    }
}

- (void)setObservationPaused:(BOOL)paused {
    _observationPaused = paused;
    if (paused) {
        if (_scanTimer) {
            dispatch_source_cancel(_scanTimer);
            _scanTimer = nil;
        }
    } else if (!_activeProjectRoot.empty() && _started) {
        [self startScanTimerIfNeeded];
        if (_observerQueue) {
            __weak RLIntegrationController *weakSelf = self;
            dispatch_async(_observerQueue, ^{
                [weakSelf scanActiveProjectOnObserverQueue];
            });
        }
    }
}

- (void)notifySelfSavedFilePath:(NSString *)filePath {
    if (!filePath || filePath.length == 0) return;
    std::error_code ec;
    auto canon = std::filesystem::weakly_canonical(std::filesystem::path(filePath.UTF8String), ec);
    std::string key = ec ? std::string(filePath.UTF8String) : canon.string();
    std::lock_guard<std::mutex> lock(_stateMutex);
    _recentSelfSaves[key] = std::chrono::steady_clock::now();
}

- (void)scanActiveProjectOnObserverQueue {
    std::string projectRoot;
    std::unordered_set<int32_t> bridgePids;
    {
        std::lock_guard<std::mutex> lock(_stateMutex);
        projectRoot = _activeProjectRoot;
        for (const auto &[_, meta] : _bridgeSessions) {
            if (meta.target_pid > 0) bridgePids.insert(meta.target_pid);
        }
    }
    if (projectRoot.empty()) return;

    auto agents = relay::bridge::scan_agents_in_project(projectRoot);
    const std::string nowIso = relay::bridge::current_iso8601_utc();
    const std::string projectName = std::filesystem::path(projectRoot).filename().string();

    std::unordered_set<int32_t> seenPids;
    std::vector<relay::bridge::RunRegistration> newRegistrations;
    std::vector<relay::core::EventEnvelope> batchEvents;
    std::vector<std::string> disconnectedRuns;

    {
        std::lock_guard<std::mutex> lock(_stateMutex);
        if (_activeProjectRoot != projectRoot) return;

        for (const auto &ag : agents) {
            // Skip if already tracked via explicit `relay watch` bridge
            if (bridgePids.contains(ag.pid)) continue;
            seenPids.insert(ag.pid);

            auto it = _detectedSessions.find(ag.pid);
            if (it == _detectedSessions.end()) {
                std::string runId = "detected-" + ag.agent_key + "-" + std::to_string(ag.pid);
                TrackedDetectedSession ts;
                ts.run_id = runId;
                ts.agent_key = ag.agent_key;
                ts.display_name = ag.display_name;
                ts.tty = ag.tty;
                ts.project_root = projectRoot;
                ts.next_seq = 1;

                relay::bridge::RunRegistration reg;
                reg.run_id = runId;
                reg.target_pid = ag.pid;
                reg.project_root = projectRoot;
                reg.terminal_app = "Terminal";
                reg.tty = ag.tty;
                reg.started_at = ag.started_at.empty() ? nowIso : ag.started_at;
                reg.origin = relay::core::SessionOrigin::Live;
                reg.capabilities.source_references = true;
                reg.capabilities.worker_identity = true;
                reg.capabilities.parentage = true;
                reg.capabilities.terminal_activation = true;
                reg.capabilities.provider_name = ag.display_name;
                newRegistrations.push_back(std::move(reg));

                relay::core::EventEnvelope startEv;
                startEv.v = 1;
                startEv.run_id = runId;
                startEv.event_id = "proc-start-" + std::to_string(ag.pid);
                startEv.seq = ts.next_seq++;
                startEv.observed_at = ag.started_at.empty() ? nowIso : ag.started_at;
                startEv.source = "process";
                startEv.kind = "session.started";
                startEv.actor_id = ag.display_name;
                startEv.payload = nlohmann::json{
                    {"title", ag.display_name + " in " + projectName},
                    {"project", projectName},
                    {"terminal", ag.tty},
                    {"pid", ag.pid},
                    {"evidence", "Observed running " + ag.agent_key + " (PID " + std::to_string(ag.pid) + ") in " + projectName}
                };
                batchEvents.push_back(std::move(startEv));

                auto [insIt, _] = _detectedSessions.emplace(ag.pid, std::move(ts));
                it = insIt;
            }

            // Diff active child processes for this agent
            auto &tracked = it->second;
            std::unordered_set<int32_t> currentChildPids;
            for (const auto &ch : ag.children) {
                currentChildPids.insert(ch.pid);
                if (tracked.active_children.find(ch.pid) == tracked.active_children.end()) {
                    std::string childActor = ch.command + " #" + std::to_string(ch.pid);
                    tracked.active_children[ch.pid] = childActor;

                    relay::core::EventEnvelope assignEv;
                    assignEv.v = 1;
                    assignEv.run_id = tracked.run_id;
                    assignEv.event_id = "child-start-" + std::to_string(ch.pid);
                    assignEv.seq = tracked.next_seq++;
                    assignEv.observed_at = ch.started_at.empty() ? nowIso : ch.started_at;
                    assignEv.source = "process";
                    assignEv.kind = "agent.assigned";
                    assignEv.actor_id = childActor;
                    assignEv.payload = nlohmann::json{
                        {"parentActorId", tracked.display_name},
                        {"assignment", "Running " + ch.command},
                        {"pid", ch.pid}
                    };
                    batchEvents.push_back(std::move(assignEv));

                    relay::core::EventEnvelope toolEv;
                    toolEv.v = 1;
                    toolEv.run_id = tracked.run_id;
                    toolEv.event_id = "child-tool-" + std::to_string(ch.pid);
                    toolEv.seq = tracked.next_seq++;
                    toolEv.observed_at = ch.started_at.empty() ? nowIso : ch.started_at;
                    toolEv.source = "process";
                    toolEv.kind = "tool.requested";
                    toolEv.actor_id = childActor;
                    toolEv.payload = nlohmann::json{
                        {"parentActorId", tracked.display_name},
                        {"toolName", ch.command},
                        {"callId", "pid-" + std::to_string(ch.pid)}
                    };
                    batchEvents.push_back(std::move(toolEv));
                }
            }

            // Detect exited child processes
            for (auto cit = tracked.active_children.begin(); cit != tracked.active_children.end(); ) {
                if (!currentChildPids.contains(cit->first)) {
                    relay::core::EventEnvelope doneEv;
                    doneEv.v = 1;
                    doneEv.run_id = tracked.run_id;
                    doneEv.event_id = "child-done-" + std::to_string(cit->first);
                    doneEv.seq = tracked.next_seq++;
                    doneEv.observed_at = nowIso;
                    doneEv.source = "process";
                    doneEv.kind = "tool.completed";
                    doneEv.actor_id = cit->second;
                    doneEv.payload = nlohmann::json{
                        {"parentActorId", tracked.display_name},
                        {"callId", "pid-" + std::to_string(cit->first)},
                        {"exitStatus", 0}
                    };
                    batchEvents.push_back(std::move(doneEv));
                    cit = tracked.active_children.erase(cit);
                } else {
                    ++cit;
                }
            }
        }

        // Detect exited agents in this project
        for (auto it = _detectedSessions.begin(); it != _detectedSessions.end(); ) {
            if (it->second.project_root == projectRoot && !seenPids.contains(it->first)) {
                disconnectedRuns.push_back(it->second.run_id);
                it = _detectedSessions.erase(it);
            } else {
                ++it;
            }
        }
    }

    if (newRegistrations.empty() && batchEvents.empty() && disconnectedRuns.empty()) return;

    __weak RLIntegrationController *weakSelf = self;
    dispatch_async(dispatch_get_main_queue(), ^{
        RLIntegrationController *strongSelf = weakSelf;
        RLObservatoryController *obs = strongSelf ? strongSelf->_observatory : nil;
        if (!obs) return;

        for (const auto &reg : newRegistrations) {
            [obs upsertLiveSessionRegistration:reg connected:YES];
        }
        if (!batchEvents.empty()) {
            [obs ingestLiveEvents:batchEvents];
        }
        for (const auto &rid : disconnectedRuns) {
            [obs markSessionDisconnected:[NSString stringWithUTF8String:rid.c_str()]
                              observedAt:[NSString stringWithUTF8String:nowIso.c_str()]];
        }
    });
}

- (BOOL)areProjectHooksEnabledForRoot:(NSString *)projectRoot {
    if (!projectRoot || projectRoot.length == 0) return NO;
    NSString *hooksPath = [[projectRoot stringByAppendingPathComponent:@".agents"] stringByAppendingPathComponent:@"hooks.json"];
    NSString *content = [NSString stringWithContentsOfFile:hooksPath encoding:NSUTF8StringEncoding error:nil];
    return (content && [content containsString:@"relay-observer"]);
}

- (BOOL)installProjectHooksForRoot:(NSString *)projectRoot errorMessage:(NSString * _Nullable * _Nullable)outError {
    if (!projectRoot || projectRoot.length == 0) {
        if (outError) *outError = @"No project folder is open.";
        return NO;
    }
    NSString *relayPath = bundled_relay_cli_path();
    NSTask *task = [[NSTask alloc] init];
    task.executableURL = [NSURL fileURLWithPath:relayPath];
    task.arguments = @[@"hook-install", projectRoot];
    NSPipe *errPipe = [NSPipe pipe];
    task.standardError = errPipe;
    task.standardOutput = [NSPipe pipe];

    NSError *launchErr = nil;
    if (![task launchAndReturnError:&launchErr]) {
        if (outError) *outError = launchErr.localizedDescription ?: @"Failed to run bundled relay CLI.";
        return NO;
    }
    [task waitUntilExit];
    if (task.terminationStatus != 0) {
        NSData *errData = [[errPipe fileHandleForReading] readDataToEndOfFile];
        NSString *errStr = [[NSString alloc] initWithData:errData encoding:NSUTF8StringEncoding];
        if (outError) *outError = (errStr.length > 0) ? errStr : @"hook-install exited with an error.";
        return NO;
    }
    return YES;
}

- (void)handleFSEventsPaths:(NSArray<NSString *> *)paths flags:(const FSEventStreamEventFlags *)flags {
    if (!paths || paths.count == 0) return;

    std::vector<relay::bridge::RunRegistration> newRegistrations;
    std::vector<relay::core::EventEnvelope> fsEvents;
    std::vector<std::string> modifiedFullPaths;
    const auto nowMono = std::chrono::steady_clock::now();
    const std::string nowIso = relay::bridge::current_iso8601_utc();

    {
        std::lock_guard<std::mutex> lock(_stateMutex);
        if (_activeProjectRoot.empty()) return;

        // Prune stale self-save entries (> 3s)
        for (auto it = _recentSelfSaves.begin(); it != _recentSelfSaves.end(); ) {
            if (nowMono - it->second > std::chrono::seconds(3)) {
                it = _recentSelfSaves.erase(it);
            } else {
                ++it;
            }
        }

        // First filter to genuine non-ignored, non-self-saved project files
        std::filesystem::path rootFs(_activeProjectRoot);
        struct FileHit {
            std::string full_path;
            std::string rel_path;
        };
        std::vector<FileHit> hits;

        for (NSUInteger i = 0; i < paths.count; ++i) {
            FSEventStreamEventFlags fl = flags[i];
            if ((fl & kFSEventStreamEventFlagItemIsDir) != 0) continue;
            if ((fl & (kFSEventStreamEventFlagItemCreated |
                       kFSEventStreamEventFlagItemModified |
                       kFSEventStreamEventFlagItemRenamed)) == 0) {
                continue;
            }

            NSString *rawPath = paths[i];
            if (rawPath.length == 0) continue;
            std::error_code ec;
            std::filesystem::path p(rawPath.UTF8String);
            if (!std::filesystem::is_regular_file(p, ec)) continue;

            auto canon = std::filesystem::weakly_canonical(p, ec);
            if (ec) continue;

            auto selfIt = _recentSelfSaves.find(canon.string());
            if (selfIt != _recentSelfSaves.end() &&
                (nowMono - selfIt->second) < std::chrono::milliseconds(2000)) {
                continue;
            }

            auto rel = std::filesystem::relative(canon, rootFs, ec);
            if (ec || rel.empty()) continue;
            std::string relStr = rel.generic_string();
            if (relStr.rfind("..", 0) == 0 || relay::bridge::is_ignored_workspace_relpath(relStr)) {
                continue;
            }

            auto dupIt = _recentFsEvents.find(relStr);
            if (dupIt != _recentFsEvents.end() &&
                (nowMono - dupIt->second) < std::chrono::milliseconds(600)) {
                continue;
            }
            _recentFsEvents[relStr] = nowMono;
            hits.push_back(FileHit{canon.string(), relStr});
            modifiedFullPaths.push_back(canon.string());
        }

        if (hits.empty()) return;

        // Route edits to an active detected agent in this folder if present,
        // otherwise create/use a live Workspace Watcher session so edits from any external AI/tool still appear!
        TrackedDetectedSession *targetSession = nullptr;
        for (auto &[_, sess] : _detectedSessions) {
            if (sess.project_root == _activeProjectRoot) {
                targetSession = &sess;
                break;
            }
        }

        if (!targetSession) {
            auto fsIt = _fsWatcherSessions.find(_activeProjectRoot);
            if (fsIt == _fsWatcherSessions.end()) {
                size_t rootHash = std::hash<std::string>{}(_activeProjectRoot);
                std::string runId = "workspace-fs-" + std::to_string(rootHash);
                std::string projectName = rootFs.filename().string();

                TrackedDetectedSession ts;
                ts.run_id = runId;
                ts.agent_key = "workspace";
                ts.display_name = "Workspace";
                ts.project_root = _activeProjectRoot;
                ts.next_seq = 1;

                relay::bridge::RunRegistration reg;
                reg.run_id = runId;
                reg.project_root = _activeProjectRoot;
                reg.terminal_app = "Terminal";
                reg.tty = "fsevents";
                reg.started_at = nowIso;
                reg.origin = relay::core::SessionOrigin::Live;
                reg.capabilities.source_references = true;
                reg.capabilities.terminal_activation = true;
                reg.capabilities.provider_name = "Workspace Watcher";
                newRegistrations.push_back(std::move(reg));

                relay::core::EventEnvelope startEv;
                startEv.v = 1;
                startEv.run_id = runId;
                startEv.event_id = "fs-start-" + std::to_string(rootHash);
                startEv.seq = ts.next_seq++;
                startEv.observed_at = nowIso;
                startEv.source = "fsevents";
                startEv.kind = "session.started";
                startEv.actor_id = "Workspace";
                startEv.payload = nlohmann::json{
                    {"title", projectName + " · Live file activity"},
                    {"project", projectName},
                    {"terminal", "fsevents"},
                    {"evidence", "Observed external file modifications in " + projectName}
                };
                fsEvents.push_back(std::move(startEv));

                auto [insIt, _] = _fsWatcherSessions.emplace(_activeProjectRoot, std::move(ts));
                fsIt = insIt;
            }
            targetSession = &fsIt->second;
        }

        for (const auto &hit : hits) {
            relay::core::EventEnvelope ev;
            ev.v = 1;
            ev.run_id = targetSession->run_id;
            ev.seq = targetSession->next_seq++;
            ev.event_id = "fs-" + std::to_string(ev.seq) + "-" + hit.rel_path;
            ev.observed_at = nowIso;
            ev.source = "fsevents";
            ev.kind = "file.written";
            ev.actor_id = targetSession->display_name;
            ev.payload = nlohmann::json{
                {"relativePath", hit.rel_path},
                {"changeLabel", "Modified externally"}
            };
            fsEvents.push_back(std::move(ev));
        }
    }

    if (newRegistrations.empty() && fsEvents.empty() && modifiedFullPaths.empty()) return;

    __weak RLIntegrationController *weakSelf = self;
    dispatch_async(dispatch_get_main_queue(), ^{
        RLIntegrationController *strongSelf = weakSelf;
        if (!strongSelf) return;
        RLObservatoryController *obs = strongSelf->_observatory;
        if (obs) {
            for (const auto &reg : newRegistrations) {
                [obs upsertLiveSessionRegistration:reg connected:YES];
            }
            if (!fsEvents.empty()) {
                [obs ingestLiveEvents:fsEvents];
            }
        }
        if (strongSelf.onExternalFileModified) {
            for (const auto &fp : modifiedFullPaths) {
                strongSelf.onExternalFileModified(fp);
            }
        }
    });
}

- (void)notifyTerminalsChanged {
    if (self.onTerminalsChanged) {
        self.onTerminalsChanged([self runningTerminals]);
    }
}

- (std::vector<RLTerminalAppInfo>)runningTerminals {
    std::vector<RLTerminalAppInfo> result;
    for (NSRunningApplication *app in [[NSWorkspace sharedWorkspace] runningApplications]) {
        if (!is_supported_terminal_bundle(app.bundleIdentifier)) continue;
        RLTerminalAppInfo info;
        info.bundle_id = app.bundleIdentifier ? app.bundleIdentifier.UTF8String : "";
        info.display_name = app.localizedName ? app.localizedName.UTF8String : info.bundle_id;
        info.pid = app.processIdentifier;
        result.push_back(std::move(info));
    }
    return result;
}

- (RLTerminalActivationResult)openTerminalForSnapshot:(const relay::core::SessionSnapshot &)snapshot {
    RLTerminalActivationResult result;
    result.selected_exact_tab = false;

    NSString *preferredBundle = @(kTerminalBundleID);
    if (snapshot.terminal_label.find("iTerm") != std::string::npos) {
        preferredBundle = @(kITermBundleID);
    }

    NSRunningApplication *targetApp = nil;
    for (NSRunningApplication *app in [[NSWorkspace sharedWorkspace] runningApplications]) {
        if ([app.bundleIdentifier isEqualToString:preferredBundle]) {
            targetApp = app;
            break;
        }
    }
    if (!targetApp) {
        for (NSRunningApplication *app in [[NSWorkspace sharedWorkspace] runningApplications]) {
            if (is_supported_terminal_bundle(app.bundleIdentifier)) {
                targetApp = app;
                break;
            }
        }
    }

    if (!targetApp) {
        result.activated = false;
        result.detail_message = "No supported terminal (Terminal.app or iTerm2) is currently running.";
        return result;
    }

    BOOL ok = [targetApp activateWithOptions:0];
    result.activated = ok ? true : false;
    std::string appName = targetApp.localizedName ? targetApp.localizedName.UTF8String : "Terminal";
    if (ok) {
        if (!snapshot.tty.empty()) {
            result.detail_message = "Activated " + appName +
                " (application-level only; exact tab addressing for " + snapshot.tty + " is unavailable).";
        } else {
            result.detail_message = "Activated " + appName +
                " (application-level only; exact tab addressing is unavailable).";
        }
    } else {
        result.detail_message = "Failed to activate " + appName + ".";
    }
    return result;
}

- (void)presentConnectTerminalSheetFromWindow:(nullable NSWindow *)window {
    NSString *relayPath = bundled_relay_cli_path();
    NSString *watchCmd = [NSString stringWithFormat:@"\"%@\" watch -- <your-agent-cli>", relayPath];
    NSString *hookCmd = [NSString stringWithFormat:@"\"%@\" hook-install <project-dir>", relayPath];

    auto terminals = [self runningTerminals];
    NSMutableString *termSummary = [NSMutableString string];
    if (terminals.empty()) {
        [termSummary appendString:@"No supported terminal (Terminal.app / iTerm2) detected running."];
    } else {
        for (size_t i = 0; i < terminals.size(); ++i) {
            if (i > 0) [termSummary appendString:@", "];
            [termSummary appendFormat:@"%s (pid %d)", terminals[i].display_name.c_str(), terminals[i].pid];
        }
    }

    NSAlert *alert = [[NSAlert alloc] init];
    alert.messageText = @"Connect External Terminal Session";
    alert.informativeText = [NSString stringWithFormat:
        @"Detected terminals: %@\n\n"
        @"Run this command in Terminal.app or iTerm2 to start a live observed session:\n\n"
        @"  %@\n\n"
        @"To enable tool/file hook events for a project, also run:\n"
        @"  %@",
        termSummary, watchCmd, hookCmd];
    [alert addButtonWithTitle:@"Copy Command"];
    [alert addButtonWithTitle:@"Close"];

    auto handleResponse = ^(NSModalResponse resp) {
        if (resp == NSAlertFirstButtonReturn) {
            NSPasteboard *pb = [NSPasteboard generalPasteboard];
            [pb clearContents];
            [pb setString:watchCmd forType:NSPasteboardTypeString];
        }
    };

    if (window) {
        [alert beginSheetModalForWindow:window completionHandler:handleResponse];
    } else {
        handleResponse([alert runModal]);
    }
}

- (void)presentTerminalRecordsSheetForSnapshot:(const relay::core::SessionSnapshot &)snapshot
                                    fromWindow:(nullable NSWindow *)window {
    NSRect frame = NSMakeRect(0, 0, 680, 440);
    NSWindow *sheet = [[NSWindow alloc] initWithContentRect:frame
                                                  styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskResizable
                                                    backing:NSBackingStoreBuffered
                                                      defer:NO];
    sheet.title = @"Terminal Records";
    sheet.backgroundColor = [RLTheme observatoryBackground];

    NSView *root = sheet.contentView;

    NSMutableString *headerText = [NSMutableString string];
    [headerText appendFormat:@"Origin: %s   |   Run: %s\n",
     origin_display_label(snapshot.origin).c_str(),
     snapshot.run_id.empty() ? "-" : snapshot.run_id.c_str()];
    [headerText appendFormat:@"Terminal: %s   |   TTY: %s   |   Connected: %s   |   Events: %zu",
     snapshot.terminal_label.empty() ? "-" : snapshot.terminal_label.c_str(),
     snapshot.tty.empty() ? "-" : snapshot.tty.c_str(),
     snapshot.is_connected ? "Yes" : "No",
     snapshot.events.size()];

    NSTextField *headerLabel = [NSTextField wrappingLabelWithString:headerText];
    headerLabel.font = [RLTheme uiFontOfSize:12.0 weight:NSFontWeightMedium];
    headerLabel.textColor = [RLTheme primaryText];
    headerLabel.translatesAutoresizingMaskIntoConstraints = NO;
    [root addSubview:headerLabel];

    NSScrollView *scroll = [[NSScrollView alloc] initWithFrame:NSZeroRect];
    scroll.hasVerticalScroller = YES;
    scroll.borderType = NSBezelBorder;
    scroll.translatesAutoresizingMaskIntoConstraints = NO;
    scroll.backgroundColor = [RLTheme mapBackground];

    NSTextView *textView = [[NSTextView alloc] initWithFrame:NSZeroRect];
    textView.editable = NO;
    textView.selectable = YES;
    textView.backgroundColor = [RLTheme mapBackground];
    textView.textColor = [RLTheme editorBodyText];
    textView.font = [RLTheme monoFontOfSize:11.5 weight:NSFontWeightRegular];

    NSMutableString *records = [NSMutableString string];
    if (snapshot.events.empty()) {
        [records appendString:@"No sourced records captured for this session yet.\n"];
    } else {
        for (const auto &ev : snapshot.events) {
            std::string line = "[" + std::to_string(ev.seq) + "] " +
                relay::core::sanitize_untrusted_text(ev.observed_at) + "  " +
                relay::core::sanitize_untrusted_text(ev.source) + "  " +
                relay::core::sanitize_untrusted_text(ev.kind) + "  actor=" +
                relay::core::sanitize_untrusted_text(ev.actor_id);
            if (!ev.payload.is_null() && !ev.payload.empty()) {
                line += "  " + relay::core::sanitize_untrusted_text(ev.payload.dump());
            }
            [records appendFormat:@"%s\n", line.c_str()];
        }
    }
    textView.string = records;
    scroll.documentView = textView;
    [root addSubview:scroll];

    NSButton *closeBtn = [NSButton buttonWithTitle:@"Close" target:nil action:nil];
    closeBtn.bezelStyle = NSBezelStyleRounded;
    closeBtn.translatesAutoresizingMaskIntoConstraints = NO;
    [root addSubview:closeBtn];

    [NSLayoutConstraint activateConstraints:@[
        [headerLabel.topAnchor constraintEqualToAnchor:root.topAnchor constant:14],
        [headerLabel.leadingAnchor constraintEqualToAnchor:root.leadingAnchor constant:16],
        [headerLabel.trailingAnchor constraintEqualToAnchor:root.trailingAnchor constant:-16],

        [scroll.topAnchor constraintEqualToAnchor:headerLabel.bottomAnchor constant:10],
        [scroll.leadingAnchor constraintEqualToAnchor:root.leadingAnchor constant:16],
        [scroll.trailingAnchor constraintEqualToAnchor:root.trailingAnchor constant:-16],
        [scroll.bottomAnchor constraintEqualToAnchor:closeBtn.topAnchor constant:-12],

        [closeBtn.trailingAnchor constraintEqualToAnchor:root.trailingAnchor constant:-16],
        [closeBtn.bottomAnchor constraintEqualToAnchor:root.bottomAnchor constant:-12]
    ]];

    if (window) {
        [window beginSheet:sheet completionHandler:^(NSModalResponse) {}];
        // Note: on macOS, [sheet orderOut:nil] or [window endSheet:sheet] ends the sheet.
        // We set target/action to endSheet via a small helper or sheet's parentWindow.
        closeBtn.target = self;
        closeBtn.action = @selector(closeAttachedSheet:);
    } else {
        closeBtn.target = sheet;
        closeBtn.action = @selector(performClose:);
        [sheet makeKeyAndOrderFront:nil];
    }
}

- (void)closeAttachedSheet:(id)sender {
    NSWindow *sheet = [sender isKindOfClass:[NSView class]] ? [(NSView *)sender window] : nil;
    if (!sheet) return;
    NSWindow *parent = sheet.sheetParent;
    if (parent) {
        [parent endSheet:sheet];
    } else {
        [sheet close];
    }
}

@end
