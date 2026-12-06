#import "RLAppDelegate.h"
#import "RLMainWindowController.h"
#import "RLObservatoryController.h"
#import "RLWindowStateStore.h"

@interface RLAppDelegate () <NSMenuDelegate>
@property (nonatomic, strong) RLMainWindowController *mainWindowController;
@property (nonatomic, copy, nullable) NSString *pendingScreenshotPath;
@property (nonatomic, strong) NSMutableArray<NSURL *> *pendingOpenURLs;
@property (nonatomic, strong) NSMenu *openRecentMenu;
@end

@implementation RLAppDelegate

- (instancetype)init {
    self = [super init];
    if (self) {
        _pendingOpenURLs = [NSMutableArray array];
    }
    return self;
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}

- (void)applicationDidFinishLaunching:(NSNotification *)notification {
    (void)notification;
    [self buildMainMenu];
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(handleRecentItemsChanged:)
                                                 name:RLRecentItemsDidChangeNotification
                                               object:nil];

    NSArray<NSString *> *args = [[NSProcessInfo processInfo] arguments];
    BOOL noRestore = [args containsObject:@"--no-restore"];
    BOOL demoFlag = [args containsObject:@"--demo"];
    BOOL detachFlag = [args containsObject:@"--detach"];

    self.mainWindowController = [[RLMainWindowController alloc] initWithRestoreState:(!noRestore && !demoFlag)];
    [self.mainWindowController showWindow:nil];
    [self.mainWindowController.window makeKeyAndOrderFront:nil];
    [NSApp activateIgnoringOtherApps:YES];

    if (demoFlag) {
        [self.mainWindowController openTidepoolDemo];
    }

    if (self.pendingOpenURLs.count > 0) {
        NSArray<NSURL *> *queued = [self.pendingOpenURLs copy];
        [self.pendingOpenURLs removeAllObjects];
        [self openFileURLs:queued];
    }

    for (NSUInteger i = 1; i < args.count; ++i) {
        NSString *arg = args[i];
        if ([arg isEqualToString:@"--open"] && i + 1 < args.count) {
            NSString *path = args[++i];
            BOOL isDir = NO;
            [[NSFileManager defaultManager] fileExistsAtPath:path isDirectory:&isDir];
            [self.mainWindowController openFileOrFolderAtPath:path switchToWorkspaceIfFolder:isDir];
            if (!isDir) {
                [self.mainWindowController setViewMode:relay::core::ViewMode::Editor];
            }
        } else if ([arg isEqualToString:@"--mode"] && i + 1 < args.count) {
            NSString *mode = [args[++i] lowercaseString];
            if ([mode isEqualToString:@"editor"]) {
                [self.mainWindowController setViewMode:relay::core::ViewMode::Editor];
            } else if ([mode isEqualToString:@"workspace"]) {
                [self.mainWindowController setViewMode:relay::core::ViewMode::Workspace];
            } else if ([mode isEqualToString:@"observatory"]) {
                [self.mainWindowController setViewMode:relay::core::ViewMode::Observatory];
            }
        } else if ([arg isEqualToString:@"--screenshot"] && i + 1 < args.count) {
            self.pendingScreenshotPath = args[++i];
        }
    }

    if (detachFlag) {
        [self.mainWindowController.observatoryController detachObservatoryStealingFocus:NO];
    }

    if (self.pendingScreenshotPath) {
        NSString *outPath = self.pendingScreenshotPath;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.6 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            if (detachFlag && self.mainWindowController.observatoryController.companionWindow) {
                NSView *compView = self.mainWindowController.observatoryController.companionWindow.contentView;
                [compView layoutSubtreeIfNeeded];
                NSBitmapImageRep *rep = [compView bitmapImageRepForCachingDisplayInRect:compView.bounds];
                if (rep) {
                    [compView cacheDisplayInRect:compView.bounds toBitmapImageRep:rep];
                    NSData *png = [rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
                    [png writeToFile:outPath atomically:YES];
                }
            } else {
                [self.mainWindowController captureScreenshotToPath:outPath];
            }
            [NSApp terminate:nil];
        });
    }
}

