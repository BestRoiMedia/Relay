#import "RLObservatoryViews.h"
#import "RLTopologyCanvasView.h"
#import "RLTheme.h"

namespace {

NSString *ToNSString(const std::string &s) {
    return [NSString stringWithUTF8String:s.c_str()] ?: @"";
}

NSString *FormatShortTime(const std::string &iso) {
    auto pos = iso.find('T');
    if (pos != std::string::npos && pos + 9 <= iso.size()) {
        return [NSString stringWithUTF8String:iso.substr(pos + 1, 8).c_str()] ?: @"";
    }
    return ToNSString(iso);
}

NSString *DescribeEventLabel(const relay::core::EventEnvelope &ev) {
    if (ev.kind == "session.started") return @"Started the session";
    if (ev.kind == "agent.assigned") return [NSString stringWithFormat:@"%@ assigned", ToNSString(ev.actor_id)];
    if (ev.kind == "agent.queued") return [NSString stringWithFormat:@"%@ queued", ToNSString(ev.actor_id)];
    if (ev.kind == "agent.requested" || ev.kind == "worker.requested") {
        return [NSString stringWithFormat:@"Requested %@", ToNSString(ev.actor_id)];
    }
    if (ev.kind == "file.written" || ev.kind == "file.saved") {
        std::string rel = ev.payload.contains("relativePath") && ev.payload["relativePath"].is_string()
            ? ev.payload["relativePath"].get<std::string>() : "file";
        auto slash = rel.rfind('/');
        if (slash != std::string::npos) rel = rel.substr(slash + 1);
        return [NSString stringWithFormat:@"%@ saved %@", ToNSString(ev.actor_id), ToNSString(rel)];
    }
    if (ev.kind == "test.started") return [NSString stringWithFormat:@"%@ started tests", ToNSString(ev.actor_id)];
    if (ev.kind == "test.completed") {
        int failed = (ev.payload.contains("failed") && ev.payload["failed"].is_number_integer())
            ? ev.payload["failed"].get<int>() : 0;
        return failed == 0 ? @"Ordering test passed" : @"Test failed";
    }
    if (ev.kind == "session.completed") return [NSString stringWithFormat:@"%@ completed the session", ToNSString(ev.actor_id)];
    if (ev.kind == "tool.requested") return [NSString stringWithFormat:@"%@ requested tool", ToNSString(ev.actor_id)];
    if (ev.kind == "tool.completed") return [NSString stringWithFormat:@"%@ completed tool", ToNSString(ev.actor_id)];
    if (ev.kind == "tool.failed") return [NSString stringWithFormat:@"%@ tool failed", ToNSString(ev.actor_id)];
    if (ev.kind == "permission.requested") return [NSString stringWithFormat:@"%@ waiting for permission", ToNSString(ev.actor_id)];
    if (ev.kind == "agent.update") return [NSString stringWithFormat:@"Agent update (%@)", ToNSString(ev.source)];
    if (ev.kind == "session.disconnected") return @"Session disconnected";
    if (ev.kind == "gap.detected") return @"Sequence gap detected";
    return ToNSString(ev.kind);
}

NSString *DescribeEventDetail(const relay::core::EventEnvelope &ev) {
    if (ev.kind == "session.started") return @"Started the session.";
    if (ev.kind == "agent.assigned") return @"Assigned task to worker.";
    if (ev.kind == "agent.queued") return @"Queued worker to verify changes.";
    if (ev.kind == "file.written" || ev.kind == "file.saved") {
        std::string change = ev.payload.contains("changeLabel") && ev.payload["changeLabel"].is_string()
            ? ev.payload["changeLabel"].get<std::string>() : "";
        std::string rel = ev.payload.contains("relativePath") && ev.payload["relativePath"].is_string()
            ? ev.payload["relativePath"].get<std::string>() : "file";
        auto slash = rel.rfind('/');
        if (slash != std::string::npos) rel = rel.substr(slash + 1);
        if (change == "Timestamp sort") {
            return [NSString stringWithFormat:@"Saved the timestamp sort in %@.", ToNSString(rel)];
        }
        return [NSString stringWithFormat:@"Saved %@.", ToNSString(rel)];
    }
    if (ev.kind == "test.started") return @"Started the focused test run.";
    if (ev.kind == "test.completed") {
        int failed = (ev.payload.contains("failed") && ev.payload["failed"].is_number_integer())
            ? ev.payload["failed"].get<int>() : 0;
        return failed == 0 ? @"The test passed. Exit status 0." : @"The test failed.";
    }
    if (ev.kind == "session.completed") return @"Closed the session.";
    if (ev.kind == "agent.update") {
        std::string msg = ev.payload.contains("message") && ev.payload["message"].is_string()
            ? ev.payload["message"].get<std::string>() : "Progress update";
        return ToNSString(msg);
    }
    return DescribeEventLabel(ev);
}

NSView *MakeHairline(void) {
    NSView *line = [[NSView alloc] initWithFrame:NSZeroRect];
    line.wantsLayer = YES;
    line.layer.backgroundColor = [RLTheme separatorColor].CGColor;
    line.translatesAutoresizingMaskIntoConstraints = NO;
    return line;
}

NSTextField *MakeLabel(NSString *text, NSFont *font, NSColor *color) {
    NSTextField *tf = [NSTextField labelWithString:text ?: @""];
    tf.font = font;
    tf.textColor = color;
    tf.lineBreakMode = NSLineBreakByTruncatingTail;
    tf.translatesAutoresizingMaskIntoConstraints = NO;
    return tf;
}

NSButton *MakeActionButton(NSString *title, id target, SEL action) {
    NSButton *btn = [NSButton buttonWithTitle:title target:target action:action];
    btn.bordered = NO;
    btn.wantsLayer = YES;
    btn.layer.backgroundColor = [NSColor colorWithSRGBRed:0x29/255.0 green:0x36/255.0 blue:0x3D/255.0 alpha:1.0].CGColor;
    btn.layer.borderColor = [RLTheme controlBorderColor].CGColor;
    btn.layer.borderWidth = 1.0;
    btn.layer.cornerRadius = 5.0;
    btn.contentTintColor = [RLTheme primaryText];
    btn.font = [RLTheme uiFontOfSize:11.5 weight:NSFontWeightMedium];
    btn.translatesAutoresizingMaskIntoConstraints = NO;
    return btn;
}

} // namespace

#pragma mark - RLObservatoryPaneView

@interface RLObservatoryPaneView () <NSTableViewDataSource, NSTableViewDelegate> {
    BOOL _expanded;
    relay::core::SessionSnapshot _snapshot;
    std::vector<relay::core::SessionSnapshot> _sessions;
    std::vector<relay::core::EventEnvelope> _reversedEvents;

