#import "RLProjectSidebarView.h"
#import "RLTheme.h"

@interface RLSidebarRowView : NSView
@property (nonatomic, assign) BOOL isDirectory;
@property (nonatomic, assign) BOOL isExpanded;
@property (nonatomic, assign) BOOL isActiveFile;
@property (nonatomic, assign) int depth;
@property (nonatomic, assign) relay::documents::FileBadge badge;
@property (nonatomic, copy) NSString *name;
@property (nonatomic, copy) NSString *fullPath;
@property (nonatomic, copy) NSString *relativePath;
@property (nonatomic, copy, nullable) void (^onClick)(RLSidebarRowView *row);
@end

@implementation RLSidebarRowView

- (void)mouseDown:(NSEvent *)event {
    (void)event;
    if (self.onClick) {
        self.onClick(self);
    }
}

- (void)drawRect:(NSRect)dirtyRect {
    [super drawRect:dirtyRect];

    if (self.isActiveFile && !self.isDirectory) {
        [[RLTheme activeRowBackground] setFill];
        NSBezierPath *pill = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(self.bounds, 8.0, 1.0) xRadius:5.0 yRadius:5.0];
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
        [self.name drawAtPoint:NSMakePoint(indent + 15.0, 5.0) withAttributes:dirAttrs];
    } else {
        NSString *badgeText = @"•";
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
        [self.name drawInRect:NSMakeRect(indent + MAX(16.0, bSize.width + 6.0), 5.0, NSWidth(self.bounds) - indent - 28.0, 18.0)
               withAttributes:fAttrs];
    }
}

@end

@interface RLSidebarDocumentView : NSView
@end

@implementation RLSidebarDocumentView
- (BOOL)isFlipped {
    return YES;
}
@end

@interface RLProjectSidebarView ()
@property (nonatomic, strong) NSTextField *projectTitleLabel;
@property (nonatomic, strong) NSButton *openFolderButton;
@property (nonatomic, strong) NSScrollView *scrollView;
@property (nonatomic, strong) NSStackView *treeStack;
@property (nonatomic, strong) NSButton *terminalButton;
@property (nonatomic, strong) NSTextField *terminalSubtitleLabel;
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

    NSStackView *stack = [[NSStackView alloc] initWithFrame:NSZeroRect];
    stack.orientation = NSUserInterfaceLayoutOrientationVertical;
    stack.alignment = NSLayoutAttributeLeading;
    stack.spacing = 1.0;
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    self.treeStack = stack;

    NSView *docContainer = [[RLSidebarDocumentView alloc] initWithFrame:NSMakeRect(0, 0, 192, 400)];
    [docContainer addSubview:stack];
    [NSLayoutConstraint activateConstraints:@[
        [stack.topAnchor constraintEqualToAnchor:docContainer.topAnchor constant:4.0],
        [stack.leadingAnchor constraintEqualToAnchor:docContainer.leadingAnchor],
        [stack.trailingAnchor constraintEqualToAnchor:docContainer.trailingAnchor],
        [stack.bottomAnchor constraintLessThanOrEqualToAnchor:docContainer.bottomAnchor constant:-8.0]
    ]];

    NSScrollView *sv = [[NSScrollView alloc] initWithFrame:NSZeroRect];
    sv.translatesAutoresizingMaskIntoConstraints = NO;
    sv.drawsBackground = NO;
    sv.borderType = NSNoBorder;
    sv.hasVerticalScroller = YES;
    sv.autohidesScrollers = YES;
    sv.documentView = docContainer;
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
        [termSub.bottomAnchor constraintEqualToAnchor:self.bottomAnchor constant:-12.0],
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

- (void)reloadWithProjectName:(NSString *)projectName
                      entries:(const std::vector<relay::documents::ProjectEntry> &)entries
               activeFilePath:(nullable NSString *)activeFilePath {
    BOOL hasProject = (projectName.length > 0);
    self.projectTitleLabel.stringValue = hasProject ? projectName : @"No Folder Open";
    self.openFolderButton.hidden = hasProject;

    for (NSView *sub in [self.treeStack.arrangedSubviews copy]) {
        [self.treeStack removeArrangedSubview:sub];
        [sub removeFromSuperview];
    }

    __weak __typeof__(self) weakSelf = self;
    for (const auto &entry : entries) {
        RLSidebarRowView *row = [[RLSidebarRowView alloc] initWithFrame:NSZeroRect];
        row.translatesAutoresizingMaskIntoConstraints = NO;
        row.isDirectory = entry.is_directory;
        row.isExpanded = entry.is_expanded;
        row.depth = entry.depth;
        row.badge = entry.badge;
        row.name = [NSString stringWithUTF8String:entry.name.c_str()];
        row.fullPath = [NSString stringWithUTF8String:entry.full_path.string().c_str()];
        row.relativePath = [NSString stringWithUTF8String:entry.relative_path.c_str()];
        row.isActiveFile = (activeFilePath != nil && [row.fullPath isEqualToString:activeFilePath]);

        row.onClick = ^(RLSidebarRowView *clicked) {
            __typeof__(self) strongSelf = weakSelf;
            if (!strongSelf) return;
            if (clicked.isDirectory) {
                if (strongSelf.onToggleDirectory) {
                    strongSelf.onToggleDirectory(clicked.relativePath.UTF8String);
                }
            } else {
                if (strongSelf.onOpenFilePath) {
                    strongSelf.onOpenFilePath(clicked.fullPath.UTF8String);
                }
            }
        };

        [self.treeStack addArrangedSubview:row];
        [NSLayoutConstraint activateConstraints:@[
            [row.heightAnchor constraintEqualToConstant:26.0],
            [row.widthAnchor constraintEqualToAnchor:self.treeStack.widthAnchor]
        ]];
    }

    NSView *docView = self.scrollView.documentView;
    CGFloat contentH = MAX(200.0, entries.size() * 27.0 + 16.0);
    docView.frame = NSMakeRect(0, 0, MAX(180.0, NSWidth(self.bounds)), contentH);
}

- (void)updateSessionSourceTitle:(NSString *)title subtitle:(NSString *)subtitle {
    self.terminalButton.title = title ?: @">_  Terminal ↗";
    self.terminalSubtitleLabel.stringValue = subtitle ?: @"";
}

@end
