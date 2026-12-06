#import "RLProjectSidebarView.h"
#import "RLTheme.h"

static NSUserInterfaceItemIdentifier const kSidebarCellID = @"RLSidebarCellView";

@interface RLSidebarCellView : NSTableCellView
@property (nonatomic, assign) BOOL isDirectory;
@property (nonatomic, assign) BOOL isExpanded;
@property (nonatomic, assign) BOOL isActiveFile;
@property (nonatomic, assign) int depth;
@property (nonatomic, assign) relay::documents::FileBadge badge;
@property (nonatomic, copy) NSString *entryName;
@end

@implementation RLSidebarCellView

- (BOOL)isFlipped {
    return YES;
}

- (void)drawRect:(NSRect)dirtyRect {
    [super drawRect:dirtyRect];

    if (self.isActiveFile && !self.isDirectory) {
        [[RLTheme activeRowBackground] setFill];
        NSBezierPath *pill = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(self.bounds, 8.0, 1.0)
                                                             xRadius:5.0
                                                             yRadius:5.0];
        [pill fill];
    }

    CGFloat indent = 14.0 + self.depth * 14.0;
    if (self.isDirectory) {
        NSString *chev = self.isExpanded ? @"⌄" : @"›";
        NSDictionary *chevAttrs = @{
            NSFontAttributeName: [RLTheme uiFontOfSize:11.0 weight:NSFontWeightMedium],
            NSForegroundColorAttributeName: [RLTheme mutedText]
        };
        [chev drawAtPoint:NSMakePoint(indent, 6.0) withAttributes:chevAttrs];

        NSDictionary *dirAttrs = @{
            NSFontAttributeName: [RLTheme uiFontOfSize:12.5 weight:NSFontWeightSemibold],
            NSForegroundColorAttributeName: [RLTheme primaryText]
        };
        CGFloat maxW = MAX(10.0, NSWidth(self.bounds) - indent - 24.0);
        [self.entryName drawInRect:NSMakeRect(indent + 15.0, 5.0, maxW, 18.0) withAttributes:dirAttrs];
    } else {
        NSString *badgeText = @"◦";
        NSColor *badgeColor = [RLTheme quietText];
        switch (self.badge) {
            case relay::documents::FileBadge::Swift:
                badgeText = @"S";
                badgeColor = [RLTheme goldBadgeColor];
                break;
            case relay::documents::FileBadge::Json:
                badgeText = @"{ }";
                badgeColor = [RLTheme goldBadgeColor];
                break;
            case relay::documents::FileBadge::Markdown:
                badgeText = @"M";
                badgeColor = [RLTheme markdownBadgeColor];
                break;
            case relay::documents::FileBadge::Other:
                badgeText = @"◦";
                badgeColor = [RLTheme quietText];
                break;
        }
        NSDictionary *bAttrs = @{
            NSFontAttributeName: [RLTheme monoFontOfSize:10.5 weight:NSFontWeightBold],
            NSForegroundColorAttributeName: badgeColor
        };
        NSSize bSize = [badgeText sizeWithAttributes:bAttrs];
        [badgeText drawAtPoint:NSMakePoint(indent, 6.0) withAttributes:bAttrs];

        NSDictionary *fAttrs = @{
            NSFontAttributeName: [RLTheme uiFontOfSize:12.5 weight:self.isActiveFile ? NSFontWeightMedium : NSFontWeightRegular],
            NSForegroundColorAttributeName: self.isActiveFile ? [RLTheme activeFileText] : [RLTheme mutedText]
        };
        CGFloat x = indent + MAX(16.0, bSize.width + 6.0);
        CGFloat maxW = MAX(10.0, NSWidth(self.bounds) - x - 12.0);
        [self.entryName drawInRect:NSMakeRect(x, 5.0, maxW, 18.0) withAttributes:fAttrs];
    }
}

@end

@interface RLProjectSidebarView () <NSTableViewDataSource, NSTableViewDelegate> {
    std::vector<relay::documents::ProjectEntry> _entries;
}
@property (nonatomic, strong) NSTextField *projectTitleLabel;
@property (nonatomic, strong) NSButton *openFolderButton;
@property (nonatomic, strong) NSScrollView *scrollView;
@property (nonatomic, strong) NSTableView *tableView;
@property (nonatomic, strong) NSButton *terminalButton;
@property (nonatomic, strong) NSTextField *terminalSubtitleLabel;
@property (nonatomic, strong) NSButton *hooksButton;
@property (nonatomic, strong) NSLayoutConstraint *hooksButtonHeightConstraint;
@property (nonatomic, copy, nullable) NSString *activeFilePath;
@end