    NSView *_signalDot;
    NSTextField *_eyebrowLabel;
    NSTextField *_titleLabel;
    NSTextField *_metaLabel;
    NSButton *_terminalLinkButton;
    NSPopUpButton *_sessionPicker;
    NSButton *_detachButton;

    RLTopologyCanvasView *_topologyCanvas;

    NSView *_summaryCard;
    NSTextField *_summaryBody;

    NSTextField *_inspectorActorLabel;
    NSTextField *_inspectorTimeLabel;
    NSTextField *_inspectorDetailLabel;
    NSButton *_sourceButton;

    NSScrollView *_historyScroll;
    NSTableView *_historyTable;

    NSTextField *_footerCountLabel;
    NSButton *_footerActionButton;
}
@end

@implementation RLObservatoryPaneView

- (BOOL)expandedObservatory {
    return _expanded;
}

- (RLTopologyCanvasView *)topologyCanvas {
    return _topologyCanvas;
}

- (instancetype)initWithExpandedObservatory:(BOOL)expanded {
    self = [super initWithFrame:NSMakeRect(0, 0, expanded ? 960 : 340, 640)];
    if (self) {
        _expanded = expanded;
        self.wantsLayer = YES;
        self.layer.backgroundColor = [RLTheme observatoryBackground].CGColor;
        [self buildHierarchy];
    }
    return self;
}

