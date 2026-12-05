#import "RLFindBarView.h"
#import "RLTheme.h"

@interface RLFindBarView () <NSTextFieldDelegate>
@property (nonatomic, strong) NSTextField *searchField;
@property (nonatomic, strong) NSButton *caseButton;
@property (nonatomic, strong) NSTextField *statusLabel;
@end

@implementation RLFindBarView

- (instancetype)initWithFrame:(NSRect)frameRect {
    self = [super initWithFrame:frameRect];
    if (self) {
        [self setupUI];
    }
    return self;
}

- (void)setupUI {
    self.wantsLayer = YES;
    self.layer.backgroundColor = [RLTheme raisedSurface].CGColor;

    NSTextField *field = [[NSTextField alloc] initWithFrame:NSZeroRect];
    field.placeholderString = @"Find in file…";
    field.font = [RLTheme uiFontOfSize:12.0 weight:NSFontWeightRegular];
    field.textColor = [RLTheme primaryText];
    field.backgroundColor = [RLTheme editorBackground];
    field.drawsBackground = YES;
    field.bezelStyle = NSTextFieldRoundedBezel;
    field.delegate = self;
    field.translatesAutoresizingMaskIntoConstraints = NO;
    [self addSubview:field];
    self.searchField = field;

    NSButton *caseBtn = [NSButton checkboxWithTitle:@"Aa" target:self action:@selector(handleCaseToggle:)];
    caseBtn.font = [RLTheme monoFontOfSize:11.0 weight:NSFontWeightMedium];
    caseBtn.contentTintColor = [RLTheme mutedText];
    caseBtn.translatesAutoresizingMaskIntoConstraints = NO;
    [self addSubview:caseBtn];
    self.caseButton = caseBtn;

    NSTextField *status = [NSTextField labelWithString:@""];
    status.font = [RLTheme monoFontOfSize:11.0 weight:NSFontWeightRegular];
    status.textColor = [RLTheme mutedText];
    status.translatesAutoresizingMaskIntoConstraints = NO;
    [self addSubview:status];
    self.statusLabel = status;

    NSButton *prevBtn = [NSButton buttonWithTitle:@"↑" target:self action:@selector(handlePrev:)];
    prevBtn.bezelStyle = NSBezelStyleRounded;
    prevBtn.controlSize = NSControlSizeSmall;
    prevBtn.translatesAutoresizingMaskIntoConstraints = NO;
    [self addSubview:prevBtn];

    NSButton *nextBtn = [NSButton buttonWithTitle:@"↓" target:self action:@selector(handleNext:)];
    nextBtn.bezelStyle = NSBezelStyleRounded;
    nextBtn.controlSize = NSControlSizeSmall;
    nextBtn.translatesAutoresizingMaskIntoConstraints = NO;
    [self addSubview:nextBtn];

    NSButton *closeBtn = [NSButton buttonWithTitle:@"×" target:self action:@selector(handleClose:)];
    closeBtn.bordered = NO;
    closeBtn.font = [RLTheme uiFontOfSize:14.0 weight:NSFontWeightMedium];
    closeBtn.contentTintColor = [RLTheme mutedText];
    closeBtn.translatesAutoresizingMaskIntoConstraints = NO;
    [self addSubview:closeBtn];

    [NSLayoutConstraint activateConstraints:@[
        [field.leadingAnchor constraintEqualToAnchor:self.leadingAnchor constant:12.0],
        [field.centerYAnchor constraintEqualToAnchor:self.centerYAnchor],
        [field.widthAnchor constraintEqualToConstant:240.0],

        [caseBtn.leadingAnchor constraintEqualToAnchor:field.trailingAnchor constant:8.0],
        [caseBtn.centerYAnchor constraintEqualToAnchor:self.centerYAnchor],

        [prevBtn.leadingAnchor constraintEqualToAnchor:caseBtn.trailingAnchor constant:8.0],
        [prevBtn.centerYAnchor constraintEqualToAnchor:self.centerYAnchor],

        [nextBtn.leadingAnchor constraintEqualToAnchor:prevBtn.trailingAnchor constant:4.0],
        [nextBtn.centerYAnchor constraintEqualToAnchor:self.centerYAnchor],

        [status.leadingAnchor constraintEqualToAnchor:nextBtn.trailingAnchor constant:10.0],
        [status.centerYAnchor constraintEqualToAnchor:self.centerYAnchor],

        [closeBtn.trailingAnchor constraintEqualToAnchor:self.trailingAnchor constant:-10.0],
        [closeBtn.centerYAnchor constraintEqualToAnchor:self.centerYAnchor],
        [closeBtn.widthAnchor constraintEqualToConstant:20.0],
    ]];
}

- (void)drawRect:(NSRect)dirtyRect {
    [super drawRect:dirtyRect];
    [[RLTheme raisedSurface] setFill];
    NSRectFill(dirtyRect);

    [[RLTheme separatorColor] setFill];
    NSRectFill(NSMakeRect(0.0, 0.0, NSWidth(self.bounds), 1.0));
}

- (void)focusSearchField {
    if (self.window) {
        [self.window makeFirstResponder:self.searchField];
    }
}

- (void)updateMatchStatus:(NSString *)statusText {
    self.statusLabel.stringValue = statusText ?: @"";
}

- (NSString *)currentQuery {
    return self.searchField.stringValue ?: @"";
}

- (BOOL)isCaseSensitive {
    return self.caseButton.state == NSControlStateValueOn;
}

- (void)handleCaseToggle:(id)sender {
    (void)sender;
    if (self.onQueryChanged) {
        self.onQueryChanged([self currentQuery], [self isCaseSensitive]);
    }
}

- (void)handlePrev:(id)sender {
    (void)sender;
    if (self.onFindPrevious) self.onFindPrevious();
}

- (void)handleNext:(id)sender {
    (void)sender;
    if (self.onFindNext) self.onFindNext();
}

- (void)handleClose:(id)sender {
    (void)sender;
    if (self.onClose) self.onClose();
}

- (void)controlTextDidChange:(NSNotification *)obj {
    (void)obj;
    if (self.onQueryChanged) {
        self.onQueryChanged([self currentQuery], [self isCaseSensitive]);
    }
}

- (BOOL)control:(NSControl *)control textView:(NSTextView *)textView doCommandBySelector:(SEL)commandSelector {
    (void)control;
    (void)textView;
    if (commandSelector == @selector(insertNewline:)) {
        if (self.onFindNext) self.onFindNext();
        return YES;
    }
    if (commandSelector == @selector(cancelOperation:)) {
        if (self.onClose) self.onClose();
        return YES;
    }
    return NO;
}

@end
