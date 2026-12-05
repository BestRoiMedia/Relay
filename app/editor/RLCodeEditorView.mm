#import "RLCodeEditorView.h"
#import "RLTheme.h"
#import <QuartzCore/QuartzCore.h>

#include <algorithm>

@interface RLEditorTextView : NSTextView
@end

@implementation RLEditorTextView
@end

@implementation RLLineNumberGutterView

- (BOOL)isFlipped {
    return YES;
}

- (void)drawRect:(NSRect)dirtyRect {
    [super drawRect:dirtyRect];

    [[RLTheme editorBackground] setFill];
    NSRectFill(dirtyRect);

    // Subtle right divider
    [[RLTheme subtleSeparatorColor] setFill];
    NSRectFill(NSMakeRect(NSWidth(self.bounds) - 1.0, dirtyRect.origin.y, 1.0, dirtyRect.size.height));

    NSTextLayoutManager *tlm = self.textLayoutManager;
    NSTextContentStorage *tcs = (NSTextContentStorage *)tlm.textContentManager;
    NSTextView *tv = self.textView;
    NSScrollView *sv = self.scrollView;
    if (!tlm || !tcs || !tv || !sv) {
        return;
    }

    NSRect visibleRect = sv.contentView.bounds;
    NSPoint containerOrigin = tv.textContainerOrigin;
    CGFloat minY = visibleRect.origin.y - containerOrigin.y;
    CGFloat maxY = NSMaxY(visibleRect) - containerOrigin.y;

    NSFont *font = [RLTheme monoFontOfSize:11.5 weight:NSFontWeightRegular];
    NSDictionary *normalAttrs = @{
        NSFontAttributeName: font,
        NSForegroundColorAttributeName: [RLTheme lineNumberText]
    };
    NSDictionary *activeAttrs = @{
        NSFontAttributeName: [RLTheme monoFontOfSize:11.5 weight:NSFontWeightMedium],
        NSForegroundColorAttributeName: [RLTheme primaryText]
    };

    // Find a layout fragment near the top of the visible viewport to avoid enumerating from line 1
    NSTextLayoutFragment *startFrag = [tlm textLayoutFragmentForPosition:NSMakePoint(0.0, MAX(0.0, minY))];
    id<NSTextLocation> startLoc = startFrag ? startFrag.rangeInElement.location : tcs.documentRange.location;
    if (!startLoc) {
        startLoc = tcs.documentRange.location;
    }

    // Compute exact 1-based line number of startLoc by counting '\n' up to its UTF-16 offset
    NSInteger offset = [tcs offsetFromLocation:tcs.documentRange.location toLocation:startLoc];
    NSString *fullStr = tcs.textStorage.string ?: @"";
    NSUInteger lineNumber = 1;
    NSUInteger clampedOffset = (offset > 0) ? MIN((NSUInteger)offset, fullStr.length) : 0;
    for (NSUInteger i = 0; i < clampedOffset; ++i) {
        if ([fullStr characterAtIndex:i] == '\n') {
            ++lineNumber;
        }
    }

    __block NSUInteger currentLine = lineNumber;
    __block BOOL drewAny = NO;

    [tlm enumerateTextLayoutFragmentsFromLocation:startLoc
                                          options:NSTextLayoutFragmentEnumerationOptionsNone
                                       usingBlock:^BOOL(NSTextLayoutFragment * _Nonnull fragment) {
        NSRect fragFrame = fragment.layoutFragmentFrame;
        if (NSMaxY(fragFrame) < minY) {
            // Count newlines in this fragment before continuing
            NSRange r = NSMakeRange([tcs offsetFromLocation:tcs.documentRange.location toLocation:fragment.rangeInElement.location],
                                    [tcs offsetFromLocation:fragment.rangeInElement.location toLocation:fragment.rangeInElement.endLocation]);
            if (NSMaxRange(r) <= fullStr.length) {
                NSString *sub = [fullStr substringWithRange:r];
                for (NSUInteger i = 0; i < sub.length; ++i) {
                    if ([sub characterAtIndex:i] == '\n') ++currentLine;
                }
            }
            return YES;
        }
        if (NSMinY(fragFrame) > maxY) {
            return NO;
        }

        drewAny = YES;
        CGFloat y = fragFrame.origin.y + containerOrigin.y - visibleRect.origin.y + 2.0;
        NSString *label = [NSString stringWithFormat:@"%lu", (unsigned long)currentLine];
        NSDictionary *attrs = (currentLine == self.activeLine1Based) ? activeAttrs : normalAttrs;
        NSSize sz = [label sizeWithAttributes:attrs];
        CGFloat x = NSWidth(self.bounds) - sz.width - 12.0;
        [label drawAtPoint:NSMakePoint(x, y) withAttributes:attrs];

        NSRange fragRange = NSMakeRange(
            [tcs offsetFromLocation:tcs.documentRange.location toLocation:fragment.rangeInElement.location],
            [tcs offsetFromLocation:fragment.rangeInElement.location toLocation:fragment.rangeInElement.endLocation]
        );
        NSUInteger newlinesInFrag = 0;
        if (NSMaxRange(fragRange) <= fullStr.length) {
            for (NSUInteger i = fragRange.location; i < NSMaxRange(fragRange); ++i) {
                if ([fullStr characterAtIndex:i] == '\n') ++newlinesInFrag;
            }
        }
        currentLine += MAX((NSUInteger)1, newlinesInFrag);
        return YES;
    }];

    if (!drewAny && fullStr.length == 0) {
        NSString *label = @"1";
        NSDictionary *attrs = (self.activeLine1Based <= 1) ? activeAttrs : normalAttrs;
        NSSize sz = [label sizeWithAttributes:attrs];
        CGFloat x = NSWidth(self.bounds) - sz.width - 12.0;
        [label drawAtPoint:NSMakePoint(x, containerOrigin.y - visibleRect.origin.y + 2.0) withAttributes:attrs];
    }
}