- (void)buildHierarchy {
    // Header
    NSView *header = [[NSView alloc] initWithFrame:NSZeroRect];
    header.translatesAutoresizingMaskIntoConstraints = NO;
    [self addSubview:header];

    _signalDot = [[NSView alloc] initWithFrame:NSZeroRect];
    _signalDot.wantsLayer = YES;
    _signalDot.layer.backgroundColor = [RLTheme mintAccent].CGColor;
    _signalDot.layer.cornerRadius = 3.0;
    _signalDot.translatesAutoresizingMaskIntoConstraints = NO;
    [header addSubview:_signalDot];

    _eyebrowLabel = MakeLabel(@"AGENT SESSION", [RLTheme uiFontOfSize:10.0 weight:NSFontWeightSemibold], [RLTheme mintAccent]);
    [header addSubview:_eyebrowLabel];

    _titleLabel = MakeLabel(@"Repair event ordering",
                            [RLTheme uiFontOfSize:(_expanded ? 24.0 : 20.0) weight:NSFontWeightSemibold],
                            [RLTheme primaryText]);
    [header addSubview:_titleLabel];

    _metaLabel = MakeLabel(@"Gemini  ·  2 workers",
                           [RLTheme uiFontOfSize:11.5 weight:NSFontWeightRegular],
                           [RLTheme mutedText]);
    [header addSubview:_metaLabel];

    _terminalLinkButton = [NSButton buttonWithTitle:@"Terminal ↗" target:self action:@selector(handleTerminalClick:)];
    _terminalLinkButton.bordered = NO;
    _terminalLinkButton.font = [RLTheme uiFontOfSize:11.5 weight:NSFontWeightRegular];
    _terminalLinkButton.contentTintColor = [RLTheme mutedText];
    _terminalLinkButton.translatesAutoresizingMaskIntoConstraints = NO;
    [header addSubview:_terminalLinkButton];

    _sessionPicker = [[NSPopUpButton alloc] initWithFrame:NSZeroRect pullsDown:NO];
    _sessionPicker.target = self;
    _sessionPicker.action = @selector(handleSessionPicked:);
    _sessionPicker.font = [RLTheme uiFontOfSize:11.0 weight:NSFontWeightRegular];
    _sessionPicker.hidden = YES;
    _sessionPicker.translatesAutoresizingMaskIntoConstraints = NO;
    [header addSubview:_sessionPicker];

    _detachButton = MakeActionButton(@"Show beside Terminal ↗", self, @selector(handleDetachClick:));
    _detachButton.contentTintColor = [RLTheme mintAccent];
    _detachButton.hidden = !_expanded;
    [header addSubview:_detachButton];

    NSView *headSep = MakeHairline();
    [self addSubview:headSep];

    // Topology Canvas
    _topologyCanvas = [[RLTopologyCanvasView alloc] initWithFrame:NSZeroRect];
    _topologyCanvas.expandedMode = _expanded;
    _topologyCanvas.translatesAutoresizingMaskIntoConstraints = NO;
    __weak __typeof__(self) weakSelf = self;
    _topologyCanvas.onSelectActor = ^(const std::string &actorId) {
        if (weakSelf.onSelectActor) {
            weakSelf.onSelectActor(actorId);
        }
    };
    [self addSubview:_topologyCanvas];

    // Run Summary card
    _summaryCard = [[NSView alloc] initWithFrame:NSZeroRect];
    _summaryCard.wantsLayer = YES;
    _summaryCard.layer.backgroundColor = [RLTheme summaryBackground].CGColor;
    _summaryCard.translatesAutoresizingMaskIntoConstraints = NO;
    [self addSubview:_summaryCard];

    NSView *sumTopSep = MakeHairline();
    [_summaryCard addSubview:sumTopSep];

    NSTextField *sumEyebrow = MakeLabel(@"RUN SUMMARY", [RLTheme uiFontOfSize:10.0 weight:NSFontWeightSemibold], [RLTheme mintAccent]);
    [_summaryCard addSubview:sumEyebrow];

    _summaryBody = MakeLabel(@"", [RLTheme uiFontOfSize:12.5 weight:NSFontWeightRegular], [RLTheme primaryText]);
    _summaryBody.lineBreakMode = NSLineBreakByWordWrapping;
    _summaryBody.maximumNumberOfLines = 4;
    [_summaryCard addSubview:_summaryBody];

    // Inspector
    NSView *inspector = [[NSView alloc] initWithFrame:NSZeroRect];
    inspector.translatesAutoresizingMaskIntoConstraints = NO;
    [self addSubview:inspector];

    NSView *inspSep = MakeHairline();
    [inspector addSubview:inspSep];

    NSTextField *inspEyebrow = MakeLabel(@"SELECTED AGENT", [RLTheme uiFontOfSize:10.0 weight:NSFontWeightSemibold], [RLTheme mutedText]);
    [inspector addSubview:inspEyebrow];

    _inspectorActorLabel = MakeLabel(@"", [RLTheme uiFontOfSize:15.5 weight:NSFontWeightSemibold], [RLTheme primaryText]);
    [inspector addSubview:_inspectorActorLabel];

    _inspectorTimeLabel = MakeLabel(@"", [RLTheme monoFontOfSize:11.0 weight:NSFontWeightRegular], [RLTheme mutedText]);
    [_inspectorTimeLabel setContentHuggingPriority:NSLayoutPriorityRequired forOrientation:NSLayoutConstraintOrientationHorizontal];
    [inspector addSubview:_inspectorTimeLabel];

    _inspectorDetailLabel = MakeLabel(@"", [RLTheme uiFontOfSize:12.0 weight:NSFontWeightRegular], [RLTheme mutedText]);
    _inspectorDetailLabel.lineBreakMode = NSLineBreakByWordWrapping;
    _inspectorDetailLabel.maximumNumberOfLines = 3;
    [inspector addSubview:_inspectorDetailLabel];

    _sourceButton = [NSButton buttonWithTitle:@"" target:self action:@selector(handleSourceClick:)];
    _sourceButton.bordered = NO;
    _sourceButton.font = [RLTheme monoFontOfSize:11.0 weight:NSFontWeightRegular];
    _sourceButton.contentTintColor = [RLTheme mintAccent];
    _sourceButton.translatesAutoresizingMaskIntoConstraints = NO;
    [inspector addSubview:_sourceButton];

    // Footer
    NSView *footer = [[NSView alloc] initWithFrame:NSZeroRect];
    footer.translatesAutoresizingMaskIntoConstraints = NO;
    [self addSubview:footer];

    NSView *footSep = MakeHairline();
    [footer addSubview:footSep];

    _footerCountLabel = MakeLabel(@"Event 4 of 7", [RLTheme monoFontOfSize:11.0 weight:NSFontWeightRegular], [RLTheme mutedText]);
    [footer addSubview:_footerCountLabel];

    _footerActionButton = MakeActionButton(@"Next event →", self, @selector(handleNextOrClear:));
    [footer addSubview:_footerActionButton];

    // Layout Summary card internals
    [NSLayoutConstraint activateConstraints:@[
        [sumTopSep.topAnchor constraintEqualToAnchor:_summaryCard.topAnchor],
        [sumTopSep.leadingAnchor constraintEqualToAnchor:_summaryCard.leadingAnchor],
        [sumTopSep.trailingAnchor constraintEqualToAnchor:_summaryCard.trailingAnchor],
        [sumTopSep.heightAnchor constraintEqualToConstant:1.0],

        [sumEyebrow.topAnchor constraintEqualToAnchor:_summaryCard.topAnchor constant:12.0],
        [sumEyebrow.leadingAnchor constraintEqualToAnchor:_summaryCard.leadingAnchor constant:16.0],

        [_summaryBody.topAnchor constraintEqualToAnchor:sumEyebrow.bottomAnchor constant:5.0],
        [_summaryBody.leadingAnchor constraintEqualToAnchor:_summaryCard.leadingAnchor constant:16.0],
        [_summaryBody.trailingAnchor constraintEqualToAnchor:_summaryCard.trailingAnchor constant:-16.0],
        [_summaryBody.bottomAnchor constraintEqualToAnchor:_summaryCard.bottomAnchor constant:-12.0],
    ]];

    // Layout Inspector internals
    [NSLayoutConstraint activateConstraints:@[
        [inspSep.topAnchor constraintEqualToAnchor:inspector.topAnchor],
        [inspSep.leadingAnchor constraintEqualToAnchor:inspector.leadingAnchor],
        [inspSep.trailingAnchor constraintEqualToAnchor:inspector.trailingAnchor],
        [inspSep.heightAnchor constraintEqualToConstant:1.0],

        [inspEyebrow.topAnchor constraintEqualToAnchor:inspector.topAnchor constant:12.0],
        [inspEyebrow.leadingAnchor constraintEqualToAnchor:inspector.leadingAnchor constant:16.0],

        [_inspectorActorLabel.topAnchor constraintEqualToAnchor:inspEyebrow.bottomAnchor constant:5.0],
        [_inspectorActorLabel.leadingAnchor constraintEqualToAnchor:inspector.leadingAnchor constant:16.0],

        [_inspectorTimeLabel.centerYAnchor constraintEqualToAnchor:_inspectorActorLabel.centerYAnchor],
        [_inspectorTimeLabel.trailingAnchor constraintEqualToAnchor:inspector.trailingAnchor constant:-16.0],
        [_inspectorTimeLabel.leadingAnchor constraintGreaterThanOrEqualToAnchor:_inspectorActorLabel.trailingAnchor constant:8.0],

        [_inspectorDetailLabel.topAnchor constraintEqualToAnchor:_inspectorActorLabel.bottomAnchor constant:3.0],
        [_inspectorDetailLabel.leadingAnchor constraintEqualToAnchor:inspector.leadingAnchor constant:16.0],
        [_inspectorDetailLabel.trailingAnchor constraintEqualToAnchor:inspector.trailingAnchor constant:-16.0],

        [_sourceButton.topAnchor constraintEqualToAnchor:_inspectorDetailLabel.bottomAnchor constant:6.0],
        [_sourceButton.leadingAnchor constraintEqualToAnchor:inspector.leadingAnchor constant:16.0],
        [_sourceButton.bottomAnchor constraintEqualToAnchor:inspector.bottomAnchor constant:-12.0],
    ]];

    // Layout Footer internals
    [NSLayoutConstraint activateConstraints:@[
        [footSep.topAnchor constraintEqualToAnchor:footer.topAnchor],
        [footSep.leadingAnchor constraintEqualToAnchor:footer.leadingAnchor],
        [footSep.trailingAnchor constraintEqualToAnchor:footer.trailingAnchor],
        [footSep.heightAnchor constraintEqualToConstant:1.0],

        [_footerCountLabel.centerYAnchor constraintEqualToAnchor:footer.centerYAnchor],
        [_footerCountLabel.leadingAnchor constraintEqualToAnchor:footer.leadingAnchor constant:16.0],

        [_footerActionButton.centerYAnchor constraintEqualToAnchor:footer.centerYAnchor],
        [_footerActionButton.trailingAnchor constraintEqualToAnchor:footer.trailingAnchor constant:-16.0],
        [_footerActionButton.heightAnchor constraintEqualToConstant:26.0],
        [_footerActionButton.widthAnchor constraintGreaterThanOrEqualToConstant:96.0],
        [footer.heightAnchor constraintEqualToConstant:44.0],
    ]];

    // Layout Header internals
    [NSLayoutConstraint activateConstraints:@[
        [_signalDot.leadingAnchor constraintEqualToAnchor:header.leadingAnchor constant:16.0],
        [_signalDot.topAnchor constraintEqualToAnchor:header.topAnchor constant:18.0],
        [_signalDot.widthAnchor constraintEqualToConstant:6.0],
        [_signalDot.heightAnchor constraintEqualToConstant:6.0],

        [_eyebrowLabel.centerYAnchor constraintEqualToAnchor:_signalDot.centerYAnchor],
        [_eyebrowLabel.leadingAnchor constraintEqualToAnchor:_signalDot.trailingAnchor constant:7.0],

        [_titleLabel.topAnchor constraintEqualToAnchor:_eyebrowLabel.bottomAnchor constant:5.0],
        [_titleLabel.leadingAnchor constraintEqualToAnchor:header.leadingAnchor constant:16.0],
        (_expanded
            ? [_titleLabel.trailingAnchor constraintLessThanOrEqualToAnchor:_detachButton.leadingAnchor constant:-12.0]
            : [_titleLabel.trailingAnchor constraintLessThanOrEqualToAnchor:header.trailingAnchor constant:-16.0]),

        [_metaLabel.topAnchor constraintEqualToAnchor:_titleLabel.bottomAnchor constant:3.0],
        [_metaLabel.leadingAnchor constraintEqualToAnchor:header.leadingAnchor constant:16.0],

        [_terminalLinkButton.centerYAnchor constraintEqualToAnchor:_metaLabel.centerYAnchor],
        [_terminalLinkButton.leadingAnchor constraintEqualToAnchor:_metaLabel.trailingAnchor constant:8.0],

        [_sessionPicker.topAnchor constraintEqualToAnchor:_metaLabel.bottomAnchor constant:6.0],
        [_sessionPicker.leadingAnchor constraintEqualToAnchor:header.leadingAnchor constant:16.0],
        [_sessionPicker.bottomAnchor constraintEqualToAnchor:header.bottomAnchor constant:-10.0],

        [_detachButton.topAnchor constraintEqualToAnchor:header.topAnchor constant:18.0],
        [_detachButton.trailingAnchor constraintEqualToAnchor:header.trailingAnchor constant:-16.0],
        [_detachButton.heightAnchor constraintEqualToConstant:28.0],
        [_detachButton.widthAnchor constraintGreaterThanOrEqualToConstant:168.0],
    ]];

    // Top header & separator
    [NSLayoutConstraint activateConstraints:@[
        [header.topAnchor constraintEqualToAnchor:self.topAnchor],
        [header.leadingAnchor constraintEqualToAnchor:self.leadingAnchor],
        [header.trailingAnchor constraintEqualToAnchor:self.trailingAnchor],

        [headSep.topAnchor constraintEqualToAnchor:header.bottomAnchor],
        [headSep.leadingAnchor constraintEqualToAnchor:self.leadingAnchor],
        [headSep.trailingAnchor constraintEqualToAnchor:self.trailingAnchor],
        [headSep.heightAnchor constraintEqualToConstant:1.0],
    ]];

    if (!_expanded) {
        // Workspace right pane vertical stack
        [NSLayoutConstraint activateConstraints:@[
            [_topologyCanvas.topAnchor constraintEqualToAnchor:headSep.bottomAnchor],
            [_topologyCanvas.leadingAnchor constraintEqualToAnchor:self.leadingAnchor],
            [_topologyCanvas.trailingAnchor constraintEqualToAnchor:self.trailingAnchor],
            [_topologyCanvas.heightAnchor constraintEqualToConstant:180.0],

            [_summaryCard.topAnchor constraintEqualToAnchor:_topologyCanvas.bottomAnchor],
            [_summaryCard.leadingAnchor constraintEqualToAnchor:self.leadingAnchor],
            [_summaryCard.trailingAnchor constraintEqualToAnchor:self.trailingAnchor],

            [inspector.topAnchor constraintEqualToAnchor:_summaryCard.bottomAnchor],
            [inspector.leadingAnchor constraintEqualToAnchor:self.leadingAnchor],
            [inspector.trailingAnchor constraintEqualToAnchor:self.trailingAnchor],

            [footer.topAnchor constraintGreaterThanOrEqualToAnchor:inspector.bottomAnchor],
            [footer.leadingAnchor constraintEqualToAnchor:self.leadingAnchor],
            [footer.trailingAnchor constraintEqualToAnchor:self.trailingAnchor],
            [footer.bottomAnchor constraintEqualToAnchor:self.bottomAnchor],
        ]];
    } else {
        // Full Observatory: 1.5fr left (topology + summary), 1fr right (inspector + event history + controls)
        NSView *midSep = MakeHairline();
        [self addSubview:midSep];

        NSView *eventsWrap = [[NSView alloc] initWithFrame:NSZeroRect];
        eventsWrap.translatesAutoresizingMaskIntoConstraints = NO;
        [self addSubview:eventsWrap];

        NSView *evSep = MakeHairline();
        [eventsWrap addSubview:evSep];

        NSTextField *evEyebrow = MakeLabel(@"EVENT HISTORY", [RLTheme uiFontOfSize:10.0 weight:NSFontWeightSemibold], [RLTheme mutedText]);
        [eventsWrap addSubview:evEyebrow];

        _historyTable = [[NSTableView alloc] initWithFrame:NSZeroRect];
        _historyTable.backgroundColor = [RLTheme observatoryBackground];
        _historyTable.headerView = nil;
        _historyTable.rowHeight = 24.0;
        _historyTable.intercellSpacing = NSMakeSize(6.0, 2.0);
        _historyTable.selectionHighlightStyle = NSTableViewSelectionHighlightStyleNone;
        _historyTable.dataSource = self;
        _historyTable.delegate = self;
        _historyTable.accessibilityLabel = @"Event history";

        NSTableColumn *col = [[NSTableColumn alloc] initWithIdentifier:@"EventCol"];
        col.resizingMask = NSTableColumnAutoresizingMask;
        [_historyTable addTableColumn:col];

        _historyScroll = [[NSScrollView alloc] initWithFrame:NSZeroRect];
        _historyScroll.drawsBackground = NO;
        _historyScroll.hasVerticalScroller = YES;
        _historyScroll.documentView = _historyTable;
        _historyScroll.translatesAutoresizingMaskIntoConstraints = NO;
        [eventsWrap addSubview:_historyScroll];

        [NSLayoutConstraint activateConstraints:@[
            [evSep.topAnchor constraintEqualToAnchor:eventsWrap.topAnchor],
            [evSep.leadingAnchor constraintEqualToAnchor:eventsWrap.leadingAnchor],
            [evSep.trailingAnchor constraintEqualToAnchor:eventsWrap.trailingAnchor],
            [evSep.heightAnchor constraintEqualToConstant:1.0],

            [evEyebrow.topAnchor constraintEqualToAnchor:eventsWrap.topAnchor constant:12.0],
            [evEyebrow.leadingAnchor constraintEqualToAnchor:eventsWrap.leadingAnchor constant:16.0],

            [_historyScroll.topAnchor constraintEqualToAnchor:evEyebrow.bottomAnchor constant:8.0],
            [_historyScroll.leadingAnchor constraintEqualToAnchor:eventsWrap.leadingAnchor constant:12.0],
            [_historyScroll.trailingAnchor constraintEqualToAnchor:eventsWrap.trailingAnchor constant:-12.0],
            [_historyScroll.bottomAnchor constraintEqualToAnchor:eventsWrap.bottomAnchor constant:-8.0],
        ]];

        [NSLayoutConstraint activateConstraints:@[
            // Vertical separator at 60% width (1.5fr / 1fr)
            [midSep.topAnchor constraintEqualToAnchor:headSep.bottomAnchor],
            [midSep.bottomAnchor constraintEqualToAnchor:self.bottomAnchor],
            [midSep.widthAnchor constraintEqualToConstant:1.0],
            [midSep.leadingAnchor constraintEqualToAnchor:self.leadingAnchor constant:0], // updated via multiplier below
        ]];
        // Remove the dummy leading=0 constraint and use width multiplier 0.60
        [midSep removeFromSuperview];
        [self addSubview:midSep];
        [NSLayoutConstraint activateConstraints:@[
            [midSep.topAnchor constraintEqualToAnchor:headSep.bottomAnchor],
            [midSep.bottomAnchor constraintEqualToAnchor:self.bottomAnchor],
            [midSep.widthAnchor constraintEqualToConstant:1.0],
            [NSLayoutConstraint constraintWithItem:midSep
                                         attribute:NSLayoutAttributeLeading
                                         relatedBy:NSLayoutRelationEqual
                                            toItem:self
                                         attribute:NSLayoutAttributeTrailing
                                        multiplier:0.60
                                          constant:0.0],

            [_topologyCanvas.topAnchor constraintEqualToAnchor:headSep.bottomAnchor],
            [_topologyCanvas.leadingAnchor constraintEqualToAnchor:self.leadingAnchor],
            [_topologyCanvas.trailingAnchor constraintEqualToAnchor:midSep.leadingAnchor],
            [_topologyCanvas.heightAnchor constraintGreaterThanOrEqualToConstant:280.0],

            [_summaryCard.topAnchor constraintEqualToAnchor:_topologyCanvas.bottomAnchor],
            [_summaryCard.leadingAnchor constraintEqualToAnchor:self.leadingAnchor],
            [_summaryCard.trailingAnchor constraintEqualToAnchor:midSep.leadingAnchor],
            [_summaryCard.bottomAnchor constraintEqualToAnchor:self.bottomAnchor],

            [inspector.topAnchor constraintEqualToAnchor:headSep.bottomAnchor],
            [inspector.leadingAnchor constraintEqualToAnchor:midSep.trailingAnchor],
            [inspector.trailingAnchor constraintEqualToAnchor:self.trailingAnchor],

            [eventsWrap.topAnchor constraintEqualToAnchor:inspector.bottomAnchor],
            [eventsWrap.leadingAnchor constraintEqualToAnchor:midSep.trailingAnchor],
            [eventsWrap.trailingAnchor constraintEqualToAnchor:self.trailingAnchor],
            [eventsWrap.bottomAnchor constraintEqualToAnchor:footer.topAnchor],

            [footer.leadingAnchor constraintEqualToAnchor:midSep.trailingAnchor],
            [footer.trailingAnchor constraintEqualToAnchor:self.trailingAnchor],
            [footer.bottomAnchor constraintEqualToAnchor:self.bottomAnchor],
        ]];
    }
}

