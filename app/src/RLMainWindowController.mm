#import "RLMainWindowController.h"
#import "RLWindowStateStore.h"
#import "RLEditorWorkspaceView.h"
#import "RLProjectSidebarView.h"
#import "RLQuickOpenPanel.h"
#import "RLObservatoryController.h"
#import "RLIntegrationController.h"
#import "RLTheme.h"

#include <relay/core/reducer.hpp>
#include <relay/documents/project_tree.hpp>
#include <relay/syntax/syntax_engine.hpp>
#include <fstream>
#include <memory>

// Relay slanted-bar logo (three mint slanted bars)
@interface RLBrandLogoView : NSView
@end

@implementation RLBrandLogoView
- (void)drawRect:(NSRect)dirtyRect {
    [super drawRect:dirtyRect];
    [[RLTheme mintAccent] setFill];

    for (int i = 0; i < 3; ++i) {
        CGFloat x = 2.0 + i * 6.0;
        CGFloat h = 11.0 + i * 2.5;
        CGFloat y = (NSHeight(self.bounds) - h) / 2.0;
        NSBezierPath *bar = [NSBezierPath bezierPath];
        [bar moveToPoint:NSMakePoint(x, y)];
        [bar lineToPoint:NSMakePoint(x + 2.6, y)];
        [bar lineToPoint:NSMakePoint(x + 6.2, y + h)];
        [bar lineToPoint:NSMakePoint(x + 3.6, y + h)];
        [bar closePath];
        [bar fill];
    }
}
@end

// Custom graphite segmented mode switch matching Editor.png / Workspace.png
@interface RLModeSwitchView : NSView
@property (nonatomic, assign) relay::core::ViewMode selectedMode;
@property (nonatomic, copy, nullable) void (^onSelectMode)(relay::core::ViewMode mode);
@property (nonatomic, strong) NSArray<NSButton *> *buttons;
@end

@implementation RLModeSwitchView

- (instancetype)initWithFrame:(NSRect)frameRect {
    self = [super initWithFrame:frameRect];
    if (self) {
        self.wantsLayer = YES;
        self.layer.backgroundColor = [RLTheme sidebarBackground].CGColor;
        self.layer.cornerRadius = 7.0;
        self.layer.borderWidth = 1.0;
        self.layer.borderColor = [RLTheme separatorColor].CGColor;

        NSArray<NSString *> *titles = @[@"Editor", @"Workspace", @"Observatory"];
        NSMutableArray<NSButton *> *btns = [NSMutableArray array];
        NSStackView *stack = [[NSStackView alloc] initWithFrame:NSZeroRect];
        stack.orientation = NSUserInterfaceLayoutOrientationHorizontal;
        stack.spacing = 2.0;
        stack.translatesAutoresizingMaskIntoConstraints = NO;
        [self addSubview:stack];

        for (NSUInteger i = 0; i < titles.count; ++i) {
            NSButton *b = [NSButton buttonWithTitle:titles[i] target:self action:@selector(handleButton:)];
            b.tag = static_cast<NSInteger>(i);
            b.bordered = NO;
            b.wantsLayer = YES;
            b.layer.cornerRadius = 5.0;
            b.font = [RLTheme uiFontOfSize:12.0 weight:NSFontWeightMedium];
            b.translatesAutoresizingMaskIntoConstraints = NO;
            [stack addArrangedSubview:b];
            [NSLayoutConstraint activateConstraints:@[
                [b.heightAnchor constraintEqualToConstant:24.0],
                [b.widthAnchor constraintGreaterThanOrEqualToConstant:82.0]
            ]];
            [btns addObject:b];
        }
        self.buttons = btns;

        [NSLayoutConstraint activateConstraints:@[
            [stack.leadingAnchor constraintEqualToAnchor:self.leadingAnchor constant:3.0],
            [stack.trailingAnchor constraintEqualToAnchor:self.trailingAnchor constant:-3.0],
            [stack.topAnchor constraintEqualToAnchor:self.topAnchor constant:3.0],
            [stack.bottomAnchor constraintEqualToAnchor:self.bottomAnchor constant:-3.0],
        ]];
        [self updateStyles];
    }
    return self;
}

- (void)setSelectedMode:(relay::core::ViewMode)selectedMode {
    _selectedMode = selectedMode;
    [self updateStyles];
}

- (void)updateStyles {
    for (NSButton *b in self.buttons) {
        BOOL active = (b.tag == static_cast<NSInteger>(self.selectedMode));
        b.layer.backgroundColor = active ? [RLTheme separatorColor].CGColor : [NSColor clearColor].CGColor;
        NSColor *fg = active ? [RLTheme primaryText] : [RLTheme mutedText];
        NSMutableAttributedString *attr = [[NSMutableAttributedString alloc]
            initWithString:b.title
                attributes:@{
                    NSFontAttributeName: [RLTheme uiFontOfSize:12.0 weight:active ? NSFontWeightSemibold : NSFontWeightMedium],
                    NSForegroundColorAttributeName: fg
                }];
        b.attributedTitle = attr;
    }
}

- (void)handleButton:(NSButton *)sender {
    auto mode = static_cast<relay::core::ViewMode>(sender.tag);
    self.selectedMode = mode;
    if (self.onSelectMode) {
        self.onSelectMode(mode);
    }
}

@end

@interface RLMainWindowController () <NSWindowDelegate, NSSplitViewDelegate>
@property (nonatomic, strong) RLObservatoryController *observatoryController;
@property (nonatomic, strong) RLIntegrationController *integrationController;
@property (nonatomic, assign) relay::core::ViewMode currentViewMode;

@property (nonatomic, strong) NSView *topBarView;
@property (nonatomic, strong) RLModeSwitchView *modeSwitch;
@property (nonatomic, strong) NSTextField *sessionBadgeLabel;
@property (nonatomic, strong) NSView *stageContainer;
@property (nonatomic, strong) NSSplitView *splitView;
@property (nonatomic, strong) RLProjectSidebarView *sidebarView;
@property (nonatomic, strong) RLEditorWorkspaceView *editorWorkspace;
@property (nonatomic, strong) NSView *observatoryHostPane;
@property (nonatomic, strong) NSView *fullObservatoryHost;
@property (nonatomic, strong) NSView *footerBar;
@property (nonatomic, strong) NSTextField *footerBranchLabel;
@property (nonatomic, strong) NSTextField *footerModeLabel;
@property (nonatomic, strong) RLQuickOpenPanel *quickOpenPanel;
@property (nonatomic, assign) BOOL sidebarCollapsedByWidth;
@property (nonatomic, assign) BOOL pendingExternalTreeRefresh;
@end