@implementation RLProjectSidebarView

- (instancetype)initWithFrame:(NSRect)frameRect {
    self = [super initWithFrame:frameRect];
    if (self) {
        [self setupUI];
    }
    return self;
}

- (void)setupUI {
    self.wantsLayer = YES;
    self.layer.backgroundColor = [RLTheme sidebarBackground].CGColor;

    NSTextField *headerKicker = [NSTextField labelWithString:@"PROJECT"];
    headerKicker.font = [RLTheme uiFontOfSize:10.0 weight:NSFontWeightSemibold];
    headerKicker.textColor = [RLTheme quietText];
    headerKicker.translatesAutoresizingMaskIntoConstraints = NO;
    [self addSubview:headerKicker];

    NSTextField *titleLabel = [NSTextField labelWithString:@"No Folder"];
    titleLabel.font = [RLTheme uiFontOfSize:15.5 weight:NSFontWeightBold];
    titleLabel.textColor = [RLTheme primaryText];
    titleLabel.lineBreakMode = NSLineBreakByTruncatingTail;
    titleLabel.translatesAutoresizingMaskIntoConstraints = NO;
    [self addSubview:titleLabel];
    self.projectTitleLabel = titleLabel;

    NSButton *openBtn = [NSButton buttonWithTitle:@"Open Folder…" target:self action:@selector(handleOpenFolder:)];
    openBtn.bezelStyle = NSBezelStyleRounded;
    openBtn.controlSize = NSControlSizeSmall;
    openBtn.translatesAutoresizingMaskIntoConstraints = NO;
    openBtn.hidden = YES;
    [self addSubview:openBtn];
    self.openFolderButton = openBtn;

    // Virtualized NSTableView — O(visible rows) memory & layout even for 25,000+ project entries
    NSTableView *tv = [[NSTableView alloc] initWithFrame:NSZeroRect];
    tv.headerView = nil;
    tv.backgroundColor = [NSColor clearColor];
    tv.rowHeight = 26.0;
    tv.intercellSpacing = NSZeroSize;
    tv.selectionHighlightStyle = NSTableViewSelectionHighlightStyleNone;
    tv.usesAlternatingRowBackgroundColors = NO;
    tv.style = NSTableViewStylePlain;
    tv.dataSource = self;
    tv.delegate = self;
    tv.target = self;
    tv.action = @selector(handleTableRowClick:);

    NSTableColumn *col = [[NSTableColumn alloc] initWithIdentifier:@"file"];
    col.resizingMask = NSTableColumnAutoresizingMask;
    [tv addTableColumn:col];
    tv.columnAutoresizingStyle = NSTableViewUniformColumnAutoresizingStyle;
    self.tableView = tv;

    NSScrollView *sv = [[NSScrollView alloc] initWithFrame:NSZeroRect];
    sv.translatesAutoresizingMaskIntoConstraints = NO;
    sv.drawsBackground = NO;
    sv.borderType = NSNoBorder;
    sv.hasVerticalScroller = YES;
    sv.autohidesScrollers = YES;
    sv.documentView = tv;
    [self addSubview:sv];
    self.scrollView = sv;

    // Bottom SESSION SOURCE section
    NSView *sessionDivider = [[NSView alloc] initWithFrame:NSZeroRect];
    sessionDivider.wantsLayer = YES;
    sessionDivider.layer.backgroundColor = [RLTheme separatorColor].CGColor;
    sessionDivider.translatesAutoresizingMaskIntoConstraints = NO;
    [self addSubview:sessionDivider];

    NSTextField *srcKicker = [NSTextField labelWithString:@"SESSION SOURCE"];
    srcKicker.font = [RLTheme uiFontOfSize:10.0 weight:NSFontWeightSemibold];
    srcKicker.textColor = [RLTheme quietText];
    srcKicker.translatesAutoresizingMaskIntoConstraints = NO;
    [self addSubview:srcKicker];

    NSButton *termBtn = [NSButton buttonWithTitle:@">_  Terminal ↗" target:self action:@selector(handleOpenTerminal:)];
    termBtn.bordered = NO;
    termBtn.alignment = NSTextAlignmentLeft;
    termBtn.font = [RLTheme uiFontOfSize:12.5 weight:NSFontWeightMedium];
    termBtn.contentTintColor = [RLTheme primaryText];
    termBtn.translatesAutoresizingMaskIntoConstraints = NO;
    [self addSubview:termBtn];
    self.terminalButton = termBtn;

    NSTextField *termSub = [NSTextField labelWithString:@"No active session"];
    termSub.font = [RLTheme monoFontOfSize:11.0 weight:NSFontWeightRegular];
    termSub.textColor = [RLTheme mutedText];
    termSub.lineBreakMode = NSLineBreakByTruncatingTail;
    termSub.translatesAutoresizingMaskIntoConstraints = NO;
    [self addSubview:termSub];
    self.terminalSubtitleLabel = termSub;

    NSButton *hooksBtn = [NSButton buttonWithTitle:@"Enable Project Hooks" target:self action:@selector(handleEnableHooks:)];
    hooksBtn.bordered = NO;
    hooksBtn.wantsLayer = YES;
    hooksBtn.layer.cornerRadius = 4.0;
    hooksBtn.layer.borderWidth = 1.0;
    hooksBtn.layer.borderColor = [RLTheme controlBorderColor].CGColor;
    hooksBtn.layer.backgroundColor = [RLTheme raisedSurface].CGColor;
    hooksBtn.font = [RLTheme uiFontOfSize:11.0 weight:NSFontWeightMedium];
    hooksBtn.contentTintColor = [RLTheme mintAccent];
    hooksBtn.translatesAutoresizingMaskIntoConstraints = NO;
    hooksBtn.hidden = YES;
    hooksBtn.toolTip = @"Install .agents/hooks.json in this project for richer AI tool tracking";
    [self addSubview:hooksBtn];
    self.hooksButton = hooksBtn;
    self.hooksButtonHeightConstraint = [hooksBtn.heightAnchor constraintEqualToConstant:0.0];

    [NSLayoutConstraint activateConstraints:@[
        [headerKicker.topAnchor constraintEqualToAnchor:self.topAnchor constant:14.0],
        [headerKicker.leadingAnchor constraintEqualToAnchor:self.leadingAnchor constant:14.0],

        [titleLabel.topAnchor constraintEqualToAnchor:headerKicker.bottomAnchor constant:4.0],
        [titleLabel.leadingAnchor constraintEqualToAnchor:self.leadingAnchor constant:14.0],
        [titleLabel.trailingAnchor constraintEqualToAnchor:self.trailingAnchor constant:-12.0],

        [openBtn.topAnchor constraintEqualToAnchor:titleLabel.bottomAnchor constant:8.0],
        [openBtn.leadingAnchor constraintEqualToAnchor:self.leadingAnchor constant:14.0],

        [sv.topAnchor constraintEqualToAnchor:titleLabel.bottomAnchor constant:12.0],
        [sv.leadingAnchor constraintEqualToAnchor:self.leadingAnchor],
        [sv.trailingAnchor constraintEqualToAnchor:self.trailingAnchor constant:-1.0],
        [sv.bottomAnchor constraintEqualToAnchor:sessionDivider.topAnchor constant:-6.0],

        [sessionDivider.leadingAnchor constraintEqualToAnchor:self.leadingAnchor],
        [sessionDivider.trailingAnchor constraintEqualToAnchor:self.trailingAnchor],
        [sessionDivider.heightAnchor constraintEqualToConstant:1.0],
        [sessionDivider.bottomAnchor constraintEqualToAnchor:srcKicker.topAnchor constant:-10.0],

        [srcKicker.leadingAnchor constraintEqualToAnchor:self.leadingAnchor constant:14.0],
        [srcKicker.bottomAnchor constraintEqualToAnchor:termBtn.topAnchor constant:-6.0],

        [termBtn.leadingAnchor constraintEqualToAnchor:self.leadingAnchor constant:12.0],
        [termBtn.trailingAnchor constraintEqualToAnchor:self.trailingAnchor constant:-12.0],
        [termBtn.bottomAnchor constraintEqualToAnchor:termSub.topAnchor constant:-2.0],

        [termSub.leadingAnchor constraintEqualToAnchor:self.leadingAnchor constant:14.0],
        [termSub.trailingAnchor constraintEqualToAnchor:self.trailingAnchor constant:-12.0],
        [termSub.bottomAnchor constraintEqualToAnchor:hooksBtn.topAnchor constant:-8.0],

        [hooksBtn.leadingAnchor constraintEqualToAnchor:self.leadingAnchor constant:14.0],
        [hooksBtn.trailingAnchor constraintEqualToAnchor:self.trailingAnchor constant:-14.0],
        [hooksBtn.bottomAnchor constraintEqualToAnchor:self.bottomAnchor constant:-12.0],
        self.hooksButtonHeightConstraint,
    ]];
}