- (void)updateWithSnapshot:(const relay::core::SessionSnapshot &)snapshot
               allSessions:(const std::vector<relay::core::SessionSnapshot> &)sessions {
    _snapshot = snapshot;
    _sessions = sessions;

    // Signal dot color
    if (!snapshot.is_connected) {
        _signalDot.layer.backgroundColor = [RLTheme warningColor].CGColor;
        _eyebrowLabel.stringValue = @"DISCONNECTED SESSION";
        _eyebrowLabel.textColor = [RLTheme warningColor];
    } else if (snapshot.origin == relay::core::SessionOrigin::Live) {
        _signalDot.layer.backgroundColor = [RLTheme mintAccent].CGColor;
        _eyebrowLabel.stringValue = @"LIVE SESSION";
        _eyebrowLabel.textColor = [RLTheme mintAccent];
    } else if (snapshot.origin == relay::core::SessionOrigin::Instrumented) {
        _signalDot.layer.backgroundColor = [RLTheme mintAccent].CGColor;
        _eyebrowLabel.stringValue = @"INSTRUMENTED SAMPLE";
        _eyebrowLabel.textColor = [RLTheme mintAccent];
    } else {
        _signalDot.layer.backgroundColor = [RLTheme mintAccent].CGColor;
        _eyebrowLabel.stringValue = @"AGENT SESSION";
        _eyebrowLabel.textColor = [RLTheme mintAccent];
    }

    _titleLabel.stringValue = snapshot.title.empty() ? @"Relay Session" : ToNSString(snapshot.title);

    std::string coordName = snapshot.actors.empty() ? "Coordinator" : snapshot.actors.front().actor_id;
    size_t workerCount = snapshot.actors.size() > 1 ? (snapshot.actors.size() - 1) : 0;
    _metaLabel.stringValue = [NSString stringWithFormat:@"%@  ·  %zu %@  ·",
                              ToNSString(coordName),
                              workerCount,
                              workerCount == 1 ? @"worker" : @"workers"];

    NSString *termText = snapshot.terminal_label.empty() ? @"Terminal ↗" : [NSString stringWithFormat:@"%@ ↗", ToNSString(snapshot.terminal_label)];
    _terminalLinkButton.title = termText;

    // Session Picker (shown when multiple sessions exist — distinguishes by terminal + start time, never folder alone)
    if (sessions.size() > 1) {
        _sessionPicker.hidden = NO;
        [_sessionPicker removeAllItems];
        NSInteger selectedIdx = 0;
        for (size_t i = 0; i < sessions.size(); ++i) {
            const auto &s = sessions[i];
            NSString *label = [NSString stringWithFormat:@"%@ (%@ · %@)",
                               s.title.empty() ? ToNSString(s.run_id) : ToNSString(s.title),
                               s.tty.empty() ? ToNSString(s.terminal_label) : ToNSString(s.tty),
                               FormatShortTime(s.started_at)];
            [_sessionPicker addItemWithTitle:label];
            if (s.run_id == snapshot.run_id) {
                selectedIdx = static_cast<NSInteger>(i);
            }
        }
        [_sessionPicker selectItemAtIndex:selectedIdx];
    } else {
        _sessionPicker.hidden = YES;
    }

    [_topologyCanvas updateWithSnapshot:snapshot];

    _summaryBody.stringValue = snapshot.summary_text.empty()
        ? @"Waiting for session events."
        : ToNSString(snapshot.summary_text);

    // Selected event / agent inspector
    const relay::core::EventEnvelope *selectedEv = nullptr;
    for (const auto &ev : snapshot.events) {
        if (ev.event_id == snapshot.selected_event_id) {
            selectedEv = &ev;
            break;
        }
    }

    if (selectedEv) {
        _inspectorActorLabel.stringValue = selectedEv->actor_id.empty() ? @"Session" : ToNSString(selectedEv->actor_id);
        _inspectorTimeLabel.stringValue = FormatShortTime(selectedEv->observed_at);
        _inspectorDetailLabel.stringValue = DescribeEventDetail(*selectedEv);
    } else if (!snapshot.selected_actor_id.empty()) {
        _inspectorActorLabel.stringValue = ToNSString(snapshot.selected_actor_id);
        _inspectorTimeLabel.stringValue = @"";
        _inspectorDetailLabel.stringValue = @"Selected actor.";
    } else {
        _inspectorActorLabel.stringValue = @"No selection";
        _inspectorTimeLabel.stringValue = @"";
        _inspectorDetailLabel.stringValue = @"Select an actor or event.";
    }

    if (snapshot.selected_file_reference.has_value()) {
        const auto &ref = *snapshot.selected_file_reference;
        std::string name = ref.relative_path;
        auto slash = name.rfind('/');
        if (slash != std::string::npos) name = name.substr(slash + 1);
        if (ref.line.has_value()) {
            _sourceButton.title = [NSString stringWithFormat:@"%@:%d ↗", ToNSString(name), *ref.line];
        } else {
            _sourceButton.title = [NSString stringWithFormat:@"%@ ↗", ToNSString(name)];
        }
        _sourceButton.hidden = NO;
    } else {
        _sourceButton.hidden = YES;
    }

    // Footer controls
    if (snapshot.origin == relay::core::SessionOrigin::Simulated && snapshot.replay_total > 0) {
        _footerCountLabel.stringValue = [NSString stringWithFormat:@"Event %zu of %zu",
                                         snapshot.replay_index, snapshot.replay_total];
        _footerActionButton.title = (snapshot.replay_index >= snapshot.replay_total)
            ? @"Replay session ↺"
            : @"Next event →";
    } else {
        _footerCountLabel.stringValue = [NSString stringWithFormat:@"%zu events", snapshot.total_ingested_count];
        _footerActionButton.title = @"Clear history";
    }

    if (_expanded && _historyTable) {
        _reversedEvents.assign(snapshot.events.rbegin(), snapshot.events.rend());
        [_historyTable reloadData];
    }
}