@implementation RLMainWindowController {
    relay::documents::DocumentStore _documentStore;
    relay::documents::ProjectTree _projectTree;
    std::shared_ptr<relay::syntax::SyntaxEngine> _syntaxEngine;
}

- (instancetype)initWithRestoreState:(BOOL)restoreState {
    NSRect initialFrame = NSMakeRect(0, 0, 1440, 900);
    relay::core::ViewMode initialMode = relay::core::ViewMode::Editor;

    _syntaxEngine = std::make_shared<relay::syntax::SyntaxEngine>();
    NSString *resPath = [[NSBundle mainBundle] resourcePath];
    if (resPath) {
        _syntaxEngine->add_query_search_path(std::filesystem::path(resPath.UTF8String) / "Queries");
    }

    if (restoreState) {
        // Restore window geometry only; always launch into a clean Editor with no open project
        [RLWindowStateStore loadWindowFrame:initialFrame
                                   fromPath:[RLWindowStateStore defaultStateFilePath]];
    }

    NSWindowStyleMask mask = NSWindowStyleMaskTitled |
                             NSWindowStyleMaskClosable |
                             NSWindowStyleMaskMiniaturizable |
                             NSWindowStyleMaskResizable |
                             NSWindowStyleMaskFullSizeContentView;
    NSWindow *win = [[NSWindow alloc] initWithContentRect:initialFrame
                                                styleMask:mask
                                                  backing:NSBackingStoreBuffered
                                                    defer:NO];
    win.titleVisibility = NSWindowTitleHidden;
    win.titlebarAppearsTransparent = YES;
    win.backgroundColor = [RLTheme shellBackground];
    win.appearance = [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];
    win.minSize = NSMakeSize(720.0, 520.0);

    self = [super initWithWindow:win];
    if (self) {
        win.delegate = self;
        _currentViewMode = initialMode;

        _observatoryController = [[RLObservatoryController alloc] init];
        _integrationController = [[RLIntegrationController alloc] initWithObservatory:_observatoryController];

        [self setupUI];
        [self wireCallbacks];
        [_integrationController start];

        // Always start clean in Editor mode with an untitled tab and no loaded project
        _documentStore.create_untitled();
        [self reloadSidebar];
        [self.editorWorkspace reloadActiveDocument];
        [self setViewMode:relay::core::ViewMode::Editor];
        self.sessionBadgeLabel.stringValue = @"";
        [self updateWindowTitle];
        [self.editorWorkspace focusEditor];

        if (initialFrame.origin.x == 0 && initialFrame.origin.y == 0) {
            [win center];
        }

        [[NSNotificationCenter defaultCenter] addObserver:self
                                                 selector:@selector(handleOcclusionChanged:)
                                                     name:NSWindowDidChangeOcclusionStateNotification
                                                   object:win];
        [[NSNotificationCenter defaultCenter] addObserver:self
                                                 selector:@selector(handleWindowDidBecomeKey:)
                                                     name:NSWindowDidBecomeKeyNotification
                                                   object:win];
    }
    return self;
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [_integrationController stop];
}