- (void)drawRect:(NSRect)dirtyRect {
    [super drawRect:dirtyRect];
    [[RLTheme sidebarBackground] setFill];
    NSRectFill(dirtyRect);

    [[RLTheme separatorColor] setFill];
    NSRectFill(NSMakeRect(NSWidth(self.bounds) - 1.0, 0.0, 1.0, NSHeight(self.bounds)));
}

- (void)handleOpenFolder:(id)sender {
    (void)sender;
    if (self.onOpenFolderRequested) self.onOpenFolderRequested();
}

- (void)handleOpenTerminal:(id)sender {
    (void)sender;
    if (self.onOpenTerminalRequested) self.onOpenTerminalRequested();
}

- (void)handleEnableHooks:(id)sender {
    (void)sender;
    if (self.onEnableHooksRequested) self.onEnableHooksRequested();
}

- (void)handleTableRowClick:(id)sender {
    (void)sender;
    NSInteger row = self.tableView.clickedRow;
    if (row < 0 || static_cast<size_t>(row) >= _entries.size()) return;

    const auto &entry = _entries[static_cast<size_t>(row)];
    if (entry.is_directory) {
        if (self.onToggleDirectory) {
            self.onToggleDirectory(entry.relative_path);
        }
    } else {
        if (self.onOpenFilePath) {
            self.onOpenFilePath(entry.full_path.string());
        }
    }
}