#pragma mark - Actions

- (void)handleTerminalClick:(id)sender {
    if (self.onOpenTerminal) self.onOpenTerminal();
}

- (void)handleSessionPicked:(id)sender {
    NSInteger idx = _sessionPicker.indexOfSelectedItem;
    if (idx >= 0 && static_cast<size_t>(idx) < _sessions.size() && self.onSelectSession) {
        self.onSelectSession(_sessions[static_cast<size_t>(idx)].run_id);
    }
}

- (void)handleDetachClick:(id)sender {
    if (self.onDetachRequested) self.onDetachRequested();
}

- (void)handleSourceClick:(id)sender {
    if (self.onOpenSourceReference) self.onOpenSourceReference();
}

- (void)handleNextOrClear:(id)sender {
    if (self.onNextOrClear) self.onNextOrClear();
}

#pragma mark - Event History NSTableView

- (NSInteger)numberOfRowsInTableView:(NSTableView *)tableView {
    return static_cast<NSInteger>(_reversedEvents.size());
}

- (NSView *)tableView:(NSTableView *)tableView viewForTableColumn:(NSTableColumn *)tableColumn row:(NSInteger)row {
    if (row < 0 || static_cast<size_t>(row) >= _reversedEvents.size()) return nil;
    const auto &ev = _reversedEvents[static_cast<size_t>(row)];
    const bool isSelected = (ev.event_id == _snapshot.selected_event_id);

    NSTableCellView *cell = [tableView makeViewWithIdentifier:@"EventCell" owner:self];
    if (!cell) {
        cell = [[NSTableCellView alloc] initWithFrame:NSMakeRect(0, 0, 300, 24)];
        cell.identifier = @"EventCell";
        NSTextField *timeTf = MakeLabel(@"", [RLTheme monoFontOfSize:11.0 weight:NSFontWeightRegular], [RLTheme mutedText]);
        timeTf.tag = 1;
        NSTextField *msgTf = MakeLabel(@"", [RLTheme uiFontOfSize:12.0 weight:NSFontWeightRegular], [RLTheme primaryText]);
        msgTf.tag = 2;
        [cell addSubview:timeTf];
        [cell addSubview:msgTf];
        [NSLayoutConstraint activateConstraints:@[
            [timeTf.leadingAnchor constraintEqualToAnchor:cell.leadingAnchor constant:4.0],
            [timeTf.centerYAnchor constraintEqualToAnchor:cell.centerYAnchor],
            [timeTf.widthAnchor constraintEqualToConstant:62.0],
            [msgTf.leadingAnchor constraintEqualToAnchor:timeTf.trailingAnchor constant:6.0],
            [msgTf.trailingAnchor constraintEqualToAnchor:cell.trailingAnchor constant:-4.0],
            [msgTf.centerYAnchor constraintEqualToAnchor:cell.centerYAnchor],
        ]];
    }

    NSTextField *timeTf = [cell viewWithTag:1];
    NSTextField *msgTf = [cell viewWithTag:2];
    timeTf.stringValue = FormatShortTime(ev.observed_at);
    msgTf.stringValue = DescribeEventLabel(ev);
    msgTf.textColor = isSelected ? [RLTheme mintAccent] : [RLTheme primaryText];
    return cell;
}