- (void)setupUI {
    NSView *root = self.window.contentView;
    root.wantsLayer = YES;
    root.layer.backgroundColor = [RLTheme shellBackground].CGColor;

    // Top bar (#252B33, 44pt)
    NSView *topBar = [[NSView alloc] initWithFrame:NSZeroRect];
    topBar.wantsLayer = YES;
    topBar.layer.backgroundColor = [RLTheme titlebarBackground].CGColor;
    topBar.translatesAutoresizingMaskIntoConstraints = NO;
    [root addSubview:topBar];
    self.topBarView = topBar;

    RLBrandLogoView *logo = [[RLBrandLogoView alloc] initWithFrame:NSZeroRect];
    logo.translatesAutoresizingMaskIntoConstraints = NO;
    [topBar addSubview:logo];

    NSTextField *brandLbl = [NSTextField labelWithString:@"Relay"];
    brandLbl.font = [RLTheme uiFontOfSize:14.0 weight:NSFontWeightBold];
    brandLbl.textColor = [RLTheme primaryText];
    brandLbl.translatesAutoresizingMaskIntoConstraints = NO;
    [topBar addSubview:brandLbl];

    RLModeSwitchView *modeSw = [[RLModeSwitchView alloc] initWithFrame:NSZeroRect];
    modeSw.translatesAutoresizingMaskIntoConstraints = NO;
    modeSw.selectedMode = self.currentViewMode;
    __weak __typeof__(self) weakSelf = self;
    modeSw.onSelectMode = ^(relay::core::ViewMode mode) {
        [weakSelf setViewMode:mode];
    };
    [topBar addSubview:modeSw];
    self.modeSwitch = modeSw;

    NSTextField *sessionLbl = [NSTextField labelWithString:@"◇ Simulated session"];
    sessionLbl.font = [RLTheme uiFontOfSize:11.5 weight:NSFontWeightMedium];
    sessionLbl.textColor = [RLTheme mutedText];
    sessionLbl.translatesAutoresizingMaskIntoConstraints = NO;
    [topBar addSubview:sessionLbl];
    self.sessionBadgeLabel = sessionLbl;

    NSView *topBorder = [[NSView alloc] initWithFrame:NSZeroRect];
    topBorder.wantsLayer = YES;
    topBorder.layer.backgroundColor = [RLTheme separatorColor].CGColor;
    topBorder.translatesAutoresizingMaskIntoConstraints = NO;
    [topBar addSubview:topBorder];

    // Stage container
    NSView *stage = [[NSView alloc] initWithFrame:NSZeroRect];
    stage.translatesAutoresizingMaskIntoConstraints = NO;
    [root addSubview:stage];
    self.stageContainer = stage;

    // Split view (Sidebar + Editor + Observatory Workspace Pane)
    NSSplitView *split = [[NSSplitView alloc] initWithFrame:NSZeroRect];
    split.vertical = YES;
    split.dividerStyle = NSSplitViewDividerStyleThin;
    split.delegate = self;
    split.translatesAutoresizingMaskIntoConstraints = NO;
    [stage addSubview:split];
    self.splitView = split;

    RLProjectSidebarView *sidebar = [[RLProjectSidebarView alloc] initWithFrame:NSMakeRect(0, 0, 192, 600)];
    self.sidebarView = sidebar;

    RLEditorWorkspaceView *ed = [[RLEditorWorkspaceView alloc] initWithDocumentStore:&_documentStore
                                                                         projectTree:&_projectTree
                                                                        syntaxEngine:_syntaxEngine];
    self.editorWorkspace = ed;

    NSView *obsHost = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 320, 600)];
    obsHost.wantsLayer = YES;
    obsHost.layer.backgroundColor = [RLTheme observatoryBackground].CGColor;
    self.observatoryHostPane = obsHost;

    NSView *obsPane = [self.observatoryController workspacePaneView];
    if (obsPane) {
        obsPane.translatesAutoresizingMaskIntoConstraints = NO;
        [obsHost addSubview:obsPane];
        [NSLayoutConstraint activateConstraints:@[
            [obsPane.topAnchor constraintEqualToAnchor:obsHost.topAnchor],
            [obsPane.leadingAnchor constraintEqualToAnchor:obsHost.leadingAnchor],
            [obsPane.trailingAnchor constraintEqualToAnchor:obsHost.trailingAnchor],
            [obsPane.bottomAnchor constraintEqualToAnchor:obsHost.bottomAnchor],
        ]];
    }

    [split addArrangedSubview:sidebar];
    [split addArrangedSubview:ed];
    [split addArrangedSubview:obsHost];

    // Full Observatory Host (hidden unless in Observatory mode)
    NSView *fullHost = [[NSView alloc] initWithFrame:NSZeroRect];
    fullHost.translatesAutoresizingMaskIntoConstraints = NO;
    fullHost.hidden = YES;
    [stage addSubview:fullHost];
    self.fullObservatoryHost = fullHost;

    NSView *fullObsView = [self.observatoryController fullObservatoryView];
    if (fullObsView) {
        fullObsView.translatesAutoresizingMaskIntoConstraints = NO;
        [fullHost addSubview:fullObsView];
        [NSLayoutConstraint activateConstraints:@[
            [fullObsView.topAnchor constraintEqualToAnchor:fullHost.topAnchor],
            [fullObsView.leadingAnchor constraintEqualToAnchor:fullHost.leadingAnchor],
            [fullObsView.trailingAnchor constraintEqualToAnchor:fullHost.trailingAnchor],
            [fullObsView.bottomAnchor constraintEqualToAnchor:fullHost.bottomAnchor],
        ]];
    }

    // Footer bar (#1D242C, 26pt)
    NSView *footer = [[NSView alloc] initWithFrame:NSZeroRect];
    footer.wantsLayer = YES;
    footer.layer.backgroundColor = [RLTheme footerBackground].CGColor;
    footer.translatesAutoresizingMaskIntoConstraints = NO;
    [root addSubview:footer];
    self.footerBar = footer;

    NSView *footerBorder = [[NSView alloc] initWithFrame:NSZeroRect];
    footerBorder.wantsLayer = YES;
    footerBorder.layer.backgroundColor = [RLTheme separatorColor].CGColor;
    footerBorder.translatesAutoresizingMaskIntoConstraints = NO;
    [footer addSubview:footerBorder];

    NSTextField *branchLbl = [NSTextField labelWithString:@"⎇ main   Tidepool"];
    branchLbl.font = [RLTheme monoFontOfSize:11.0 weight:NSFontWeightRegular];
    branchLbl.textColor = [RLTheme mutedText];
    branchLbl.translatesAutoresizingMaskIntoConstraints = NO;
    [footer addSubview:branchLbl];
    self.footerBranchLabel = branchLbl;

    NSTextField *modeLbl = [NSTextField labelWithString:@"Workspace"];
    modeLbl.font = [RLTheme uiFontOfSize:11.0 weight:NSFontWeightRegular];
    modeLbl.textColor = [RLTheme mutedText];
    modeLbl.translatesAutoresizingMaskIntoConstraints = NO;
    [footer addSubview:modeLbl];
    self.footerModeLabel = modeLbl;

    [NSLayoutConstraint activateConstraints:@[
        [topBar.topAnchor constraintEqualToAnchor:root.topAnchor],
        [topBar.leadingAnchor constraintEqualToAnchor:root.leadingAnchor],
        [topBar.trailingAnchor constraintEqualToAnchor:root.trailingAnchor],
        [topBar.heightAnchor constraintEqualToConstant:44.0],

        [logo.leadingAnchor constraintEqualToAnchor:topBar.leadingAnchor constant:78.0],
        [logo.centerYAnchor constraintEqualToAnchor:topBar.centerYAnchor],
        [logo.widthAnchor constraintEqualToConstant:22.0],
        [logo.heightAnchor constraintEqualToConstant:18.0],

        [brandLbl.leadingAnchor constraintEqualToAnchor:logo.trailingAnchor constant:8.0],
        [brandLbl.centerYAnchor constraintEqualToAnchor:topBar.centerYAnchor],

        [modeSw.centerXAnchor constraintEqualToAnchor:topBar.centerXAnchor],
        [modeSw.centerYAnchor constraintEqualToAnchor:topBar.centerYAnchor],

        [sessionLbl.trailingAnchor constraintEqualToAnchor:topBar.trailingAnchor constant:-16.0],
        [sessionLbl.centerYAnchor constraintEqualToAnchor:topBar.centerYAnchor],

        [topBorder.leadingAnchor constraintEqualToAnchor:topBar.leadingAnchor],
        [topBorder.trailingAnchor constraintEqualToAnchor:topBar.trailingAnchor],
        [topBorder.bottomAnchor constraintEqualToAnchor:topBar.bottomAnchor],
        [topBorder.heightAnchor constraintEqualToConstant:1.0],

        [stage.topAnchor constraintEqualToAnchor:topBar.bottomAnchor],
        [stage.leadingAnchor constraintEqualToAnchor:root.leadingAnchor],
        [stage.trailingAnchor constraintEqualToAnchor:root.trailingAnchor],
        [stage.bottomAnchor constraintEqualToAnchor:footer.topAnchor],

        [split.topAnchor constraintEqualToAnchor:stage.topAnchor],
        [split.leadingAnchor constraintEqualToAnchor:stage.leadingAnchor],
        [split.trailingAnchor constraintEqualToAnchor:stage.trailingAnchor],
        [split.bottomAnchor constraintEqualToAnchor:stage.bottomAnchor],

        [fullHost.topAnchor constraintEqualToAnchor:stage.topAnchor],
        [fullHost.leadingAnchor constraintEqualToAnchor:stage.leadingAnchor],
        [fullHost.trailingAnchor constraintEqualToAnchor:stage.trailingAnchor],
        [fullHost.bottomAnchor constraintEqualToAnchor:stage.bottomAnchor],

        [footer.leadingAnchor constraintEqualToAnchor:root.leadingAnchor],
        [footer.trailingAnchor constraintEqualToAnchor:root.trailingAnchor],
        [footer.bottomAnchor constraintEqualToAnchor:root.bottomAnchor],
        [footer.heightAnchor constraintEqualToConstant:26.0],

        [footerBorder.topAnchor constraintEqualToAnchor:footer.topAnchor],
        [footerBorder.leadingAnchor constraintEqualToAnchor:footer.leadingAnchor],
        [footerBorder.trailingAnchor constraintEqualToAnchor:footer.trailingAnchor],
        [footerBorder.heightAnchor constraintEqualToConstant:1.0],

        [branchLbl.leadingAnchor constraintEqualToAnchor:footer.leadingAnchor constant:14.0],
        [branchLbl.centerYAnchor constraintEqualToAnchor:footer.centerYAnchor],

        [modeLbl.trailingAnchor constraintEqualToAnchor:footer.trailingAnchor constant:-14.0],
        [modeLbl.centerYAnchor constraintEqualToAnchor:footer.centerYAnchor],
    ]];

    dispatch_async(dispatch_get_main_queue(), ^{
        [self applySplitPositions];
    });
}

