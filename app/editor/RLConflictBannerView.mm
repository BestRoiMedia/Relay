#import "RLConflictBannerView.h"
#import "RLTheme.h"

@interface RLConflictBannerView ()
@property (nonatomic, strong) NSTextField *messageLabel;
@end

@implementation RLConflictBannerView

- (instancetype)initWithFrame:(NSRect)frameRect {
    self = [super initWithFrame:frameRect];
    if (self) {
        [self setupUI];
    }
    return self;
}

- (void)setupUI {
    self.wantsLayer = YES;
    self.layer.backgroundColor = [RLTheme summaryBackground].CGColor;

    NSTextField *msg = [NSTextField labelWithString:@"File changed on disk while you have unsaved edits."];
    msg.font = [RLTheme uiFontOfSize:12.0 weight:NSFontWeightMedium];
    msg.textColor = [RLTheme warningColor];
    msg.lineBreakMode = NSLineBreakByTruncatingTail;
    msg.translatesAutoresizingMaskIntoConstraints = NO;
    [self addSubview:msg];
    self.messageLabel = msg;

    NSButton *compareBtn = [NSButton buttonWithTitle:@"Compare" target:self action:@selector(handleCompare:)];
    compareBtn.bezelStyle = NSBezelStyleRounded;
    compareBtn.controlSize = NSControlSizeSmall;
    compareBtn.translatesAutoresizingMaskIntoConstraints = NO;

    NSButton *reloadBtn = [NSButton buttonWithTitle:@"Reload from Disk" target:self action:@selector(handleReload:)];
    reloadBtn.bezelStyle = NSBezelStyleRounded;
    reloadBtn.controlSize = NSControlSizeSmall;
    reloadBtn.translatesAutoresizingMaskIntoConstraints = NO;

    NSButton *copyBtn = [NSButton buttonWithTitle:@"Save a Copy…" target:self action:@selector(handleSaveCopy:)];
    copyBtn.bezelStyle = NSBezelStyleRounded;
    copyBtn.controlSize = NSControlSizeSmall;
    copyBtn.translatesAutoresizingMaskIntoConstraints = NO;

    NSButton *keepBtn = [NSButton buttonWithTitle:@"Keep Mine" target:self action:@selector(handleKeepMine:)];
    keepBtn.bezelStyle = NSBezelStyleRounded;
    keepBtn.controlSize = NSControlSizeSmall;
    keepBtn.translatesAutoresizingMaskIntoConstraints = NO;

    [self addSubview:compareBtn];
    [self addSubview:reloadBtn];
    [self addSubview:copyBtn];
    [self addSubview:keepBtn];

    [NSLayoutConstraint activateConstraints:@[
        [msg.leadingAnchor constraintEqualToAnchor:self.leadingAnchor constant:12.0],
        [msg.centerYAnchor constraintEqualToAnchor:self.centerYAnchor],
        [msg.trailingAnchor constraintLessThanOrEqualToAnchor:compareBtn.leadingAnchor constant:-12.0],

        [keepBtn.trailingAnchor constraintEqualToAnchor:self.trailingAnchor constant:-12.0],
        [keepBtn.centerYAnchor constraintEqualToAnchor:self.centerYAnchor],

        [copyBtn.trailingAnchor constraintEqualToAnchor:keepBtn.leadingAnchor constant:-6.0],
        [copyBtn.centerYAnchor constraintEqualToAnchor:self.centerYAnchor],

        [reloadBtn.trailingAnchor constraintEqualToAnchor:copyBtn.leadingAnchor constant:-6.0],
        [reloadBtn.centerYAnchor constraintEqualToAnchor:self.centerYAnchor],

        [compareBtn.trailingAnchor constraintEqualToAnchor:reloadBtn.leadingAnchor constant:-6.0],
        [compareBtn.centerYAnchor constraintEqualToAnchor:self.centerYAnchor],
    ]];
}

- (void)drawRect:(NSRect)dirtyRect {
    [super drawRect:dirtyRect];
    [[RLTheme summaryBackground] setFill];
    NSRectFill(dirtyRect);

    [[RLTheme warningColor] setFill];
    NSRectFill(NSMakeRect(0.0, 0.0, NSWidth(self.bounds), 1.0));
}

- (void)setFileName:(NSString *)fileName {
    self.messageLabel.stringValue = [NSString stringWithFormat:@"“%@” changed on disk while you have unsaved edits.",
                                     fileName ?: @"File"];
}

- (void)handleCompare:(id)sender { (void)sender; if (self.onCompare) self.onCompare(); }
- (void)handleReload:(id)sender { (void)sender; if (self.onReloadFromDisk) self.onReloadFromDisk(); }
- (void)handleSaveCopy:(id)sender { (void)sender; if (self.onSaveACopy) self.onSaveACopy(); }
- (void)handleKeepMine:(id)sender { (void)sender; if (self.onKeepMine) self.onKeepMine(); }

@end