- (void)tableViewSelectionDidChange:(NSNotification *)notification {
    NSInteger row = _historyTable.selectedRow;
    if (row >= 0 && static_cast<size_t>(row) < _reversedEvents.size() && self.onSelectEvent) {
        self.onSelectEvent(_reversedEvents[static_cast<size_t>(row)].event_id);
    }
}

@end

#pragma mark - RLCompanionWindowController

@interface RLCompanionWindowController () {
    NSTextField *_eyebrowLabel;
    NSTextField *_titleLabel;
    NSTextField *_summaryBody;
    NSTextField *_agentNameLabel;
    NSTextField *_agentDetailLabel;
    NSTextField *_countLabel;
    NSButton *_actionButton;
    NSButton *_keepOnTopButton;
    NSButton *_redockButton;
    BOOL _hasStoredFrame;
}
@end

@implementation RLCompanionWindowController

- (instancetype)init {
    NSRect frame = NSMakeRect(920, 260, 340, 410);
    NSPanel *panel = [[NSPanel alloc] initWithContentRect:frame
                                                styleMask:(NSWindowStyleMaskTitled |
                                                           NSWindowStyleMaskClosable |
                                                           NSWindowStyleMaskResizable |
                                                           NSWindowStyleMaskNonactivatingPanel)
                                                  backing:NSBackingStoreBuffered
                                                    defer:NO];
    panel.title = @"Relay Companion";
    panel.backgroundColor = [RLTheme companionBackground];
    panel.titlebarAppearsTransparent = YES;
    panel.floatingPanel = NO;
    panel.hidesOnDeactivate = NO;
    panel.releasedWhenClosed = NO;

    self = [super initWithWindow:panel];
    if (self) {
        panel.delegate = self;
        [self buildUI];
    }
    return self;
}