- (void)wireCallbacks {
    __weak __typeof__(self) weakSelf = self;

    self.sidebarView.onToggleDirectory = ^(const std::string &relPath) {
        __typeof__(self) s = weakSelf;
        if (!s) return;
        s->_projectTree.toggle_expanded(relPath);
        [s reloadSidebar];
    };
    self.sidebarView.onOpenFilePath = ^(const std::string &fullPath) {
        [weakSelf openFileOrFolderAtPath:[NSString stringWithUTF8String:fullPath.c_str()]
               switchToWorkspaceIfFolder:NO];
    };
    self.sidebarView.onOpenFolderRequested = ^{
        [weakSelf openDocument:nil];
    };
    self.sidebarView.onOpenTerminalRequested = ^{
        __typeof__(self) s = weakSelf;
        if (!s) return;
        auto snap = [s.observatoryController activeSnapshot];
        auto res = [s.integrationController openTerminalForSnapshot:snap];
        if (!res.activated) {
            [s.integrationController presentConnectTerminalSheetFromWindow:s.window];
        } else if (!res.selected_exact_tab && !res.detail_message.empty()) {
            [s.sidebarView updateSessionSourceTitle:@">_  Terminal ↗"
                                           subtitle:[NSString stringWithUTF8String:res.detail_message.c_str()]];
        }
    };
    self.sidebarView.onEnableHooksRequested = ^{
        [weakSelf enableProjectHooksAction:nil];
    };

    self.integrationController.onExternalFileModified = ^(const std::string &fullPath) {
        __typeof__(self) s = weakSelf;
        if (!s) return;
        [s checkExternalDocumentChanges];
        if (s->_projectTree.is_open() && !s.pendingExternalTreeRefresh) {
            std::filesystem::path modifiedPath(fullPath);
            bool alreadyKnown = false;
            for (const auto &entry : s->_projectTree.all_files()) {
                if (entry.full_path == modifiedPath) {
                    alreadyKnown = true;
                    break;
                }
            }
            if (!alreadyKnown) {
                s.pendingExternalTreeRefresh = YES;
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(400 * NSEC_PER_MSEC)),
                               dispatch_get_main_queue(), ^{
                    __typeof__(self) strong = weakSelf;
                    if (!strong) return;
                    strong.pendingExternalTreeRefresh = NO;
                    if (strong->_projectTree.is_open()) {
                        strong->_projectTree.refresh();
                        [strong reloadSidebar];
                    }
                });
            }
        }
    };

    self.editorWorkspace.onDocumentStateChanged = ^{
        __typeof__(self) s = weakSelf;
        if (!s) return;
        [s reloadSidebar];
        [s updateWindowTitle];
    };
    self.editorWorkspace.onRequestCloseDocument = ^(uint64_t docId) {
        [weakSelf closeDocumentWithId:docId];
    };
    self.editorWorkspace.onRequestSaveAs = ^(uint64_t docId) {
        __typeof__(self) s = weakSelf;
        if (!s) return;
        s->_documentStore.set_active_document(docId);
        [s saveDocumentAs:nil];
    };

    self.observatoryController.onOpenFileReference = ^(const relay::core::FileReference &ref) {
        __typeof__(self) s = weakSelf;
        if (!s) return;
        if (s->_projectTree.is_open()) {
            auto resolved = relay::core::resolve_safe_project_path(s->_projectTree.root(), ref.relative_path);
            if (resolved.has_value() && std::filesystem::exists(*resolved)) {
                if (s.currentViewMode == relay::core::ViewMode::Observatory) {
                    [s setViewMode:relay::core::ViewMode::Workspace];
                }
                [s openFileOrFolderAtPath:[NSString stringWithUTF8String:resolved->string().c_str()]
                switchToWorkspaceIfFolder:NO];
                if (ref.line.has_value() && *ref.line > 0) {
                    [s.editorWorkspace revealLine1Based:static_cast<NSUInteger>(*ref.line)];
                }
                return;
            }
        }
        NSAlert *alert = [[NSAlert alloc] init];
        alert.messageText = @"Referenced File Not Found";
        alert.informativeText = [NSString stringWithFormat:@"Captured path: %s\nLine: %d\nCaptured at: %s",
                                 ref.relative_path.c_str(),
                                 ref.line.value_or(1),
                                 ref.captured_at.c_str()];
        [alert addButtonWithTitle:@"OK"];
        [alert beginSheetModalForWindow:s.window completionHandler:nil];
    };

    self.observatoryController.onOpenTerminal = ^(const relay::core::SessionSnapshot &snapshot) {
        __typeof__(self) s = weakSelf;
        if (!s) return;
        auto res = [s.integrationController openTerminalForSnapshot:snapshot];
        if (!res.activated) {
            [s.integrationController presentConnectTerminalSheetFromWindow:s.window];
        }
    };

    self.observatoryController.onModeChangeRequested = ^(relay::core::ViewMode mode) {
        [weakSelf setViewMode:mode];
    };

    self.observatoryController.onDetachedStateChanged = ^(BOOL detached) {
        __typeof__(self) s = weakSelf;
        if (!s) return;
        if (detached && s.currentViewMode == relay::core::ViewMode::Workspace) {
            s.observatoryHostPane.hidden = YES;
        } else if (!detached && s.currentViewMode == relay::core::ViewMode::Workspace) {
            s.observatoryHostPane.hidden = NO;
            [s applySplitPositions];
        }
    };

    self.observatoryController.onActiveSessionChanged = ^(const relay::core::SessionSnapshot &snap) {
        __typeof__(self) s = weakSelf;
        if (!s) return;
        [s updateSessionHeaderAndSidebarForSnapshot:snap];
    };
}

