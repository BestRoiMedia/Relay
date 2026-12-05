#import "RLTabStripView.h"
#import "RLTheme.h"

@interface RLTabItemView : NSView
@property (nonatomic, assign) uint64_t documentId;
@property (nonatomic, copy, nullable) void (^onSelect)(uint64_t docId);
@property (nonatomic, copy, nullable) void (^onClose)(uint64_t docId);
@end

@implementation RLTabItemView

- (instancetype)initWithDocument:(const std::shared_ptr<relay::documents::DocumentModel> &)doc
                        isActive:(BOOL)isActive {
    self = [super initWithFrame:NSZeroRect];
    if (self) {
        self.wantsLayer = YES;
        self.layer.backgroundColor = (isActive ? [RLTheme editorBackground] : [RLTheme tabBarBackground]).CGColor;
        _documentId = doc->id();

        if (isActive) {
            NSView *mintBar = [[NSView alloc] initWithFrame:NSZeroRect];
            mintBar.wantsLayer = YES;
            mintBar.layer.backgroundColor = [RLTheme mintAccent].CGColor;
            mintBar.translatesAutoresizingMaskIntoConstraints = NO;
            [self addSubview:mintBar];
            [NSLayoutConstraint activateConstraints:@[
                [mintBar.topAnchor constraintEqualToAnchor:self.topAnchor],
                [mintBar.leadingAnchor constraintEqualToAnchor:self.leadingAnchor],
                [mintBar.trailingAnchor constraintEqualToAnchor:self.trailingAnchor],
                [mintBar.heightAnchor constraintEqualToConstant:2.0]
            ]];
        }

        NSView *rightSep = [[NSView alloc] initWithFrame:NSZeroRect];
        rightSep.wantsLayer = YES;
        rightSep.layer.backgroundColor = [RLTheme separatorColor].CGColor;
        rightSep.translatesAutoresizingMaskIntoConstraints = NO;
        [self addSubview:rightSep];
        [NSLayoutConstraint activateConstraints:@[
            [rightSep.topAnchor constraintEqualToAnchor:self.topAnchor],
            [rightSep.bottomAnchor constraintEqualToAnchor:self.bottomAnchor],
            [rightSep.trailingAnchor constraintEqualToAnchor:self.trailingAnchor],
            [rightSep.widthAnchor constraintEqualToConstant:1.0]
        ]];

        auto badge = doc->file_path().has_value()
                         ? relay::documents::ProjectTree::badge_for_path(*doc->file_path())
                         : relay::documents::FileBadge::Other;
        NSString *badgeText = @"◦";
        NSColor *badgeColor = [RLTheme mutedText];
        switch (badge) {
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
                badgeColor = [RLTheme mutedText];
                break;
        }

        NSTextField *badgeLbl = [NSTextField labelWithString:badgeText];
        badgeLbl.font = [RLTheme monoFontOfSize:10.5 weight:NSFontWeightBold];
        badgeLbl.textColor = badgeColor;
        badgeLbl.translatesAutoresizingMaskIntoConstraints = NO;
        [self addSubview:badgeLbl];

        NSString *title = [NSString stringWithUTF8String:doc->display_name().c_str()] ?: @"Untitled";
        NSTextField *titleLbl = [NSTextField labelWithString:title];
        titleLbl.font = [RLTheme uiFontOfSize:12.0 weight:isActive ? NSFontWeightMedium : NSFontWeightRegular];
        titleLbl.textColor = isActive ? [RLTheme primaryText] : [RLTheme mutedText];
        titleLbl.lineBreakMode = NSLineBreakByTruncatingTail;
        titleLbl.translatesAutoresizingMaskIntoConstraints = NO;
        [self addSubview:titleLbl];

        NSButton *closeBtn = [NSButton buttonWithTitle:@"×" target:self action:@selector(handleClose:)];
        closeBtn.bordered = NO;
        closeBtn.font = [RLTheme uiFontOfSize:13.0 weight:NSFontWeightRegular];
        closeBtn.contentTintColor = [RLTheme mutedText];
        closeBtn.translatesAutoresizingMaskIntoConstraints = NO;
        [self addSubview:closeBtn];

        if (doc->is_dirty()) {
            NSTextField *dirtyDot = [NSTextField labelWithString:@"•"];
            dirtyDot.font = [RLTheme uiFontOfSize:13.0 weight:NSFontWeightBold];
            dirtyDot.textColor = [RLTheme goldBadgeColor];
            dirtyDot.translatesAutoresizingMaskIntoConstraints = NO;
            [self addSubview:dirtyDot];
            [NSLayoutConstraint activateConstraints:@[
                [dirtyDot.trailingAnchor constraintEqualToAnchor:closeBtn.leadingAnchor constant:-2.0],
                [dirtyDot.centerYAnchor constraintEqualToAnchor:self.centerYAnchor],
                [titleLbl.trailingAnchor constraintLessThanOrEqualToAnchor:dirtyDot.leadingAnchor constant:-4.0],
            ]];
        } else {
            [titleLbl.trailingAnchor constraintLessThanOrEqualToAnchor:closeBtn.leadingAnchor constant:-4.0].active = YES;
        }

        [NSLayoutConstraint activateConstraints:@[
            [badgeLbl.leadingAnchor constraintEqualToAnchor:self.leadingAnchor constant:12.0],
            [badgeLbl.centerYAnchor constraintEqualToAnchor:self.centerYAnchor],

            [titleLbl.leadingAnchor constraintEqualToAnchor:badgeLbl.trailingAnchor constant:6.0],
            [titleLbl.centerYAnchor constraintEqualToAnchor:self.centerYAnchor],

            [closeBtn.trailingAnchor constraintEqualToAnchor:self.trailingAnchor constant:-6.0],
            [closeBtn.centerYAnchor constraintEqualToAnchor:self.centerYAnchor],
            [closeBtn.widthAnchor constraintEqualToConstant:16.0],
            [closeBtn.heightAnchor constraintEqualToConstant:16.0],
        ]];
    }
    return self;
}