- (void)buildUI {
    NSView *root = self.window.contentView;
    root.wantsLayer = YES;
    root.layer.backgroundColor = [RLTheme companionBackground].CGColor;

    // Companion header (#25323A)
    NSView *topBar = [[NSView alloc] initWithFrame:NSZeroRect];
    topBar.wantsLayer = YES;
    topBar.layer.backgroundColor = [RLTheme companionHeader].CGColor;
    topBar.translatesAutoresizingMaskIntoConstraints = NO;
    [root addSubview:topBar];

    NSTextField *brand = MakeLabel(@"Relay", [RLTheme uiFontOfSize:13.0 weight:NSFontWeightSemibold], [RLTheme primaryText]);
    NSTextField *sub = MakeLabel(@"Companion", [RLTheme uiFontOfSize:11.5 weight:NSFontWeightRegular], [RLTheme mutedText]);
    _keepOnTopButton = [NSButton checkboxWithTitle:@"Keep on Top" target:self action:@selector(handleKeepOnTop:)];
    _keepOnTopButton.font = [RLTheme uiFontOfSize:11.0 weight:NSFontWeightRegular];
    _keepOnTopButton.contentTintColor = [RLTheme mutedText];
    _keepOnTopButton.translatesAutoresizingMaskIntoConstraints = NO;

    [topBar addSubview:brand];
    [topBar addSubview:sub];
    [topBar addSubview:_keepOnTopButton];

    NSView *topSep = MakeHairline();
    [root addSubview:topSep];

    // Session header
    _eyebrowLabel = MakeLabel(@"● TERMINAL · TTYS004", [RLTheme uiFontOfSize:10.0 weight:NSFontWeightSemibold], [RLTheme mintAccent]);
    _titleLabel = MakeLabel(@"Repair event ordering", [RLTheme uiFontOfSize:18.0 weight:NSFontWeightSemibold], [RLTheme primaryText]);
    [root addSubview:_eyebrowLabel];
    [root addSubview:_titleLabel];

    // Run summary card
    NSView *sumCard = [[NSView alloc] initWithFrame:NSZeroRect];
    sumCard.wantsLayer = YES;
    sumCard.layer.backgroundColor = [RLTheme summaryBackground].CGColor;
    sumCard.translatesAutoresizingMaskIntoConstraints = NO;
    [root addSubview:sumCard];

    NSTextField *sumEyebrow = MakeLabel(@"RUN SUMMARY", [RLTheme uiFontOfSize:10.0 weight:NSFontWeightSemibold], [RLTheme mintAccent]);
    _summaryBody = MakeLabel(@"", [RLTheme uiFontOfSize:12.5 weight:NSFontWeightRegular], [RLTheme primaryText]);
    _summaryBody.lineBreakMode = NSLineBreakByWordWrapping;
    _summaryBody.maximumNumberOfLines = 4;
    [sumCard addSubview:sumEyebrow];
    [sumCard addSubview:_summaryBody];

    // Selected agent
    NSTextField *agEyebrow = MakeLabel(@"SELECTED AGENT", [RLTheme uiFontOfSize:10.0 weight:NSFontWeightSemibold], [RLTheme mutedText]);
    _agentNameLabel = MakeLabel(@"", [RLTheme uiFontOfSize:14.5 weight:NSFontWeightSemibold], [RLTheme primaryText]);
    _agentDetailLabel = MakeLabel(@"", [RLTheme uiFontOfSize:12.0 weight:NSFontWeightRegular], [RLTheme mutedText]);
    _agentDetailLabel.lineBreakMode = NSLineBreakByWordWrapping;
    _agentDetailLabel.maximumNumberOfLines = 3;
    [root addSubview:agEyebrow];
    [root addSubview:_agentNameLabel];
    [root addSubview:_agentDetailLabel];

    // Controls
    NSView *ctrlSep = MakeHairline();
    [root addSubview:ctrlSep];

    _countLabel = MakeLabel(@"Event 4 of 7", [RLTheme monoFontOfSize:11.0 weight:NSFontWeightRegular], [RLTheme mutedText]);
    _actionButton = MakeActionButton(@"Next event →", self, @selector(handleNextOrClear:));
    [root addSubview:_countLabel];
    [root addSubview:_actionButton];

    // Redock button
    NSView *redockSep = MakeHairline();
    [root addSubview:redockSep];

    _redockButton = [NSButton buttonWithTitle:@"↙  Redock in Observatory" target:self action:@selector(handleRedock:)];
    _redockButton.bordered = NO;
    _redockButton.font = [RLTheme uiFontOfSize:12.0 weight:NSFontWeightMedium];
    _redockButton.contentTintColor = [RLTheme mintAccent];
    _redockButton.translatesAutoresizingMaskIntoConstraints = NO;
    [root addSubview:_redockButton];

    [NSLayoutConstraint activateConstraints:@[
        [topBar.topAnchor constraintEqualToAnchor:root.topAnchor],
        [topBar.leadingAnchor constraintEqualToAnchor:root.leadingAnchor],
        [topBar.trailingAnchor constraintEqualToAnchor:root.trailingAnchor],
        [topBar.heightAnchor constraintEqualToConstant:36.0],

        [brand.centerYAnchor constraintEqualToAnchor:topBar.centerYAnchor],
        [brand.leadingAnchor constraintEqualToAnchor:topBar.leadingAnchor constant:14.0],
        [sub.centerYAnchor constraintEqualToAnchor:topBar.centerYAnchor],
        [sub.leadingAnchor constraintEqualToAnchor:brand.trailingAnchor constant:8.0],
        [_keepOnTopButton.centerYAnchor constraintEqualToAnchor:topBar.centerYAnchor],
        [_keepOnTopButton.trailingAnchor constraintEqualToAnchor:topBar.trailingAnchor constant:-12.0],

        [topSep.topAnchor constraintEqualToAnchor:topBar.bottomAnchor],
        [topSep.leadingAnchor constraintEqualToAnchor:root.leadingAnchor],
        [topSep.trailingAnchor constraintEqualToAnchor:root.trailingAnchor],
        [topSep.heightAnchor constraintEqualToConstant:1.0],

        [_eyebrowLabel.topAnchor constraintEqualToAnchor:topSep.bottomAnchor constant:14.0],
        [_eyebrowLabel.leadingAnchor constraintEqualToAnchor:root.leadingAnchor constant:16.0],
        [_titleLabel.topAnchor constraintEqualToAnchor:_eyebrowLabel.bottomAnchor constant:5.0],
        [_titleLabel.leadingAnchor constraintEqualToAnchor:root.leadingAnchor constant:16.0],
        [_titleLabel.trailingAnchor constraintEqualToAnchor:root.trailingAnchor constant:-16.0],

        [sumCard.topAnchor constraintEqualToAnchor:_titleLabel.bottomAnchor constant:14.0],
        [sumCard.leadingAnchor constraintEqualToAnchor:root.leadingAnchor],
        [sumCard.trailingAnchor constraintEqualToAnchor:root.trailingAnchor],
        [sumEyebrow.topAnchor constraintEqualToAnchor:sumCard.topAnchor constant:12.0],
        [sumEyebrow.leadingAnchor constraintEqualToAnchor:sumCard.leadingAnchor constant:16.0],
        [_summaryBody.topAnchor constraintEqualToAnchor:sumEyebrow.bottomAnchor constant:5.0],
        [_summaryBody.leadingAnchor constraintEqualToAnchor:sumCard.leadingAnchor constant:16.0],
        [_summaryBody.trailingAnchor constraintEqualToAnchor:sumCard.trailingAnchor constant:-16.0],
        [_summaryBody.bottomAnchor constraintEqualToAnchor:sumCard.bottomAnchor constant:-12.0],

        [agEyebrow.topAnchor constraintEqualToAnchor:sumCard.bottomAnchor constant:14.0],
        [agEyebrow.leadingAnchor constraintEqualToAnchor:root.leadingAnchor constant:16.0],
        [_agentNameLabel.topAnchor constraintEqualToAnchor:agEyebrow.bottomAnchor constant:5.0],
        [_agentNameLabel.leadingAnchor constraintEqualToAnchor:root.leadingAnchor constant:16.0],
        [_agentDetailLabel.topAnchor constraintEqualToAnchor:_agentNameLabel.bottomAnchor constant:3.0],
        [_agentDetailLabel.leadingAnchor constraintEqualToAnchor:root.leadingAnchor constant:16.0],
        [_agentDetailLabel.trailingAnchor constraintEqualToAnchor:root.trailingAnchor constant:-16.0],

        [ctrlSep.topAnchor constraintGreaterThanOrEqualToAnchor:_agentDetailLabel.bottomAnchor constant:14.0],
        [ctrlSep.leadingAnchor constraintEqualToAnchor:root.leadingAnchor],
        [ctrlSep.trailingAnchor constraintEqualToAnchor:root.trailingAnchor],
        [ctrlSep.heightAnchor constraintEqualToConstant:1.0],

        [_countLabel.topAnchor constraintEqualToAnchor:ctrlSep.bottomAnchor constant:12.0],
        [_countLabel.leadingAnchor constraintEqualToAnchor:root.leadingAnchor constant:16.0],
        [_actionButton.centerYAnchor constraintEqualToAnchor:_countLabel.centerYAnchor],
        [_actionButton.trailingAnchor constraintEqualToAnchor:root.trailingAnchor constant:-16.0],
        [_actionButton.heightAnchor constraintEqualToConstant:26.0],
        [_actionButton.widthAnchor constraintGreaterThanOrEqualToConstant:96.0],

        [redockSep.topAnchor constraintEqualToAnchor:_countLabel.bottomAnchor constant:12.0],
        [redockSep.leadingAnchor constraintEqualToAnchor:root.leadingAnchor],
        [redockSep.trailingAnchor constraintEqualToAnchor:root.trailingAnchor],
        [redockSep.heightAnchor constraintEqualToConstant:1.0],

        [_redockButton.topAnchor constraintEqualToAnchor:redockSep.bottomAnchor],
        [_redockButton.leadingAnchor constraintEqualToAnchor:root.leadingAnchor],
        [_redockButton.trailingAnchor constraintEqualToAnchor:root.trailingAnchor],
        [_redockButton.bottomAnchor constraintEqualToAnchor:root.bottomAnchor],
        [_redockButton.heightAnchor constraintEqualToConstant:36.0],
    ]];
}