@end

@interface RLCodeEditorView () <NSTextViewDelegate>
@property (nonatomic, strong) NSTextContentStorage *textContentStorage;
@property (nonatomic, strong) NSTextLayoutManager *textLayoutManager;
@property (nonatomic, strong) NSTextView *textView;
@property (nonatomic, strong) NSScrollView *scrollView;
@property (nonatomic, strong) RLLineNumberGutterView *gutterView;
@property (nonatomic, assign) BOOL isProgrammaticUpdate;
@end

@implementation RLCodeEditorView

- (instancetype)initWithFrame:(NSRect)frameRect {
    self = [super initWithFrame:frameRect];
    if (self) {
        [self setupTextKit2];
    }
    return self;
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}

- (void)setupTextKit2 {
    self.wantsLayer = YES;
    self.clipsToBounds = YES;
    self.layer.backgroundColor = [RLTheme editorBackground].CGColor;

    // Pure TextKit 2 stack — NEVER touch .layoutManager
    self.textContentStorage = [[NSTextContentStorage alloc] init];
    self.textLayoutManager = [[NSTextLayoutManager alloc] init];
    [self.textContentStorage addTextLayoutManager:self.textLayoutManager];

    NSTextContainer *container = [[NSTextContainer alloc] initWithSize:NSMakeSize(1e7, 1e7)];
    container.widthTracksTextView = NO;
    container.heightTracksTextView = NO;
    self.textLayoutManager.textContainer = container;

    RLEditorTextView *tv = [[RLEditorTextView alloc] initWithFrame:NSMakeRect(0, 0, 800, 600)
                                                     textContainer:container];
    tv.delegate = self;
    tv.editable = YES;
    tv.selectable = YES;
    tv.richText = NO;
    tv.importsGraphics = NO;
    tv.allowsUndo = YES;
    tv.usesFindBar = NO;
    tv.usesFontPanel = NO;
    tv.usesRuler = NO;
    tv.automaticQuoteSubstitutionEnabled = NO;
    tv.automaticDashSubstitutionEnabled = NO;
    tv.automaticTextReplacementEnabled = NO;
    tv.automaticSpellingCorrectionEnabled = NO;
    tv.continuousSpellCheckingEnabled = NO;
    tv.grammarCheckingEnabled = NO;
    tv.smartInsertDeleteEnabled = NO;
    tv.backgroundColor = [RLTheme editorBackground];
    tv.drawsBackground = YES;
    tv.insertionPointColor = [RLTheme mintAccent];
    tv.selectedTextAttributes = @{
        NSBackgroundColorAttributeName: [RLTheme activeRowBackground]
    };
    tv.textContainerInset = NSMakeSize(12.0, 12.0);
    tv.minSize = NSMakeSize(0.0, 0.0);
    tv.maxSize = NSMakeSize(1e7, 1e7);
    tv.verticallyResizable = YES;
    tv.horizontallyResizable = YES;
    tv.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;

    NSFont *editorFont = [RLTheme editorFont];
    tv.font = editorFont;
    tv.textColor = [RLTheme editorBodyText];

    NSMutableParagraphStyle *para = [[NSMutableParagraphStyle alloc] init];
    para.lineHeightMultiple = 1.32;
    tv.defaultParagraphStyle = para;
    tv.typingAttributes = @{
        NSFontAttributeName: editorFont,
        NSForegroundColorAttributeName: [RLTheme editorBodyText],
        NSParagraphStyleAttributeName: para
    };
    self.textView = tv;

    NSScrollView *sv = [[NSScrollView alloc] initWithFrame:NSZeroRect];
    sv.translatesAutoresizingMaskIntoConstraints = NO;
    sv.hasVerticalScroller = YES;
    sv.hasHorizontalScroller = YES;
    sv.autohidesScrollers = YES;
    sv.borderType = NSNoBorder;
    sv.backgroundColor = [RLTheme editorBackground];
    sv.drawsBackground = YES;
    sv.automaticallyAdjustsContentInsets = NO;
    sv.documentView = tv;
    sv.contentView.postsBoundsChangedNotifications = YES;
    self.scrollView = sv;

    RLLineNumberGutterView *gutter = [[RLLineNumberGutterView alloc] initWithFrame:NSZeroRect];
    gutter.translatesAutoresizingMaskIntoConstraints = NO;
    gutter.textView = tv;
    gutter.textLayoutManager = self.textLayoutManager;
    gutter.scrollView = sv;
    gutter.activeLine1Based = 1;
    self.gutterView = gutter;

    [self addSubview:gutter];
    [self addSubview:sv];

    [NSLayoutConstraint activateConstraints:@[
        [gutter.leadingAnchor constraintEqualToAnchor:self.leadingAnchor],
        [gutter.topAnchor constraintEqualToAnchor:self.topAnchor],
        [gutter.bottomAnchor constraintEqualToAnchor:self.bottomAnchor],
        [gutter.widthAnchor constraintEqualToConstant:54.0],

        [sv.leadingAnchor constraintEqualToAnchor:gutter.trailingAnchor],
        [sv.trailingAnchor constraintEqualToAnchor:self.trailingAnchor],
        [sv.topAnchor constraintEqualToAnchor:self.topAnchor],
        [sv.bottomAnchor constraintEqualToAnchor:self.bottomAnchor],
    ]];

    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(handleScrollBoundsChanged:)
                                                 name:NSViewBoundsDidChangeNotification
                                               object:sv.contentView];
}