- (void)openFileURLs:(NSArray<NSURL *> *)urls {
    for (NSURL *url in urls) {
        if (!url.isFileURL || !url.path) continue;
        BOOL isDir = NO;
        [[NSFileManager defaultManager] fileExistsAtPath:url.path isDirectory:&isDir];
        [self.mainWindowController openFileOrFolderAtPath:url.path switchToWorkspaceIfFolder:NO];
        [self.mainWindowController setViewMode:relay::core::ViewMode::Editor];
    }
    [self.mainWindowController.window makeKeyAndOrderFront:nil];
    [NSApp activateIgnoringOtherApps:YES];
}

- (void)application:(NSApplication *)application openURLs:(NSArray<NSURL *> *)urls {
    (void)application;
    if (!self.mainWindowController) {
        [self.pendingOpenURLs addObjectsFromArray:urls];
        return;
    }
    [self openFileURLs:urls];
}

- (BOOL)applicationShouldHandleReopen:(NSApplication *)sender hasVisibleWindows:(BOOL)flag {
    (void)sender;
    if (!flag && self.mainWindowController) {
        [self.mainWindowController showWindow:nil];
        [self.mainWindowController.window makeKeyAndOrderFront:nil];
    }
    return YES;
}

- (void)installCommandLineTools:(id)sender {
    (void)sender;
    NSString *helpersDir = [[[NSBundle mainBundle] bundlePath] stringByAppendingPathComponent:@"Contents/Helpers"];
    NSString *binDir = [NSHomeDirectory() stringByAppendingPathComponent:@".local/bin"];
    NSFileManager *fm = [NSFileManager defaultManager];

    NSError *err = nil;
    if (![fm createDirectoryAtPath:binDir withIntermediateDirectories:YES attributes:nil error:&err]) {
        NSAlert *alert = [[NSAlert alloc] init];
        alert.alertStyle = NSAlertStyleWarning;
        alert.messageText = @"Could not create ~/.local/bin";
        alert.informativeText = err.localizedDescription ?: @"Permission denied.";
        [alert runModal];
        return;
    }

    NSArray<NSString *> *tools = @[@"relay", @"relay-helper", @"relay-hook"];
    for (NSString *tool in tools) {
        NSString *src = [helpersDir stringByAppendingPathComponent:tool];
        NSString *dst = [binDir stringByAppendingPathComponent:tool];
        if (![fm fileExistsAtPath:src]) continue;
        [fm removeItemAtPath:dst error:nil];
        if (![fm createSymbolicLinkAtPath:dst withDestinationPath:src error:&err]) {
            NSAlert *alert = [[NSAlert alloc] init];
            alert.alertStyle = NSAlertStyleWarning;
            alert.messageText = [NSString stringWithFormat:@"Could not install %@", tool];
            alert.informativeText = err.localizedDescription ?: @"Failed to create symbolic link.";
            [alert runModal];
            return;
        }
    }

    NSAlert *done = [[NSAlert alloc] init];
    done.alertStyle = NSAlertStyleInformational;
    done.messageText = @"Relay Command Line Tools Installed";
    done.informativeText = @"Linked relay, relay-helper, and relay-hook into ~/.local/bin.\n\nEnsure ~/.local/bin is on your PATH, then run:\n  relay watch -- <your-agent-cli>\n  relay hook-install <project-dir>";
    [done runModal];
}

- (void)handleRecentItemsChanged:(NSNotification *)note {
    (void)note;
    [self rebuildOpenRecentMenu];
}

- (void)menuNeedsUpdate:(NSMenu *)menu {
    if (menu == self.openRecentMenu) {
        [self rebuildOpenRecentMenu];
    }
}

- (void)rebuildOpenRecentMenu {
    if (!self.openRecentMenu) return;
    [self.openRecentMenu removeAllItems];

    NSArray<NSString *> *recents = [RLWindowStateStore recentPaths];
    if (recents.count == 0) {
        NSMenuItem *empty = [[NSMenuItem alloc] initWithTitle:@"No Recent Projects or Files"
                                                       action:nil
                                                keyEquivalent:@""];
        empty.enabled = NO;
        [self.openRecentMenu addItem:empty];
        return;
    }

    for (NSString *path in recents) {
        NSString *name = [path lastPathComponent] ?: path;
        NSString *abbrev = [[path stringByDeletingLastPathComponent] stringByAbbreviatingWithTildeInPath];
        NSString *label = abbrev.length > 0
            ? [NSString stringWithFormat:@"%@ — %@", name, abbrev]
            : name;
        NSMenuItem *item = [[NSMenuItem alloc] initWithTitle:label
                                                      action:@selector(openRecentItem:)
                                               keyEquivalent:@""];
        item.target = self;
        item.representedObject = path;
        [self.openRecentMenu addItem:item];
    }

    [self.openRecentMenu addItem:[NSMenuItem separatorItem]];
    NSMenuItem *clearItem = [[NSMenuItem alloc] initWithTitle:@"Clear Menu"
                                                       action:@selector(clearRecentMenu:)
                                                keyEquivalent:@""];
    clearItem.target = self;
    [self.openRecentMenu addItem:clearItem];
}

