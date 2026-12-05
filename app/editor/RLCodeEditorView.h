#pragma once

#import <Cocoa/Cocoa.h>
#include <relay/syntax/syntax_types.hpp>
#include <vector>

NS_ASSUME_NONNULL_BEGIN

@interface RLLineNumberGutterView : NSView

@property (nonatomic, weak, nullable) NSTextView *textView;
@property (nonatomic, weak, nullable) NSTextLayoutManager *textLayoutManager;
@property (nonatomic, weak, nullable) NSScrollView *scrollView;
@property (nonatomic, assign) NSUInteger activeLine1Based;

@end

@interface RLCodeEditorView : NSView

@property (nonatomic, readonly) NSTextView *textView;
@property (nonatomic, readonly) NSScrollView *scrollView;
@property (nonatomic, readonly) NSTextLayoutManager *textLayoutManager;
@property (nonatomic, readonly) NSTextContentStorage *textContentStorage;
@property (nonatomic, readonly) RLLineNumberGutterView *gutterView;

@property (nonatomic, copy, nullable) void (^onTextChanged)(NSString *newText);
@property (nonatomic, copy, nullable) void (^onSelectionChanged)(NSRange selectedRange, NSPoint scrollOffset);
@property (nonatomic, copy, nullable) NSUndoManager * _Nullable (^undoManagerProvider)(void);

- (void)displayDocumentText:(NSString *)text
              selectedRange:(NSRange)selectedRange
               scrollOffset:(NSPoint)scrollOffset;

- (void)displayDocumentText:(NSString *)text
              selectedRange:(NSRange)selectedRange
               scrollOffset:(NSPoint)scrollOffset
             highlightSpans:(const std::vector<relay::syntax::HighlightSpan> * _Nullable)spans;

- (void)applyHighlightSpans:(const std::vector<relay::syntax::HighlightSpan> &)spans;
- (void)clearHighlightSpans;

- (void)revealLine1Based:(NSUInteger)line1Based;
- (void)selectRangeAndReveal:(NSRange)range;

- (NSRange)currentSelectedRange;
- (NSPoint)currentScrollOffset;
- (void)focusEditor;

@end

NS_ASSUME_NONNULL_END
