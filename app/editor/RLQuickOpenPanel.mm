#import "RLQuickOpenPanel.h"
#import "RLTheme.h"

@interface RLQuickOpenPanel () <NSTextFieldDelegate, NSTableViewDataSource, NSTableViewDelegate>
@property (nonatomic, strong) NSTextField *queryField;
@property (nonatomic, strong) NSTableView *tableView;
@property (nonatomic, assign) const relay::documents::ProjectTree *treePtr;
@property (nonatomic, assign) std::vector<relay::documents::QuickOpenMatch> matches;
@end

@implementation RLQuickOpenPanel

- (instancetype)init {
    NSRect frame = NSMakeRect(0, 0, 520, 340);
    self = [super initWithContentRect:frame
                            styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable
                              backing:NSBackingStoreBuffered
                                defer:NO];
    if (self) {
        self.title = @"Quick Open";
        self.floatingPanel = YES;
        self.hidesOnDeactivate = YES;
        self.backgroundColor = [RLTheme raisedSurface];
        self.appearance = [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];
        [self setupUI];
    }
    return self;
}

- (void)setupUI {
    NSView *content = self.contentView;

    NSTextField *field = [[NSTextField alloc] initWithFrame:NSZeroRect];
    field.placeholderString = @"Type file name or path…";
    field.font = [RLTheme uiFontOfSize:13.5 weight:NSFontWeightRegular];
    field.textColor = [RLTheme primaryText];
    field.backgroundColor = [RLTheme editorBackground];
    field.drawsBackground = YES;
    field.bezelStyle = NSTextFieldRoundedBezel;
    field.delegate = self;
    field.translatesAutoresizingMaskIntoConstraints = NO;
    [content addSubview:field];
    self.queryField = field;

    NSTableView *tv = [[NSTableView alloc] initWithFrame:NSZeroRect];
    tv.headerView = nil;
    tv.backgroundColor = [RLTheme sidebarBackground];
    tv.rowHeight = 28.0;
    tv.dataSource = self;
    tv.delegate = self;
    tv.target = self;
    tv.doubleAction = @selector(handleDoubleClick:);

    NSTableColumn *col = [[NSTableColumn alloc] initWithIdentifier:@"file"];
    col.width = 490.0;
    [tv addTableColumn:col];
    self.tableView = tv;

    NSScrollView *sv = [[NSScrollView alloc] initWithFrame:NSZeroRect];
    sv.translatesAutoresizingMaskIntoConstraints = NO;
    sv.documentView = tv;
    sv.hasVerticalScroller = YES;
    sv.borderType = NSNoBorder;
    sv.drawsBackground = YES;
    sv.backgroundColor = [RLTheme sidebarBackground];
    [content addSubview:sv];

    [NSLayoutConstraint activateConstraints:@[
        [field.topAnchor constraintEqualToAnchor:content.topAnchor constant:12.0],
        [field.leadingAnchor constraintEqualToAnchor:content.leadingAnchor constant:12.0],
        [field.trailingAnchor constraintEqualToAnchor:content.trailingAnchor constant:-12.0],

        [sv.topAnchor constraintEqualToAnchor:field.bottomAnchor constant:10.0],
        [sv.leadingAnchor constraintEqualToAnchor:content.leadingAnchor constant:12.0],
        [sv.trailingAnchor constraintEqualToAnchor:content.trailingAnchor constant:-12.0],
        [sv.bottomAnchor constraintEqualToAnchor:content.bottomAnchor constant:-12.0],
    ]];
}

- (void)presentWithProjectTree:(const relay::documents::ProjectTree &)tree
                  parentWindow:(nullable NSWindow *)parentWindow {
    self.treePtr = &tree;
    self.queryField.stringValue = @"";
    [self refreshMatches];

    if (parentWindow) {
        NSRect pf = parentWindow.frame;
        NSRect sf = self.frame;
        NSPoint origin = NSMakePoint(NSMidX(pf) - NSWidth(sf) / 2.0,
                                     NSMaxY(pf) - NSHeight(sf) - 90.0);
        [self setFrameOrigin:origin];
    } else {
        [self center];
    }

    [self makeKeyAndOrderFront:nil];
    [self makeFirstResponder:self.queryField];
}