- (void)handleClose:(id)sender {
    (void)sender;
    if (self.onClose) {
        self.onClose(self.documentId);
    }
}

- (void)mouseDown:(NSEvent *)event {
    (void)event;
    if (self.onSelect) {
        self.onSelect(self.documentId);
    }
}

@end

@interface RLNewTabButton : NSButton
@property (nonatomic, assign) BOOL hovered;
@end

@implementation RLNewTabButton

- (instancetype)initWithFrame:(NSRect)frameRect {
    self = [super initWithFrame:frameRect];
    if (self) {
        self.bordered = NO;
        self.wantsLayer = YES;
        self.title = @"+";
        self.font = [RLTheme uiFontOfSize:15.0 weight:NSFontWeightRegular];
        self.contentTintColor = [RLTheme mutedText];
        self.toolTip = @"New Untitled Tab (⌘N)";
        [self setAccessibilityLabel:@"New Untitled Tab"];
        self.layer.cornerRadius = 4.0;
    }
    return self;
}

- (void)updateTrackingAreas {
    [super updateTrackingAreas];
    for (NSTrackingArea *area in [self.trackingAreas copy]) {
        [self removeTrackingArea:area];
    }
    NSTrackingArea *ta = [[NSTrackingArea alloc]
        initWithRect:self.bounds
             options:(NSTrackingMouseEnteredAndExited | NSTrackingActiveInKeyWindow | NSTrackingInVisibleRect)
               owner:self
            userInfo:nil];
    [self addTrackingArea:ta];
}

- (void)mouseEntered:(NSEvent *)event {
    (void)event;
    self.hovered = YES;
    self.contentTintColor = [RLTheme primaryText];
    self.layer.backgroundColor = [RLTheme raisedSurface].CGColor;
}

- (void)mouseExited:(NSEvent *)event {
    (void)event;
    self.hovered = NO;
    self.contentTintColor = [RLTheme mutedText];
    self.layer.backgroundColor = [NSColor clearColor].CGColor;
}

@end

@interface RLTabStripView ()
@property (nonatomic, strong) NSStackView *stackView;
@property (nonatomic, strong) RLNewTabButton *addTabButton;
@end