- (void)updateSessionHeaderAndSidebarForSnapshot:(const relay::core::SessionSnapshot &)snap {
    if (snap.run_id.empty()) {
        self.sessionBadgeLabel.stringValue = @"";
        [self.sidebarView updateSessionSourceTitle:@">_  Terminal ↗" subtitle:@"No active session"];
        return;
    }
    if (snap.origin == relay::core::SessionOrigin::Simulated) {
        self.sessionBadgeLabel.stringValue = @"◇ Simulated session";
        self.sessionBadgeLabel.textColor = [RLTheme mutedText];
    } else if (snap.is_connected) {
        if (!snap.actors.empty() && !snap.tty.empty() && snap.tty != "fsevents") {
            self.sessionBadgeLabel.stringValue = [NSString stringWithFormat:@"● Live · %s (%s)",
                                                  snap.actors.front().actor_id.c_str(),
                                                  snap.tty.c_str()];
        } else if (!snap.actors.empty()) {
            self.sessionBadgeLabel.stringValue = [NSString stringWithFormat:@"● Live · %s",
                                                  snap.actors.front().actor_id.c_str()];
        } else {
            self.sessionBadgeLabel.stringValue = @"● Live session";
        }
        self.sessionBadgeLabel.textColor = [RLTheme mintAccent];
    } else {
        self.sessionBadgeLabel.stringValue = @"○ Disconnected";
        self.sessionBadgeLabel.textColor = [RLTheme warningColor];
    }

    NSString *term = snap.terminal_label.empty()
                         ? @">_  Terminal ↗"
                         : [NSString stringWithFormat:@">_  %s ↗", snap.terminal_label.c_str()];
    NSString *tty = @"No active session";
    if (snap.tty == "fsevents") {
        tty = @"Live file watcher";
    } else if (!snap.tty.empty()) {
        tty = [NSString stringWithUTF8String:snap.tty.c_str()];
    }
    [self.sidebarView updateSessionSourceTitle:term subtitle:tty];
}

- (void)applySplitPositions {
    CGFloat totalW = NSWidth(self.splitView.bounds);
    if (totalW <= 10.0) return;

    BOOL collapseSidebar = (totalW < 1000.0);
    self.sidebarCollapsedByWidth = collapseSidebar;
    self.sidebarView.hidden = collapseSidebar;

    if (self.currentViewMode == relay::core::ViewMode::Workspace && !self.observatoryController.isDetached) {
        if (self.observatoryHostPane.superview != self.splitView) {
            [self.splitView addArrangedSubview:self.observatoryHostPane];
        }
        self.observatoryHostPane.hidden = NO;
        CGFloat sidebarW = collapseSidebar ? 0.0 : 192.0;
        CGFloat obsW = MIN(340.0, MAX(280.0, totalW - sidebarW - 480.0));
        if (!collapseSidebar) {
            [self.splitView setPosition:sidebarW ofDividerAtIndex:0];
        }
        [self.splitView setPosition:(totalW - obsW) ofDividerAtIndex:1];
    } else {
        if (self.observatoryHostPane.superview == self.splitView) {
            [self.splitView removeArrangedSubview:self.observatoryHostPane];
            [self.observatoryHostPane removeFromSuperview];
        }
        if (!collapseSidebar) {
            [self.splitView setPosition:192.0 ofDividerAtIndex:0];
        }
    }
    [self.splitView adjustSubviews];
}

- (void)setViewMode:(relay::core::ViewMode)mode {
    [self.editorWorkspace syncActiveEditorStateToModel];
    self.currentViewMode = mode;
    self.modeSwitch.selectedMode = mode;
    [self.observatoryController setActiveViewMode:mode];

    if (mode == relay::core::ViewMode::Observatory) {
        self.splitView.hidden = YES;
        self.fullObservatoryHost.hidden = NO;
        self.footerModeLabel.stringValue = @"Observatory";
    } else {
        self.fullObservatoryHost.hidden = YES;
        self.splitView.hidden = NO;
        self.footerModeLabel.stringValue = (mode == relay::core::ViewMode::Editor) ? @"Editor" : @"Workspace";
        [self applySplitPositions];
        [self.editorWorkspace focusEditor];
    }
}