- (void)reloadWithProjectName:(NSString *)projectName
                      entries:(const std::vector<relay::documents::ProjectEntry> &)entries
               activeFilePath:(nullable NSString *)activeFilePath {
    BOOL hasProject = (projectName.length > 0);
    self.projectTitleLabel.stringValue = hasProject ? projectName : @"No Folder Open";
    self.openFolderButton.hidden = hasProject;
    self.activeFilePath = activeFilePath;
    _entries = entries;
    [self.tableView reloadData];
}

- (void)updateSessionSourceTitle:(NSString *)title subtitle:(NSString *)subtitle {
    self.terminalButton.title = title ?: @">_  Terminal ↗";
    self.terminalSubtitleLabel.stringValue = subtitle ?: @"";
}

- (void)updateHooksButtonVisible:(BOOL)visible enabled:(BOOL)hooksEnabled {
    self.hooksButton.hidden = !visible;
    self.hooksButtonHeightConstraint.constant = visible ? 24.0 : 0.0;
    if (hooksEnabled) {
        self.hooksButton.title = @"Hooks Enabled ✓";
        self.hooksButton.contentTintColor = [RLTheme mintAccent];
        self.hooksButton.layer.backgroundColor = [RLTheme activeRowBackground].CGColor;
        self.hooksButton.layer.borderColor = [RLTheme mintAccent].CGColor;
    } else {
        self.hooksButton.title = @"Enable Project Hooks";
        self.hooksButton.contentTintColor = [RLTheme primaryText];
        self.hooksButton.layer.backgroundColor = [RLTheme raisedSurface].CGColor;
        self.hooksButton.layer.borderColor = [RLTheme controlBorderColor].CGColor;
    }
}

#pragma mark - NSTableViewDataSource & NSTableViewDelegate

- (NSInteger)numberOfRowsInTableView:(NSTableView *)tableView {
    (void)tableView;
    return static_cast<NSInteger>(_entries.size());
}

- (nullable NSView *)tableView:(NSTableView *)tableView
            viewForTableColumn:(nullable NSTableColumn *)tableColumn
                           row:(NSInteger)row {
    (void)tableColumn;
    if (row < 0 || static_cast<size_t>(row) >= _entries.size()) return nil;

    RLSidebarCellView *cell = [tableView makeViewWithIdentifier:kSidebarCellID owner:self];
    if (!cell) {
        cell = [[RLSidebarCellView alloc] initWithFrame:NSMakeRect(0, 0, NSWidth(tableView.bounds), 26.0)];
        cell.identifier = kSidebarCellID;
    }

    const auto &entry = _entries[static_cast<size_t>(row)];
    cell.isDirectory = entry.is_directory;
    cell.isExpanded = entry.is_expanded;
    cell.depth = entry.depth;
    cell.badge = entry.badge;
    cell.entryName = [NSString stringWithUTF8String:entry.name.c_str()] ?: @"";
    NSString *fullPath = [NSString stringWithUTF8String:entry.full_path.string().c_str()];
    cell.isActiveFile = (self.activeFilePath != nil && fullPath != nil && [fullPath isEqualToString:self.activeFilePath]);
    [cell setNeedsDisplay:YES];
    return cell;
}

@end