- (void)setKeepOnTop:(BOOL)keepOnTop {
    _keepOnTop = keepOnTop;
    _keepOnTopButton.state = keepOnTop ? NSControlStateValueOn : NSControlStateValueOff;
    self.window.level = keepOnTop ? NSFloatingWindowLevel : NSNormalWindowLevel;
}

- (void)updateWithSnapshot:(const relay::core::SessionSnapshot &)snapshot {
    NSString *tty = snapshot.tty.empty() ? @"TTYS004" : [ToNSString(snapshot.tty) uppercaseString];
    NSString *term = snapshot.terminal_label.empty() ? @"TERMINAL" : [ToNSString(snapshot.terminal_label) uppercaseString];
    _eyebrowLabel.stringValue = [NSString stringWithFormat:@"● %@ · %@", term, tty];
    _titleLabel.stringValue = snapshot.title.empty() ? @"Relay Session" : ToNSString(snapshot.title);
    _summaryBody.stringValue = snapshot.summary_text.empty() ? @"Waiting for session events." : ToNSString(snapshot.summary_text);

    const relay::core::EventEnvelope *selectedEv = nullptr;
    for (const auto &ev : snapshot.events) {
        if (ev.event_id == snapshot.selected_event_id) {
            selectedEv = &ev;
            break;
        }
    }
    if (selectedEv) {
        _agentNameLabel.stringValue = selectedEv->actor_id.empty() ? @"Session" : ToNSString(selectedEv->actor_id);
        _agentDetailLabel.stringValue = DescribeEventDetail(*selectedEv);
    } else {
        _agentNameLabel.stringValue = snapshot.selected_actor_id.empty() ? @"No selection" : ToNSString(snapshot.selected_actor_id);
        _agentDetailLabel.stringValue = @"";
    }

    if (snapshot.origin == relay::core::SessionOrigin::Simulated && snapshot.replay_total > 0) {
        _countLabel.stringValue = [NSString stringWithFormat:@"Event %zu of %zu", snapshot.replay_index, snapshot.replay_total];
        _actionButton.title = (snapshot.replay_index >= snapshot.replay_total) ? @"Replay session ↺" : @"Next event →";
    } else {
        _countLabel.stringValue = [NSString stringWithFormat:@"%zu events", snapshot.total_ingested_count];
        _actionButton.title = @"Clear history";
    }
}

- (void)showCompanionStealingFocus:(BOOL)stealFocus {
    if (stealFocus) {
        [self.window makeKeyAndOrderFront:nil];
    } else {
        // Non-activating reveal so Terminal keeps keyboard focus
        [self.window orderFrontRegardless];
    }
    _hasStoredFrame = YES;
}

- (void)handleKeepOnTop:(id)sender {
    BOOL on = (_keepOnTopButton.state == NSControlStateValueOn);
    self.keepOnTop = on;
    if (self.onKeepOnTopChanged) self.onKeepOnTopChanged(on);
}

- (void)handleNextOrClear:(id)sender {
    if (self.onNextOrClear) self.onNextOrClear();
}

- (void)handleRedock:(id)sender {
    if (self.onRedockRequested) self.onRedockRequested();
}

- (void)windowWillClose:(NSNotification *)notification {
    if (self.onDidClose) self.onDidClose();
}

@end