- (void)openRecentItem:(NSMenuItem *)sender {
    NSString *path = sender.representedObject;
    if (![path isKindOfClass:[NSString class]] || path.length == 0) return;
    [self.mainWindowController openFileOrFolderAtPath:path switchToWorkspaceIfFolder:NO];
    [self.mainWindowController.window makeKeyAndOrderFront:nil];
}

- (void)clearRecentMenu:(id)sender {
    (void)sender;
    [RLWindowStateStore clearRecentPaths];
}

- (NSApplicationTerminateReply)applicationShouldTerminate:(NSApplication *)sender {
    (void)sender;
    if (self.pendingScreenshotPath) {
        return NSTerminateNow;
    }
    if (self.mainWindowController && ![self.mainWindowController confirmCloseDirtyDocuments]) {
        return NSTerminateCancel;
    }
    [self.mainWindowController saveWorkspaceState];
    return NSTerminateNow;
}

- (BOOL)applicationShouldTerminateAfterLastWindowClosed:(NSApplication *)sender {
    (void)sender;
    return NO;
}

- (void)buildMainMenu {
    NSMenu *mainMenu = [[NSMenu alloc] init];

    // App menu
    NSMenuItem *appItem = [[NSMenuItem alloc] init];
    [mainMenu addItem:appItem];
    NSMenu *appMenu = [[NSMenu alloc] initWithTitle:@"Relay"];
    [appMenu addItemWithTitle:@"About Relay" action:@selector(orderFrontStandardAboutPanel:) keyEquivalent:@""];
    [appMenu addItem:[NSMenuItem separatorItem]];
    [appMenu addItemWithTitle:@"Install Command Line Tools…" action:@selector(installCommandLineTools:) keyEquivalent:@""];
    [appMenu addItem:[NSMenuItem separatorItem]];
    [appMenu addItemWithTitle:@"Hide Relay" action:@selector(hide:) keyEquivalent:@"h"];
    [appMenu addItemWithTitle:@"Quit Relay" action:@selector(terminate:) keyEquivalent:@"q"];
    appItem.submenu = appMenu;

    // File menu
    NSMenuItem *fileItem = [[NSMenuItem alloc] init];
    [mainMenu addItem:fileItem];
    NSMenu *fileMenu = [[NSMenu alloc] initWithTitle:@"File"];
    [fileMenu addItemWithTitle:@"New Untitled" action:@selector(newDocument:) keyEquivalent:@"n"];
    [fileMenu addItemWithTitle:@"Open…" action:@selector(openDocument:) keyEquivalent:@"o"];
    NSMenuItem *recentItem = [[NSMenuItem alloc] initWithTitle:@"Open Recent" action:nil keyEquivalent:@""];
    NSMenu *recentMenu = [[NSMenu alloc] initWithTitle:@"Open Recent"];
    recentMenu.delegate = self;
    recentItem.submenu = recentMenu;
    [fileMenu addItem:recentItem];
    self.openRecentMenu = recentMenu;
    [self rebuildOpenRecentMenu];
    [fileMenu addItemWithTitle:@"Quick Open…" action:@selector(quickOpen:) keyEquivalent:@"p"];
    [fileMenu addItem:[NSMenuItem separatorItem]];
    [fileMenu addItemWithTitle:@"Save" action:@selector(saveDocument:) keyEquivalent:@"s"];
    NSMenuItem *saveAs = [fileMenu addItemWithTitle:@"Save As…" action:@selector(saveDocumentAs:) keyEquivalent:@"S"];
    saveAs.keyEquivalentModifierMask = NSEventModifierFlagCommand | NSEventModifierFlagShift;
    [fileMenu addItem:[NSMenuItem separatorItem]];
    [fileMenu addItemWithTitle:@"Close Tab" action:@selector(closeActiveTab:) keyEquivalent:@"w"];
    fileItem.submenu = fileMenu;

    // Edit menu
    NSMenuItem *editItem = [[NSMenuItem alloc] init];
    [mainMenu addItem:editItem];
    NSMenu *editMenu = [[NSMenu alloc] initWithTitle:@"Edit"];
    [editMenu addItemWithTitle:@"Undo" action:@selector(undo:) keyEquivalent:@"z"];
    NSMenuItem *redo = [editMenu addItemWithTitle:@"Redo" action:@selector(redo:) keyEquivalent:@"Z"];
    redo.keyEquivalentModifierMask = NSEventModifierFlagCommand | NSEventModifierFlagShift;
    [editMenu addItem:[NSMenuItem separatorItem]];
    [editMenu addItemWithTitle:@"Cut" action:@selector(cut:) keyEquivalent:@"x"];
    [editMenu addItemWithTitle:@"Copy" action:@selector(copy:) keyEquivalent:@"c"];
    [editMenu addItemWithTitle:@"Paste" action:@selector(paste:) keyEquivalent:@"v"];
    [editMenu addItemWithTitle:@"Select All" action:@selector(selectAll:) keyEquivalent:@"a"];
    [editMenu addItem:[NSMenuItem separatorItem]];
    [editMenu addItemWithTitle:@"Find…" action:@selector(performFindAction:) keyEquivalent:@"f"];
    editItem.submenu = editMenu;

    // View menu
    NSMenuItem *viewItem = [[NSMenuItem alloc] init];
    [mainMenu addItem:viewItem];
    NSMenu *viewMenu = [[NSMenu alloc] initWithTitle:@"View"];
    [viewMenu addItemWithTitle:@"Editor" action:@selector(switchToEditorMode:) keyEquivalent:@"1"];
    [viewMenu addItemWithTitle:@"Workspace" action:@selector(switchToWorkspaceMode:) keyEquivalent:@"2"];
    [viewMenu addItemWithTitle:@"Observatory" action:@selector(switchToObservatoryMode:) keyEquivalent:@"3"];
    viewItem.submenu = viewMenu;

    // Window menu
    NSMenuItem *winItem = [[NSMenuItem alloc] init];
    [mainMenu addItem:winItem];
    NSMenu *winMenu = [[NSMenu alloc] initWithTitle:@"Window"];
    [winMenu addItemWithTitle:@"Detach / Redock Observatory" action:@selector(toggleDetachObservatory:) keyEquivalent:@"d"];
    [winMenu addItemWithTitle:@"Keep Companion on Top" action:@selector(toggleKeepCompanionOnTop:) keyEquivalent:@""];
    [winMenu addItem:[NSMenuItem separatorItem]];
    [winMenu addItemWithTitle:@"Minimize" action:@selector(performMiniaturize:) keyEquivalent:@"m"];
    winItem.submenu = winMenu;
    [NSApp setWindowsMenu:winMenu];

    // Session menu
    NSMenuItem *sessItem = [[NSMenuItem alloc] init];
    [mainMenu addItem:sessItem];
    NSMenu *sessMenu = [[NSMenu alloc] initWithTitle:@"Session"];
    [sessMenu addItemWithTitle:@"Open Tidepool Demo" action:@selector(openTidepoolDemoAction:) keyEquivalent:@""];
    [sessMenu addItemWithTitle:@"Step Simulated Event" action:@selector(stepSimulatedEventAction:) keyEquivalent:@""];
    [sessMenu addItem:[NSMenuItem separatorItem]];
    [sessMenu addItemWithTitle:@"Enable Project Hooks for Open Folder" action:@selector(enableProjectHooksAction:) keyEquivalent:@""];
    [sessMenu addItemWithTitle:@"Connect Terminal…" action:@selector(connectTerminalAction:) keyEquivalent:@""];
    [sessMenu addItemWithTitle:@"Clear History" action:@selector(clearObservatoryHistory:) keyEquivalent:@""];
    sessItem.submenu = sessMenu;

    [NSApp setMainMenu:mainMenu];
}

@end