- (void)handleScrollBoundsChanged:(NSNotification *)note {
    (void)note;
    [self.gutterView setNeedsDisplay:YES];
    if (!self.isProgrammaticUpdate && self.onSelectionChanged) {
        self.onSelectionChanged([self currentSelectedRange], [self currentScrollOffset]);
    }
}

- (void)displayDocumentText:(NSString *)text
              selectedRange:(NSRange)selectedRange
               scrollOffset:(NSPoint)scrollOffset {
    [self displayDocumentText:text
                selectedRange:selectedRange
                 scrollOffset:scrollOffset
               highlightSpans:nullptr];
}

- (void)displayDocumentText:(NSString *)text
              selectedRange:(NSRange)selectedRange
               scrollOffset:(NSPoint)scrollOffset
             highlightSpans:(const std::vector<relay::syntax::HighlightSpan> *)spans {
    self.isProgrammaticUpdate = YES;

    [CATransaction begin];
    [CATransaction setDisableActions:YES];

    NSString *safeText = text ?: @"";
    NSFont *editorFont = [RLTheme editorFont];
    NSMutableParagraphStyle *para = [[NSMutableParagraphStyle alloc] init];
    para.lineHeightMultiple = 1.32;
    NSDictionary *attrs = @{
        NSFontAttributeName: editorFont,
        NSForegroundColorAttributeName: [RLTheme editorBodyText],
        NSParagraphStyleAttributeName: para
    };

    [self.textContentStorage performEditingTransactionUsingBlock:^{
        NSTextStorage *ts = self.textContentStorage.textStorage;
        [ts beginEditing];
        [ts setAttributedString:[[NSAttributedString alloc] initWithString:safeText attributes:attrs]];
        [ts endEditing];
    }];

    self.textView.typingAttributes = attrs;

    if (spans != nullptr) {
        [self applyHighlightSpans:*spans];
    } else {
        [self clearHighlightSpans];
    }

    NSUInteger len = safeText.length;
    NSUInteger loc = MIN(selectedRange.location, len);
    NSUInteger selLen = MIN(selectedRange.length, len - loc);
    [self.textView setSelectedRange:NSMakeRange(loc, selLen)];

    [self.scrollView.contentView scrollToPoint:scrollOffset];
    [self.scrollView reflectScrolledClipView:self.scrollView.contentView];

    [self updateActiveLineForLocation:loc inString:safeText];
    [self.gutterView setNeedsDisplay:YES];

    [CATransaction commit];

    self.isProgrammaticUpdate = NO;
}