- (void)reloadSidebar {
    NSString *projName = [NSString stringWithUTF8String:_projectTree.project_name().c_str()];
    auto entries = _projectTree.visible_entries();
    NSString *activePath = nil;
    if (auto doc = _documentStore.active_document()) {
        if (doc->file_path().has_value()) {
            activePath = [NSString stringWithUTF8String:doc->file_path()->string().c_str()];
        }
    }
    [self.sidebarView reloadWithProjectName:projName entries:entries activeFilePath:activePath];
    [self updateSidebarHooksButton];
    [self updateFooterBranchAndProject];
}

- (void)updateSidebarHooksButton {
    if (!_projectTree.is_open()) {
        [self.sidebarView updateHooksButtonVisible:NO enabled:NO];
        return;
    }
    NSString *rootPath = [NSString stringWithUTF8String:_projectTree.root().string().c_str()];
    BOOL enabled = rootPath ? [self.integrationController areProjectHooksEnabledForRoot:rootPath] : NO;
    [self.sidebarView updateHooksButtonVisible:YES enabled:enabled];
}

- (void)updateFooterBranchAndProject {
    if (!_projectTree.is_open()) {
        self.footerBranchLabel.stringValue = @"No Project";
        return;
    }
    std::string proj = _projectTree.project_name();
    std::string branch;
    std::filesystem::path headPath = _projectTree.root() / ".git" / "HEAD";
    std::ifstream in(headPath);
    std::string line;
    if (std::getline(in, line)) {
        const std::string prefix = "ref: refs/heads/";
        if (line.rfind(prefix, 0) == 0) {
            branch = line.substr(prefix.size());
        }
    }
    if (!branch.empty()) {
        self.footerBranchLabel.stringValue = [NSString stringWithFormat:@"⎇ %s   %s", branch.c_str(), proj.c_str()];
    } else {
        self.footerBranchLabel.stringValue = [NSString stringWithUTF8String:proj.c_str()] ?: @"Project";
    }
}

- (void)updateWindowTitle {
    auto doc = _documentStore.active_document();
    if (!doc) {
        self.window.title = @"Relay";
        return;
    }
    self.window.title = [NSString stringWithFormat:@"Relay — %s%s",
                         doc->display_name().c_str(),
                         doc->is_dirty() ? " •" : ""];
}

- (void)closeEmptyInitialUntitledIfNeeded {
    if (_documentStore.documents().size() == 1) {
        auto only = _documentStore.documents().front();
        if (only && !only->file_path().has_value() && !only->is_dirty() && only->utf8_text().empty()) {
            _documentStore.close_document(only->id());
        }
    }
}

- (void)openFileOrFolderAtPath:(NSString *)path switchToWorkspaceIfFolder:(BOOL)preferWorkspace {
    if (!path || path.length == 0) return;
    std::filesystem::path fsPath(path.UTF8String);
    std::error_code ec;
    if (std::filesystem::is_directory(fsPath, ec)) {
        _projectTree.open_folder(fsPath);
        [RLWindowStateStore recordRecentPath:path];
        NSString *canonRoot = [NSString stringWithUTF8String:_projectTree.root().string().c_str()] ?: path;
        [self.observatoryController selectSessionMatchingProjectRoot:canonRoot];
        [self.integrationController setActiveProjectRoot:canonRoot];
        [self reloadSidebar];
        if (preferWorkspace) {
            [self setViewMode:relay::core::ViewMode::Workspace];
        }
        return;
    }

    [self.editorWorkspace syncActiveEditorStateToModel];
    uint64_t blankUntitledId = 0;
    if (_documentStore.documents().size() == 1) {
        auto only = _documentStore.documents().front();
        if (only && !only->file_path().has_value() && !only->is_dirty() && only->utf8_text().empty()) {
            blankUntitledId = only->id();
        }
    }
    auto res = _documentStore.open_file(fsPath);
    if (!res.load_result.ok) {
        NSAlert *alert = [[NSAlert alloc] init];
        alert.messageText = @"Cannot Open File";
        alert.informativeText = [NSString stringWithUTF8String:res.load_result.message.c_str()] ?: @"Unsupported or unreadable file.";
        [alert addButtonWithTitle:@"OK"];
        [alert beginSheetModalForWindow:self.window completionHandler:nil];
        return;
    }
    if (blankUntitledId != 0) {
        _documentStore.close_document(blankUntitledId);
    }

    [RLWindowStateStore recordRecentPath:path];
    [self.editorWorkspace reloadActiveDocument];
    [self reloadSidebar];
    [self updateWindowTitle];
}

- (NSString *)bundledFixturesPath {
    NSString *resPath = [[NSBundle mainBundle] resourcePath];
    if (resPath) {
        NSString *p = [resPath stringByAppendingPathComponent:@"Fixtures"];
        if ([[NSFileManager defaultManager] fileExistsAtPath:p]) {
            return p;
        }
    }
    return [[NSFileManager defaultManager].currentDirectoryPath stringByAppendingPathComponent:@"Resources/Fixtures"];
}

- (void)openTidepoolDemo {
    NSString *fixtures = [self bundledFixturesPath];
    NSString *tidepoolDir = [fixtures stringByAppendingPathComponent:@"Tidepool"];
    NSString *ndjson = [fixtures stringByAppendingPathComponent:@"tidepool.ndjson"];

    if ([[NSFileManager defaultManager] fileExistsAtPath:tidepoolDir]) {
        [self closeEmptyInitialUntitledIfNeeded];
        _projectTree.open_folder(tidepoolDir.UTF8String);
        NSString *timeline = [tidepoolDir stringByAppendingPathComponent:@"Sources/Timeline.swift"];
        NSString *eventsJson = [tidepoolDir stringByAppendingPathComponent:@"Fixtures/events.json"];
        _documentStore.open_file(timeline.UTF8String);
        _documentStore.open_file(eventsJson.UTF8String);
        if (auto tl = _documentStore.find_by_path(timeline.UTF8String)) {
            _documentStore.set_active_document(tl->id());
        }
    }

    if ([[NSFileManager defaultManager] fileExistsAtPath:ndjson]) {
        [self.observatoryController loadSimulatedFixtureAtPath:ndjson];
        [self.observatoryController resetSimulatedToCheckpoint];
        [self updateSessionHeaderAndSidebarForSnapshot:[self.observatoryController activeSnapshot]];
    }

    [self reloadSidebar];
    [self.editorWorkspace reloadActiveDocument];
    [self updateWindowTitle];
    [self setViewMode:relay::core::ViewMode::Workspace];
}