- (void)refreshMatches {
    if (!self.treePtr) {
        self.matches.clear();
    } else {
        std::string q = self.queryField.stringValue ? self.queryField.stringValue.UTF8String : "";
        self.matches = self.treePtr->quick_open_search(q, 50);
    }
    [self.tableView reloadData];
    if (!self.matches.empty()) {
        [self.tableView selectRowIndexes:[NSIndexSet indexSetWithIndex:0] byExtendingSelection:NO];
    }
}

- (void)confirmSelection {
    NSInteger row = self.tableView.selectedRow;
    if (row >= 0 && static_cast<size_t>(row) < self.matches.size()) {
        std::string path = self.matches[static_cast<size_t>(row)].entry.full_path.string();
        [self orderOut:nil];
        if (self.onSelectFilePath) {
            self.onSelectFilePath(path);
        }
    }
}

- (void)handleDoubleClick:(id)sender {
    (void)sender;
    [self confirmSelection];
}

#pragma mark - NSTextFieldDelegate

- (void)controlTextDidChange:(NSNotification *)obj {
    (void)obj;
    [self refreshMatches];
}

- (BOOL)control:(NSControl *)control textView:(NSTextView *)textView doCommandBySelector:(SEL)commandSelector {
    (void)control;
    (void)textView;
    if (commandSelector == @selector(insertNewline:)) {
        [self confirmSelection];
        return YES;
    }
    if (commandSelector == @selector(cancelOperation:)) {
        [self orderOut:nil];
        return YES;
    }
    if (commandSelector == @selector(moveDown:)) {
        NSInteger next = self.tableView.selectedRow + 1;
        if (next < static_cast<NSInteger>(self.matches.size())) {
            [self.tableView selectRowIndexes:[NSIndexSet indexSetWithIndex:static_cast<NSUInteger>(next)] byExtendingSelection:NO];
            [self.tableView scrollRowToVisible:next];
        }
        return YES;
    }
    if (commandSelector == @selector(moveUp:)) {
        NSInteger prev = self.tableView.selectedRow - 1;
        if (prev >= 0) {
            [self.tableView selectRowIndexes:[NSIndexSet indexSetWithIndex:static_cast<NSUInteger>(prev)] byExtendingSelection:NO];
            [self.tableView scrollRowToVisible:prev];
        }
        return YES;
    }
    return NO;
}

#pragma mark - NSTableView

- (NSInteger)numberOfRowsInTableView:(NSTableView *)tableView {
    (void)tableView;
    return static_cast<NSInteger>(self.matches.size());
}

- (NSView *)tableView:(NSTableView *)tableView viewForTableColumn:(NSTableColumn *)tableColumn row:(NSInteger)row {
    (void)tableColumn;
    NSTextField *cell = [tableView makeViewWithIdentifier:@"QuickOpenCell" owner:self];
    if (!cell) {
        cell = [NSTextField labelWithString:@""];
        cell.identifier = @"QuickOpenCell";
        cell.font = [RLTheme uiFontOfSize:12.5 weight:NSFontWeightRegular];
        cell.textColor = [RLTheme primaryText];
        cell.lineBreakMode = NSLineBreakByTruncatingMiddle;
    }
    if (row >= 0 && static_cast<size_t>(row) < self.matches.size()) {
        auto m = self.matches[static_cast<size_t>(row)];
        cell.stringValue = [NSString stringWithFormat:@"%@   —   %@",
                            [NSString stringWithUTF8String:m.entry.name.c_str()],
                            [NSString stringWithUTF8String:m.entry.relative_path.c_str()]];
    }
    return cell;
}

@end