- (void)clearHighlightSpans {
    NSTextRange *docRange = self.textContentStorage.documentRange;
    if (docRange) {
        [self.textLayoutManager removeRenderingAttribute:NSForegroundColorAttributeName forTextRange:docRange];
    [self.textLayoutManager addRenderingAttribute:NSForegroundColorAttributeName
                                           value:[RLTheme editorBodyText]
                                    forTextRange:docRange];
    }
}

- (NSColor *)colorForTokenKind:(relay::syntax::TokenKind)kind {
    using relay::syntax::TokenKind;
    switch (kind) {
        case TokenKind::Keyword: return [RLTheme keywordColor];
        case TokenKind::Type: return [RLTheme typeColor];
        case TokenKind::Function: return [RLTheme functionColor];
        case TokenKind::String: return [RLTheme stringColor];
        case TokenKind::Number: return [RLTheme functionColor];
        case TokenKind::Comment: return [RLTheme commentColor];
        case TokenKind::Property: return [RLTheme typeColor];
        case TokenKind::Constant: return [RLTheme keywordColor];
        case TokenKind::Operator: return [RLTheme mutedText];
        case TokenKind::Punctuation: return [RLTheme mutedText];
        case TokenKind::Default: return [RLTheme editorBodyText];
    }
    return [RLTheme editorBodyText];
}

- (void)applyHighlightSpans:(const std::vector<relay::syntax::HighlightSpan> &)spans {
    NSTextContentStorage *cs = self.textContentStorage;
    NSTextRange *docRange = cs.documentRange;
    if (!docRange) return;

    [CATransaction begin];
    [CATransaction setDisableActions:YES];

    [self.textLayoutManager removeRenderingAttribute:NSForegroundColorAttributeName forTextRange:docRange];
    [self.textLayoutManager addRenderingAttribute:NSForegroundColorAttributeName
                                            value:[RLTheme editorBodyText]
                                     forTextRange:docRange];

    NSUInteger totalLen = cs.textStorage.length;
    id<NSTextLocation> docStart = docRange.location;
    if (docStart && totalLen > 0) {
        for (const auto &span : spans) {
            if (span.utf16_start >= totalLen || span.utf16_length == 0) continue;
            uint32_t clampedLen = std::min<uint32_t>(span.utf16_length, static_cast<uint32_t>(totalLen - span.utf16_start));
            id<NSTextLocation> startLoc = [cs locationFromLocation:docStart withOffset:span.utf16_start];
            if (!startLoc) continue;
            id<NSTextLocation> endLoc = [cs locationFromLocation:startLoc withOffset:clampedLen];
            if (!endLoc) continue;

            NSTextRange *range = [[NSTextRange alloc] initWithLocation:startLoc endLocation:endLoc];
            if (!range) continue;

            NSColor *color = [self colorForTokenKind:span.kind];
            [self.textLayoutManager setRenderingAttributes:@{NSForegroundColorAttributeName: color}
                                              forTextRange:range];
        }
    }
    [self.textLayoutManager invalidateLayoutForRange:docRange];
    [self.textView setNeedsDisplay:YES];

    [CATransaction commit];
}