- (void)saveWorkspaceState {
    [self.editorWorkspace syncActiveEditorStateToModel];
    std::optional<std::filesystem::path> root;
    if (_projectTree.is_open()) {
        root = _projectTree.root();
    }
    [RLWindowStateStore saveStore:_documentStore
                      projectRoot:root
                         viewMode:self.currentViewMode
                      windowFrame:self.window.frame
                           toPath:[RLWindowStateStore defaultStateFilePath]];
}

- (BOOL)closeDocumentWithId:(uint64_t)docId {
    auto doc = _documentStore.find_by_id(docId);
    if (!doc) return YES;

    if (doc->is_dirty()) {
        NSAlert *alert = [[NSAlert alloc] init];
        alert.messageText = [NSString stringWithFormat:@"Do you want to save the changes made to “%s”?",
                             doc->display_name().c_str()];
        alert.informativeText = @"Your changes will be lost if you don’t save them.";
        [alert addButtonWithTitle:@"Save"];
        [alert addButtonWithTitle:@"Cancel"];
        [alert addButtonWithTitle:@"Don’t Save"];

        NSModalResponse resp = [alert runModal];
        if (resp == NSAlertSecondButtonReturn) {
            return NO;
        }
        if (resp == NSAlertFirstButtonReturn) {
            _documentStore.set_active_document(docId);
            [self saveDocument:nil];
            if (doc->is_dirty()) return NO;
        }
    }

    [self.editorWorkspace clearUndoManagerForDocumentId:docId];
    _documentStore.close_document(docId);
    if (_documentStore.documents().empty()) {
        _documentStore.create_untitled();
    }
    [self.editorWorkspace reloadActiveDocument];
    [self reloadSidebar];
    [self updateWindowTitle];
    return YES;
}

- (BOOL)confirmCloseDirtyDocuments {
    auto docs = _documentStore.documents();
    for (const auto &doc : docs) {
        if (doc->is_dirty()) {
            _documentStore.set_active_document(doc->id());
            [self.editorWorkspace reloadActiveDocument];
            if (![self closeDocumentWithId:doc->id()]) {
                return NO;
            }
        }
    }
    return YES;
}