@implementation RLTabStripView

- (instancetype)initWithFrame:(NSRect)frameRect {
    self = [super initWithFrame:frameRect];
    if (self) {
        self.wantsLayer = YES;
        self.layer.backgroundColor = [RLTheme tabBarBackground].CGColor;

        NSStackView *stack = [[NSStackView alloc] initWithFrame:NSZeroRect];
        stack.orientation = NSUserInterfaceLayoutOrientationHorizontal;
        stack.spacing = 0.0;
        stack.alignment = NSLayoutAttributeTop;
        stack.translatesAutoresizingMaskIntoConstraints = NO;
        [self addSubview:stack];
        self.stackView = stack;

        RLNewTabButton *addBtn = [[RLNewTabButton alloc] initWithFrame:NSZeroRect];
        addBtn.target = self;
        addBtn.action = @selector(handleNewTab:);
        addBtn.translatesAutoresizingMaskIntoConstraints = NO;
        [self addSubview:addBtn];
        self.addTabButton = addBtn;

        NSView *bottomBorder = [[NSView alloc] initWithFrame:NSZeroRect];
        bottomBorder.wantsLayer = YES;
        bottomBorder.layer.backgroundColor = [RLTheme separatorColor].CGColor;
        bottomBorder.translatesAutoresizingMaskIntoConstraints = NO;
        [self addSubview:bottomBorder];

        [NSLayoutConstraint activateConstraints:@[
            [stack.leadingAnchor constraintEqualToAnchor:self.leadingAnchor],
            [stack.topAnchor constraintEqualToAnchor:self.topAnchor],
            [stack.bottomAnchor constraintEqualToAnchor:self.bottomAnchor constant:-1.0],

            [addBtn.leadingAnchor constraintEqualToAnchor:stack.trailingAnchor constant:6.0],
            [addBtn.trailingAnchor constraintLessThanOrEqualToAnchor:self.trailingAnchor constant:-6.0],
            [addBtn.centerYAnchor constraintEqualToAnchor:stack.centerYAnchor],
            [addBtn.widthAnchor constraintEqualToConstant:26.0],
            [addBtn.heightAnchor constraintEqualToConstant:24.0],

            [bottomBorder.leadingAnchor constraintEqualToAnchor:self.leadingAnchor],
            [bottomBorder.trailingAnchor constraintEqualToAnchor:self.trailingAnchor],
            [bottomBorder.bottomAnchor constraintEqualToAnchor:self.bottomAnchor],
            [bottomBorder.heightAnchor constraintEqualToConstant:1.0],
        ]];
    }
    return self;
}

- (void)handleNewTab:(id)sender {
    (void)sender;
    if (self.onNewTab) {
        self.onNewTab();
    }
}

- (void)reloadWithDocuments:(const std::vector<std::shared_ptr<relay::documents::DocumentModel>> &)docs
           activeDocumentId:(uint64_t)activeId {
    for (NSView *sub in [self.stackView.arrangedSubviews copy]) {
        [self.stackView removeArrangedSubview:sub];
        [sub removeFromSuperview];
    }

    for (const auto &doc : docs) {
        RLTabItemView *item = [[RLTabItemView alloc] initWithDocument:doc isActive:(doc->id() == activeId)];
        item.translatesAutoresizingMaskIntoConstraints = NO;
        item.onSelect = self.onSelectTab;
        item.onClose = self.onCloseTab;

        NSString *title = [NSString stringWithUTF8String:doc->display_name().c_str()] ?: @"Untitled";
        NSFont *f = [RLTheme uiFontOfSize:12.0 weight:NSFontWeightMedium];
        CGFloat textW = [title sizeWithAttributes:@{NSFontAttributeName: f}].width;
        CGFloat width = MAX(112.0, MIN(220.0, textW + 68.0));

        [self.stackView addArrangedSubview:item];
        [NSLayoutConstraint activateConstraints:@[
            [item.widthAnchor constraintEqualToConstant:width],
            [item.heightAnchor constraintEqualToAnchor:self.stackView.heightAnchor]
        ]];
    }
}

@end