- (void)revealLine1Based:(NSUInteger)line1Based {
    NSString *str = self.textContentStorage.textStorage.string ?: @"";
    NSUInteger target = MAX((NSUInteger)1, line1Based);
    NSUInteger curLine = 1;
    NSUInteger offset = 0;
    while (offset < str.length && curLine < target) {
        if ([str characterAtIndex:offset] == '\n') {
            ++curLine;
        }
        ++offset;
    }

    NSRange lineRange = [str lineRangeForRange:NSMakeRange(offset, 0)];
    [self.textView setSelectedRange:NSMakeRange(offset, 0)];
    [self.textView scrollRangeToVisible:lineRange];
    [self updateActiveLineForLocation:offset inString:str];
    [self.gutterView setNeedsDisplay:YES];
    [self focusEditor];
}

- (void)selectRangeAndReveal:(NSRange)range {
    NSString *str = self.textContentStorage.textStorage.string ?: @"";
    NSUInteger loc = MIN(range.location, str.length);
    NSUInteger len = MIN(range.length, str.length - loc);
    NSRange clamped = NSMakeRange(loc, len);
    [self.textView setSelectedRange:clamped];
    [self.textView scrollRangeToVisible:clamped];
    [self updateActiveLineForLocation:loc inString:str];
    [self.gutterView setNeedsDisplay:YES];
}

- (NSRange)currentSelectedRange {
    return self.textView.selectedRange;
}

- (NSPoint)currentScrollOffset {
    return self.scrollView.contentView.bounds.origin;
}

- (void)focusEditor {
    if (self.window) {
        [self.window makeFirstResponder:self.textView];
    }
}

- (void)updateActiveLineForLocation:(NSUInteger)loc inString:(NSString *)str {
    NSUInteger clamped = MIN(loc, str.length);
    NSUInteger line = 1;
    for (NSUInteger i = 0; i < clamped; ++i) {
        if ([str characterAtIndex:i] == '\n') ++line;
    }
    self.gutterView.activeLine1Based = line;
}

#pragma mark - NSTextViewDelegate

- (void)textDidChange:(NSNotification *)notification {
    (void)notification;
    if (self.isProgrammaticUpdate) return;
    NSString *str = self.textContentStorage.textStorage.string ?: @"";
    [self updateActiveLineForLocation:self.textView.selectedRange.location inString:str];
    [self.gutterView setNeedsDisplay:YES];
    if (self.onTextChanged) {
        self.onTextChanged([str copy]);
    }
}

- (void)textViewDidChangeSelection:(NSNotification *)notification {
    (void)notification;
    if (self.isProgrammaticUpdate) return;
    NSString *str = self.textContentStorage.textStorage.string ?: @"";
    NSRange sel = self.textView.selectedRange;
    [self updateActiveLineForLocation:sel.location inString:str];
    [self.gutterView setNeedsDisplay:YES];
    if (self.onSelectionChanged) {
        self.onSelectionChanged(sel, [self currentScrollOffset]);
    }
}

- (NSUndoManager *)undoManagerForTextView:(NSTextView *)view {
    (void)view;
    if (self.undoManagerProvider) {
        return self.undoManagerProvider();
    }
    return nil;
}

@end