- (BOOL)captureScreenshotToPath:(NSString *)pngPath {
    NSView *content = self.window.contentView;
    [content layoutSubtreeIfNeeded];
    NSBitmapImageRep *rep = [content bitmapImageRepForCachingDisplayInRect:content.bounds];
    if (!rep) return NO;
    [content cacheDisplayInRect:content.bounds toBitmapImageRep:rep];
    NSData *png = [rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
    if (!png) return NO;
    return [png writeToFile:pngPath atomically:YES];
}

#pragma mark - Notifications & Delegates

- (void)handleOcclusionChanged:(NSNotification *)note {
    (void)note;
    BOOL occluded = ((self.window.occlusionState & NSWindowOcclusionStateVisible) == 0);
    self.observatoryController.isMainWindowOccluded = occluded;
    [self.integrationController setObservationPaused:occluded];
}

- (void)checkExternalDocumentChanges {
    auto changes = _documentStore.check_all_external_changes();
    if (!changes.empty()) {
        uint64_t activeId = _documentStore.active_document_id();
        BOOL activeChanged = NO;
        for (const auto &ev : changes) {
            if (ev.document_id == activeId) {
                activeChanged = YES;
                break;
            }
        }
        if (activeChanged) {
            [self.editorWorkspace reloadActiveDocument];
        } else {
            [self.editorWorkspace refreshTabsOnly];
        }
        [self updateWindowTitle];
    }
}

- (void)handleWindowDidBecomeKey:(NSNotification *)note {
    (void)note;
    [self checkExternalDocumentChanges];
}

- (void)windowDidResize:(NSNotification *)notification {
    (void)notification;
    if (self.currentViewMode != relay::core::ViewMode::Observatory) {
        [self applySplitPositions];
    }
}

- (BOOL)windowShouldClose:(NSWindow *)sender {
    (void)sender;
    if (![self confirmCloseDirtyDocuments]) {
        return NO;
    }
    [self saveWorkspaceState];
    return YES;
}

- (CGFloat)splitView:(NSSplitView *)splitView constrainMinCoordinate:(CGFloat)proposedMinimumPosition ofSubviewAt:(NSInteger)dividerIndex {
    (void)splitView;
    if (dividerIndex == 0) return 150.0;
    return 192.0 + 480.0;
}

- (CGFloat)splitView:(NSSplitView *)splitView constrainMaxCoordinate:(CGFloat)proposedMaximumPosition ofSubviewAt:(NSInteger)dividerIndex {
    CGFloat w = NSWidth(splitView.bounds);
    if (dividerIndex == 0) return MIN(320.0, w - 480.0);
    return w - 260.0;
}

#pragma mark - Actions

- (IBAction)newDocument:(id)sender {
    (void)sender;
    [self.editorWorkspace syncActiveEditorStateToModel];
    _documentStore.create_untitled();
    [self.editorWorkspace reloadActiveDocument];
    [self updateWindowTitle];
    if (self.currentViewMode == relay::core::ViewMode::Observatory) {
        [self setViewMode:relay::core::ViewMode::Editor];
    }
}

- (IBAction)openDocument:(id)sender {
    (void)sender;
    NSOpenPanel *panel = [NSOpenPanel openPanel];
    panel.canChooseFiles = YES;
    panel.canChooseDirectories = YES;
    panel.allowsMultipleSelection = NO;
    [panel beginSheetModalForWindow:self.window completionHandler:^(NSModalResponse result) {
        if (result == NSModalResponseOK && panel.URL.path) {
            [self openFileOrFolderAtPath:panel.URL.path switchToWorkspaceIfFolder:NO];
        }
    }];
}

- (IBAction)saveDocument:(id)sender {
    (void)sender;
    auto doc = _documentStore.active_document();
    if (!doc) return;
    if (!doc->file_path().has_value()) {
        [self saveDocumentAs:sender];
        return;
    }
    if (doc->file_path().has_value()) {
        [self.integrationController notifySelfSavedFilePath:[NSString stringWithUTF8String:doc->file_path()->string().c_str()]];
    }
    auto res = doc->save(false);
    if (!res.ok) {
        if (res.conflict_detected) {
            [self.editorWorkspace reloadActiveDocument];
        } else {
            NSAlert *alert = [[NSAlert alloc] init];
            alert.messageText = @"Unable to Save File";
            alert.informativeText = [NSString stringWithUTF8String:res.message.c_str()] ?: @"Save failed.";
            [alert addButtonWithTitle:@"OK"];
            [alert beginSheetModalForWindow:self.window completionHandler:nil];
        }
        return;
    }
    [self.editorWorkspace refreshTabsOnly];
    [self updateWindowTitle];
}

- (IBAction)saveDocumentAs:(id)sender {
    (void)sender;
    auto doc = _documentStore.active_document();
    if (!doc) return;

    NSSavePanel *panel = [NSSavePanel savePanel];
    panel.nameFieldStringValue = [NSString stringWithUTF8String:doc->display_name().c_str()];
    [panel beginSheetModalForWindow:self.window completionHandler:^(NSModalResponse result) {
        if (result == NSModalResponseOK && panel.URL.path) {
            auto res = doc->save_as(panel.URL.path.UTF8String, true);
            if (!res.ok) {
                NSAlert *alert = [[NSAlert alloc] init];
                alert.messageText = @"Unable to Save File";
                alert.informativeText = [NSString stringWithUTF8String:res.message.c_str()] ?: @"Save failed.";
                [alert addButtonWithTitle:@"OK"];
                [alert beginSheetModalForWindow:self.window completionHandler:nil];
                return;
            }
            if (self->_projectTree.is_open()) {
                self->_projectTree.refresh();
                [self reloadSidebar];
            }
            [self.editorWorkspace reloadActiveDocument];
            [self updateWindowTitle];
        }
    }];
}

- (IBAction)closeActiveTab:(id)sender {
    (void)sender;
    if (auto doc = _documentStore.active_document()) {
        [self closeDocumentWithId:doc->id()];
    }
}

- (IBAction)performFindAction:(id)sender {
    (void)sender;
    if (self.currentViewMode == relay::core::ViewMode::Observatory) {
        [self setViewMode:relay::core::ViewMode::Workspace];
    }
    [self.editorWorkspace showFindBar];
}

- (IBAction)quickOpen:(id)sender {
    (void)sender;
    if (!_projectTree.is_open()) return;
    if (!self.quickOpenPanel) {
        self.quickOpenPanel = [[RLQuickOpenPanel alloc] init];
        __weak __typeof__(self) weakSelf = self;
        self.quickOpenPanel.onSelectFilePath = ^(const std::string &fullPath) {
            [weakSelf openFileOrFolderAtPath:[NSString stringWithUTF8String:fullPath.c_str()]
                   switchToWorkspaceIfFolder:NO];
        };
    }
    [self.quickOpenPanel presentWithProjectTree:_projectTree parentWindow:self.window];
}

- (IBAction)switchToEditorMode:(id)sender { (void)sender; [self setViewMode:relay::core::ViewMode::Editor]; }
- (IBAction)switchToWorkspaceMode:(id)sender { (void)sender; [self setViewMode:relay::core::ViewMode::Workspace]; }
- (IBAction)switchToObservatoryMode:(id)sender { (void)sender; [self setViewMode:relay::core::ViewMode::Observatory]; }

- (IBAction)toggleDetachObservatory:(id)sender {
    (void)sender;
    if (self.observatoryController.isDetached) {
        [self.observatoryController redockObservatory];
    } else {
        [self.observatoryController detachObservatoryStealingFocus:YES];
    }
}

- (IBAction)toggleKeepCompanionOnTop:(id)sender {
    (void)sender;
    self.observatoryController.keepCompanionOnTop = !self.observatoryController.keepCompanionOnTop;
}

- (IBAction)clearObservatoryHistory:(id)sender {
    (void)sender;
    [self.observatoryController clearActiveSessionHistory];
}

- (IBAction)openTidepoolDemoAction:(id)sender {
    (void)sender;
    [self openTidepoolDemo];
}

- (IBAction)stepSimulatedEventAction:(id)sender {
    (void)sender;
    [self.observatoryController stepSimulatedNextEvent];
}

- (IBAction)connectTerminalAction:(id)sender {
    (void)sender;
    [self.integrationController presentConnectTerminalSheetFromWindow:self.window];
}

- (IBAction)enableProjectHooksAction:(nullable id)sender {
    (void)sender;
    if (!_projectTree.is_open()) {
        NSAlert *alert = [[NSAlert alloc] init];
        alert.messageText = @"Open a Project Folder First";
        alert.informativeText = @"Open a project folder (⌘O) before enabling Relay project hooks.";
        [alert addButtonWithTitle:@"OK"];
        [alert beginSheetModalForWindow:self.window completionHandler:nil];
        return;
    }

    NSString *rootPath = [NSString stringWithUTF8String:_projectTree.root().string().c_str()];
    NSString *err = nil;
    BOOL ok = [self.integrationController installProjectHooksForRoot:rootPath errorMessage:&err];
    [self updateSidebarHooksButton];

    NSAlert *alert = [[NSAlert alloc] init];
    if (ok) {
        alert.messageText = @"Project Hooks Enabled";
        alert.informativeText = [NSString stringWithFormat:
                                 @"Installed Relay observer hooks at:\n%@\n\n"
                                 @"Supported AI CLIs working in this folder will now stream tool calls and subagent activity directly to Relay Observatory.",
                                 [[rootPath stringByAppendingPathComponent:@".agents"] stringByAppendingPathComponent:@"hooks.json"]];
    } else {
        alert.alertStyle = NSAlertStyleWarning;
        alert.messageText = @"Could Not Enable Project Hooks";
        alert.informativeText = err ?: @"Failed to write .agents/hooks.json.";
    }
    [alert addButtonWithTitle:@"OK"];
    [alert beginSheetModalForWindow:self.window completionHandler:nil];
}

@end
