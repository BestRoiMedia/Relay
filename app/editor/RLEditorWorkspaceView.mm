#import "RLEditorWorkspaceView.h"
#import "RLCodeEditorView.h"
#import "RLConflictBannerView.h"
#import "RLFindBarView.h"
#import "RLTabStripView.h"
#import "RLTheme.h"

#include <relay/documents/find_engine.hpp>
#include <relay/syntax/syntax_types.hpp>
#include <unordered_map>

namespace {
struct CachedHighlight {
    uint64_t revision = 0;
    relay::syntax::LanguageId language = relay::syntax::LanguageId::PlainText;
    std::vector<relay::syntax::HighlightSpan> spans;
};
constexpr size_t kSyncHighlightThresholdBytes = 131072; // 128 KiB: instant synchronous highlight
}

@interface RLEditorWorkspaceView ()
@property (nonatomic, assign) relay::documents::DocumentStore *store;
@property (nonatomic, assign) relay::documents::ProjectTree *tree;
@property (nonatomic, strong) RLTabStripView *tabStrip;
@property (nonatomic, strong) NSView *breadcrumbBar;
@property (nonatomic, strong) NSTextField *breadcrumbLabel;
@property (nonatomic, strong) RLConflictBannerView *conflictBanner;
@property (nonatomic, strong) NSLayoutConstraint *conflictHeightConstraint;
@property (nonatomic, strong) RLFindBarView *findBar;
@property (nonatomic, strong) NSLayoutConstraint *findHeightConstraint;
@property (nonatomic, strong) RLCodeEditorView *codeEditor;
@property (nonatomic, strong) NSView *statusBar;
@property (nonatomic, strong) NSPopUpButton *languagePopup;
@property (nonatomic, strong) NSTextField *cursorLabel;
@property (nonatomic, strong) NSTextField *encodingLabel;
@property (nonatomic, strong) NSTextField *lineEndingLabel;
@property (nonatomic, strong) NSMutableDictionary<NSNumber *, NSUndoManager *> *undoManagers;
@property (nonatomic, assign) uint64_t displayedDocumentId;
@property (nonatomic, assign) BOOL findBarVisible;
@end

@implementation RLEditorWorkspaceView {
    std::shared_ptr<relay::syntax::SyntaxEngine> _syntaxEngine;
    std::unique_ptr<relay::syntax::AsyncSyntaxQueue> _syntaxQueue;
    std::unordered_map<uint64_t, CachedHighlight> _highlightCache;
    std::vector<relay::documents::FindMatch> _findMatches;
    size_t _currentFindIndex;
}

- (instancetype)initWithDocumentStore:(relay::documents::DocumentStore *)store
                          projectTree:(relay::documents::ProjectTree *)tree
                         syntaxEngine:(std::shared_ptr<relay::syntax::SyntaxEngine>)engine {
    self = [super initWithFrame:NSZeroRect];
    if (self) {
        _store = store;
        _tree = tree;
        _syntaxEngine = std::move(engine);
        _syntaxQueue = std::make_unique<relay::syntax::AsyncSyntaxQueue>(_syntaxEngine);
        _undoManagers = [NSMutableDictionary dictionary];
        _displayedDocumentId = 0;
        _currentFindIndex = 0;
        [self setupUI];
    }
    return self;
}

- (void)dealloc {
    if (_syntaxQueue) {
        _syntaxQueue->shutdown();
    }
}

- (void)setupUI {
    self.wantsLayer = YES;
    self.clipsToBounds = YES;
    self.layer.backgroundColor = [RLTheme editorBackground].CGColor;

    __weak __typeof__(self) weakSelf = self;

    NSStackView *rootStack = [[NSStackView alloc] initWithFrame:NSZeroRect];
    rootStack.orientation = NSUserInterfaceLayoutOrientationVertical;
    rootStack.distribution = NSStackViewDistributionFill;
    rootStack.alignment = NSLayoutAttributeLeading;
    rootStack.spacing = 0.0;
    rootStack.translatesAutoresizingMaskIntoConstraints = NO;
    [self addSubview:rootStack];

    [NSLayoutConstraint activateConstraints:@[
        [rootStack.topAnchor constraintEqualToAnchor:self.topAnchor],
        [rootStack.leadingAnchor constraintEqualToAnchor:self.leadingAnchor],
        [rootStack.trailingAnchor constraintEqualToAnchor:self.trailingAnchor],
        [rootStack.bottomAnchor constraintEqualToAnchor:self.bottomAnchor],
    ]];

    RLTabStripView *tabs = [[RLTabStripView alloc] initWithFrame:NSZeroRect];
    tabs.translatesAutoresizingMaskIntoConstraints = NO;
    tabs.onSelectTab = ^(uint64_t docId) {
        __typeof__(self) s = weakSelf;
        if (!s || !s.store) return;
        [s syncActiveEditorStateToModel];
        s.store->set_active_document(docId);
        [s reloadActiveDocument];
        if (s.onDocumentStateChanged) s.onDocumentStateChanged();
    };
    tabs.onCloseTab = ^(uint64_t docId) {
        __typeof__(self) s = weakSelf;
        if (!s) return;
        if (s.onRequestCloseDocument) s.onRequestCloseDocument(docId);
    };
    tabs.onNewTab = ^{
        __typeof__(self) s = weakSelf;
        if (!s || !s.store) return;
        [s syncActiveEditorStateToModel];
        s.store->create_untitled();
        [s reloadActiveDocument];
        [s.codeEditor focusEditor];
        if (s.onDocumentStateChanged) s.onDocumentStateChanged();
    };
    self.tabStrip = tabs;

    // Breadcrumb bar
    NSView *crumbBar = [[NSView alloc] initWithFrame:NSZeroRect];
    crumbBar.translatesAutoresizingMaskIntoConstraints = NO;
    self.breadcrumbBar = crumbBar;

    NSTextField *crumbLbl = [NSTextField labelWithString:@""];
    crumbLbl.font = [RLTheme uiFontOfSize:11.5 weight:NSFontWeightRegular];
    crumbLbl.textColor = [RLTheme mutedText];
    crumbLbl.lineBreakMode = NSLineBreakByTruncatingHead;
    crumbLbl.translatesAutoresizingMaskIntoConstraints = NO;
    [crumbBar addSubview:crumbLbl];
    self.breadcrumbLabel = crumbLbl;

    NSView *crumbDivider = [[NSView alloc] initWithFrame:NSZeroRect];
    crumbDivider.wantsLayer = YES;
    crumbDivider.layer.backgroundColor = [RLTheme subtleSeparatorColor].CGColor;
    crumbDivider.translatesAutoresizingMaskIntoConstraints = NO;
    [crumbBar addSubview:crumbDivider];

    // Conflict banner (hidden height 0 by default)
    RLConflictBannerView *conflict = [[RLConflictBannerView alloc] initWithFrame:NSZeroRect];
    conflict.translatesAutoresizingMaskIntoConstraints = NO;
    conflict.hidden = YES;
    conflict.onReloadFromDisk = ^{
        __typeof__(self) s = weakSelf;
        if (!s || !s.store) return;
        if (auto doc = s.store->active_document()) {
            doc->reload_from_disk();
            [s clearUndoManagerForDocumentId:doc->id()];
            s.displayedDocumentId = 0;
            [s reloadActiveDocument];
            if (s.onDocumentStateChanged) s.onDocumentStateChanged();
        }
    };
    conflict.onKeepMine = ^{
        __typeof__(self) s = weakSelf;
        if (!s || !s.store) return;
        if (auto doc = s.store->active_document()) {
            doc->resolve_conflict_keep_mine();
            [s updateConflictBannerVisibility];
            [s refreshTabsOnly];
            if (s.onDocumentStateChanged) s.onDocumentStateChanged();
        }
    };
    conflict.onSaveACopy = ^{
        __typeof__(self) s = weakSelf;
        if (!s || !s.store) return;
        if (auto doc = s.store->active_document()) {
            if (s.onRequestSaveAs) s.onRequestSaveAs(doc->id());
        }
    };
    conflict.onCompare = ^{
        __typeof__(self) s = weakSelf;
        if (!s || !s.store) return;
        if (auto doc = s.store->active_document()) {
            NSAlert *alert = [[NSAlert alloc] init];
            alert.messageText = @"External Disk Changes";
            NSString *preview = [NSString stringWithUTF8String:doc->conflict_disk_preview().c_str()] ?: @"";
            if (preview.length > 600) {
                preview = [[preview substringToIndex:600] stringByAppendingString:@"\n…"];
            }
            alert.informativeText = [NSString stringWithFormat:@"Disk version (%lu bytes):\n\n%@",
                                     (unsigned long)doc->conflict_disk_preview().size(), preview];
            [alert addButtonWithTitle:@"OK"];
            if (s.window) {
                [alert beginSheetModalForWindow:s.window completionHandler:nil];
            } else {
                [alert runModal];
            }
        }
    };
    [self addSubview:conflict];
    self.conflictBanner = conflict;

    // Find bar (hidden height 0 by default)
    RLFindBarView *find = [[RLFindBarView alloc] initWithFrame:NSZeroRect];
    find.translatesAutoresizingMaskIntoConstraints = NO;
    find.hidden = YES;
    find.onQueryChanged = ^(NSString *query, BOOL caseSensitive) {
        __typeof__(self) s = weakSelf;
        [s runFindWithQuery:query caseSensitive:caseSensitive jumpToFirst:YES];
    };
    find.onFindNext = ^{ [weakSelf findNext]; };
    find.onFindPrevious = ^{ [weakSelf findPrevious]; };
    find.onClose = ^{ [weakSelf hideFindBar]; };
    [self addSubview:find];
    self.findBar = find;

    // Code editor
    RLCodeEditorView *editor = [[RLCodeEditorView alloc] initWithFrame:NSZeroRect];
    editor.translatesAutoresizingMaskIntoConstraints = NO;
    editor.undoManagerProvider = ^NSUndoManager *{
        __typeof__(self) s = weakSelf;
        if (!s || !s.store) return nil;
        auto doc = s.store->active_document();
        if (!doc) return nil;
        NSNumber *key = @(doc->id());
        NSUndoManager *mgr = s.undoManagers[key];
        if (!mgr) {
            mgr = [[NSUndoManager alloc] init];
            s.undoManagers[key] = mgr;
        }
        return mgr;
    };
    editor.onTextChanged = ^(NSString *newText) {
        __typeof__(self) s = weakSelf;
        if (!s || !s.store) return;
        auto doc = s.store->active_document();
        if (!doc) return;
        std::string utf8 = newText ? newText.UTF8String : "";
        doc->set_text_from_editor(std::move(utf8), true);
        [s scheduleSyntaxHighlightForDocument:doc];
        [s refreshTabsOnly];
        [s updateStatusBarLabels];
        if (s.onDocumentStateChanged) s.onDocumentStateChanged();
    };
    editor.onSelectionChanged = ^(NSRange selectedRange, NSPoint scrollOffset) {
        __typeof__(self) s = weakSelf;
        if (!s || !s.store) return;
        if (auto doc = s.store->active_document()) {
            doc->view_state().caret_utf16 = selectedRange.location;
            doc->view_state().selection_length_utf16 = selectedRange.length;
            doc->view_state().scroll_x = scrollOffset.x;
            doc->view_state().scroll_y = scrollOffset.y;
            [s updateStatusBarLabels];
        }
    };
    [self addSubview:editor];
    self.codeEditor = editor;

    // Status bar
    NSView *status = [[NSView alloc] initWithFrame:NSZeroRect];
    status.wantsLayer = YES;
    status.layer.backgroundColor = [RLTheme editorBackground].CGColor;
    status.translatesAutoresizingMaskIntoConstraints = NO;
    [self addSubview:status];
    self.statusBar = status;

    NSView *statusTopBorder = [[NSView alloc] initWithFrame:NSZeroRect];
    statusTopBorder.wantsLayer = YES;
    statusTopBorder.layer.backgroundColor = [RLTheme separatorColor].CGColor;
    statusTopBorder.translatesAutoresizingMaskIntoConstraints = NO;
    [status addSubview:statusTopBorder];

    NSPopUpButton *langPopup = [[NSPopUpButton alloc] initWithFrame:NSZeroRect pullsDown:NO];
    langPopup.bordered = NO;
    langPopup.font = [RLTheme uiFontOfSize:11.5 weight:NSFontWeightRegular];
    langPopup.contentTintColor = [RLTheme mutedText];
    langPopup.translatesAutoresizingMaskIntoConstraints = NO;
    for (auto langId : relay::syntax::supported_languages()) {
        std::string_view name = relay::syntax::language_display_name(langId);
        [langPopup addItemWithTitle:[NSString stringWithUTF8String:std::string(name).c_str()]];
    }
    langPopup.target = self;
    langPopup.action = @selector(handleLanguageOverrideChanged:);
    [status addSubview:langPopup];
    self.languagePopup = langPopup;

    NSTextField *cursorLbl = [NSTextField labelWithString:@"Ln 1, Col 1"];
    cursorLbl.font = [RLTheme monoFontOfSize:11.0 weight:NSFontWeightRegular];
    cursorLbl.textColor = [RLTheme mutedText];
    cursorLbl.translatesAutoresizingMaskIntoConstraints = NO;
    [status addSubview:cursorLbl];
    self.cursorLabel = cursorLbl;

    NSTextField *encLbl = [NSTextField labelWithString:@"UTF-8"];
    encLbl.font = [RLTheme monoFontOfSize:11.0 weight:NSFontWeightRegular];
    encLbl.textColor = [RLTheme mutedText];
    encLbl.translatesAutoresizingMaskIntoConstraints = NO;
    [status addSubview:encLbl];
    self.encodingLabel = encLbl;

    NSTextField *leLbl = [NSTextField labelWithString:@"LF"];
    leLbl.font = [RLTheme monoFontOfSize:11.0 weight:NSFontWeightRegular];
    leLbl.textColor = [RLTheme mutedText];
    leLbl.translatesAutoresizingMaskIntoConstraints = NO;
    [status addSubview:leLbl];
    self.lineEndingLabel = leLbl;

    self.conflictHeightConstraint = [conflict.heightAnchor constraintEqualToConstant:0.0];
    self.findHeightConstraint = [find.heightAnchor constraintEqualToConstant:0.0];

    [rootStack addArrangedSubview:tabs];
    [rootStack addArrangedSubview:crumbBar];
    [rootStack addArrangedSubview:conflict];
    [rootStack addArrangedSubview:find];
    [rootStack addArrangedSubview:editor];
    [rootStack addArrangedSubview:status];

    [NSLayoutConstraint activateConstraints:@[
        [tabs.widthAnchor constraintEqualToAnchor:rootStack.widthAnchor],
        [tabs.heightAnchor constraintEqualToConstant:35.0],

        [crumbBar.widthAnchor constraintEqualToAnchor:rootStack.widthAnchor],
        [crumbBar.heightAnchor constraintEqualToConstant:28.0],

        [crumbLbl.leadingAnchor constraintEqualToAnchor:crumbBar.leadingAnchor constant:16.0],
        [crumbLbl.trailingAnchor constraintEqualToAnchor:crumbBar.trailingAnchor constant:-16.0],
        [crumbLbl.centerYAnchor constraintEqualToAnchor:crumbBar.centerYAnchor],

        [crumbDivider.leadingAnchor constraintEqualToAnchor:crumbBar.leadingAnchor],
        [crumbDivider.trailingAnchor constraintEqualToAnchor:crumbBar.trailingAnchor],
        [crumbDivider.bottomAnchor constraintEqualToAnchor:crumbBar.bottomAnchor],
        [crumbDivider.heightAnchor constraintEqualToConstant:1.0],

        [conflict.widthAnchor constraintEqualToAnchor:rootStack.widthAnchor],
        self.conflictHeightConstraint,

        [find.widthAnchor constraintEqualToAnchor:rootStack.widthAnchor],
        self.findHeightConstraint,

        [editor.widthAnchor constraintEqualToAnchor:rootStack.widthAnchor],

        [status.widthAnchor constraintEqualToAnchor:rootStack.widthAnchor],
        [status.heightAnchor constraintEqualToConstant:26.0],

        [statusTopBorder.topAnchor constraintEqualToAnchor:status.topAnchor],
        [statusTopBorder.leadingAnchor constraintEqualToAnchor:status.leadingAnchor],
        [statusTopBorder.trailingAnchor constraintEqualToAnchor:status.trailingAnchor],
        [statusTopBorder.heightAnchor constraintEqualToConstant:1.0],

        [langPopup.leadingAnchor constraintEqualToAnchor:status.leadingAnchor constant:10.0],
        [langPopup.centerYAnchor constraintEqualToAnchor:status.centerYAnchor],

        [leLbl.trailingAnchor constraintEqualToAnchor:status.trailingAnchor constant:-14.0],
        [leLbl.centerYAnchor constraintEqualToAnchor:status.centerYAnchor],

        [encLbl.trailingAnchor constraintEqualToAnchor:leLbl.leadingAnchor constant:-14.0],
        [encLbl.centerYAnchor constraintEqualToAnchor:status.centerYAnchor],

        [cursorLbl.trailingAnchor constraintEqualToAnchor:encLbl.leadingAnchor constant:-14.0],
        [cursorLbl.centerYAnchor constraintEqualToAnchor:status.centerYAnchor],
    ]];
}

- (relay::syntax::LanguageId)effectiveLanguageForDocument:(const std::shared_ptr<relay::documents::DocumentModel> &)doc {
    if (!doc) return relay::syntax::LanguageId::PlainText;
    if (doc->view_state().language_override.has_value()) {
        return relay::syntax::language_from_name(*doc->view_state().language_override);
    }
    if (doc->file_path().has_value()) {
        return relay::syntax::detect_language_for_path(*doc->file_path());
    }
    return relay::syntax::LanguageId::PlainText;
}

- (void)scheduleSyntaxHighlightForDocument:(const std::shared_ptr<relay::documents::DocumentModel> &)doc {
    if (!doc || !_syntaxQueue) return;
    uint64_t docId = doc->id();
    uint64_t rev = doc->edit_revision();
    auto lang = [self effectiveLanguageForDocument:doc];

    if (lang == relay::syntax::LanguageId::PlainText) {
        _highlightCache.erase(docId);
        [self.codeEditor clearHighlightSpans];
        return;
    }

    std::string snapshot = doc->utf8_text();
    __weak __typeof__(self) weakSelf = self;
    _syntaxQueue->enqueue(docId, rev, lang, std::move(snapshot), [weakSelf](relay::syntax::HighlightResult res) {
        dispatch_async(dispatch_get_main_queue(), ^{
            __typeof__(self) s = weakSelf;
            if (!s || !s.store) return;
            s->_highlightCache[res.document_id] = CachedHighlight{
                res.revision,
                res.language,
                res.spans
            };
            auto active = s.store->active_document();
            if (!active || active->id() != res.document_id) return;
            if (active->edit_revision() != res.revision) return; // Discard stale revision!
            [s.codeEditor applyHighlightSpans:res.spans];
        });
    });
}

- (void)reloadActiveDocument {
    if (!self.store) return;
    [self refreshTabsOnly];

    auto doc = self.store->active_document();
    if (!doc) {
        self.displayedDocumentId = 0;
        self.breadcrumbLabel.stringValue = @"";
        [self.codeEditor displayDocumentText:@"" selectedRange:NSMakeRange(0, 0) scrollOffset:NSZeroPoint];
        [self updateConflictBannerVisibility];
        [self updateStatusBarLabels];
        return;
    }

    [self updateBreadcrumbForDocument:doc];
    [self updateConflictBannerVisibility];

    NSString *text = [NSString stringWithUTF8String:doc->utf8_text().c_str()] ?: @"";
    NSRange sel = NSMakeRange(doc->view_state().caret_utf16, doc->view_state().selection_length_utf16);
    NSPoint scroll = NSMakePoint(doc->view_state().scroll_x, doc->view_state().scroll_y);

    self.displayedDocumentId = doc->id();
    auto lang = [self effectiveLanguageForDocument:doc];

    if (lang == relay::syntax::LanguageId::PlainText) {
        [self.codeEditor displayDocumentText:text
                               selectedRange:sel
                                scrollOffset:scroll
                              highlightSpans:nullptr];
    } else {
        auto it = _highlightCache.find(doc->id());
        if (it != _highlightCache.end() &&
            it->second.revision == doc->edit_revision() &&
            it->second.language == lang) {
            [self.codeEditor displayDocumentText:text
                                   selectedRange:sel
                                    scrollOffset:scroll
                                  highlightSpans:&it->second.spans];
        } else if (_syntaxEngine && doc->utf8_text().size() <= kSyncHighlightThresholdBytes) {
            auto res = _syntaxEngine->highlight_sync(doc->id(), doc->edit_revision(), lang, doc->utf8_text());
            auto &entry = _highlightCache[doc->id()];
            entry.revision = res.revision;
            entry.language = res.language;
            entry.spans = std::move(res.spans);
            [self.codeEditor displayDocumentText:text
                                   selectedRange:sel
                                    scrollOffset:scroll
                                  highlightSpans:&entry.spans];
        } else {
            [self.codeEditor displayDocumentText:text
                                   selectedRange:sel
                                    scrollOffset:scroll
                                  highlightSpans:nullptr];
            [self scheduleSyntaxHighlightForDocument:doc];
        }
    }
    [self updateStatusBarLabels];
}

- (void)refreshTabsOnly {
    if (!self.store) return;
    [self.tabStrip reloadWithDocuments:self.store->documents()
                      activeDocumentId:self.store->active_document_id()];
}

- (void)syncActiveEditorStateToModel {
    if (!self.store) return;
    auto doc = self.store->find_by_id(self.displayedDocumentId);
    if (!doc) return;
    NSRange sel = [self.codeEditor currentSelectedRange];
    NSPoint scroll = [self.codeEditor currentScrollOffset];
    doc->view_state().caret_utf16 = sel.location;
    doc->view_state().selection_length_utf16 = sel.length;
    doc->view_state().scroll_x = scroll.x;
    doc->view_state().scroll_y = scroll.y;
}

- (void)updateBreadcrumbForDocument:(const std::shared_ptr<relay::documents::DocumentModel> &)doc {
    if (!doc->file_path().has_value()) {
        self.breadcrumbLabel.stringValue = [NSString stringWithUTF8String:doc->display_name().c_str()] ?: @"Untitled";
        return;
    }
    if (self.tree && self.tree->is_open()) {
        std::error_code ec;
        auto rel = std::filesystem::relative(*doc->file_path(), self.tree->root(), ec);
        if (!ec && !rel.empty() && rel.string().rfind("..", 0) != 0) {
            NSMutableArray<NSString *> *parts = [NSMutableArray array];
            [parts addObject:[NSString stringWithUTF8String:self.tree->project_name().c_str()]];
            for (const auto &comp : rel) {
                [parts addObject:[NSString stringWithUTF8String:comp.string().c_str()]];
            }
            self.breadcrumbLabel.stringValue = [parts componentsJoinedByString:@"  ›  "];
            return;
        }
    }
    self.breadcrumbLabel.stringValue = [NSString stringWithUTF8String:doc->file_path()->string().c_str()];
}

- (void)updateConflictBannerVisibility {
    auto doc = self.store ? self.store->active_document() : nullptr;
    BOOL show = (doc && doc->has_external_conflict());
    self.conflictBanner.hidden = !show;
    self.conflictHeightConstraint.constant = show ? 36.0 : 0.0;
    if (show) {
        [self.conflictBanner setFileName:[NSString stringWithUTF8String:doc->display_name().c_str()]];
    }
}

- (void)updateStatusBarLabels {
    auto doc = self.store ? self.store->active_document() : nullptr;
    if (!doc) {
        self.cursorLabel.stringValue = @"Ln 1, Col 1";
        self.encodingLabel.stringValue = @"UTF-8";
        self.lineEndingLabel.stringValue = @"LF";
        return;
    }

    auto lc = doc->line_col_for_utf16_offset(doc->view_state().caret_utf16);
    self.cursorLabel.stringValue = [NSString stringWithFormat:@"Ln %zu, Col %zu", lc.line, lc.col];
    self.encodingLabel.stringValue = doc->has_utf8_bom() ? @"UTF-8 BOM" : @"UTF-8";
    self.lineEndingLabel.stringValue = [NSString stringWithUTF8String:doc->line_ending_label().c_str()];

    auto lang = [self effectiveLanguageForDocument:doc];
    std::string_view langName = relay::syntax::language_display_name(lang);
    [self.languagePopup selectItemWithTitle:[NSString stringWithUTF8String:std::string(langName).c_str()]];
}

- (void)handleLanguageOverrideChanged:(NSPopUpButton *)sender {
    if (!self.store) return;
    auto doc = self.store->active_document();
    if (!doc) return;
    NSString *title = sender.selectedItem.title;
    if (title) {
        doc->view_state().language_override = std::string(title.UTF8String);
        [self scheduleSyntaxHighlightForDocument:doc];
        [self updateStatusBarLabels];
    }
}

- (void)showFindBar {
    self.findBarVisible = YES;
    self.findBar.hidden = NO;
    self.findHeightConstraint.constant = 36.0;
    [self.findBar focusSearchField];
    if ([self.findBar currentQuery].length > 0) {
        [self runFindWithQuery:[self.findBar currentQuery]
                 caseSensitive:[self.findBar isCaseSensitive]
                   jumpToFirst:NO];
    }
}

- (void)hideFindBar {
    self.findBarVisible = NO;
    self.findBar.hidden = YES;
    self.findHeightConstraint.constant = 0.0;
    _findMatches.clear();
    [self.codeEditor focusEditor];
}

- (void)runFindWithQuery:(NSString *)query caseSensitive:(BOOL)caseSensitive jumpToFirst:(BOOL)jump {
    auto doc = self.store ? self.store->active_document() : nullptr;
    if (!doc || query.length == 0) {
        _findMatches.clear();
        [self.findBar updateMatchStatus:@""];
        return;
    }

    _findMatches = relay::documents::FindEngine::find_all(
        doc->utf8_text(), query.UTF8String, caseSensitive == YES);

    if (_findMatches.empty()) {
        [self.findBar updateMatchStatus:@"0 matches"];
        return;
    }

    if (jump) {
        size_t caret = [self.codeEditor currentSelectedRange].location;
        auto idx = relay::documents::FindEngine::next_match_index(_findMatches, caret, true);
        _currentFindIndex = idx.value_or(0);
        const auto &m = _findMatches[_currentFindIndex];
        [self.codeEditor selectRangeAndReveal:NSMakeRange(m.utf16_start, m.utf16_length)];
    } else if (_currentFindIndex >= _findMatches.size()) {
        _currentFindIndex = 0;
    }
    [self.findBar updateMatchStatus:[NSString stringWithFormat:@"%zu of %zu",
                                     _currentFindIndex + 1, _findMatches.size()]];
}

- (void)findNext {
    if (_findMatches.empty()) {
        [self runFindWithQuery:[self.findBar currentQuery]
                 caseSensitive:[self.findBar isCaseSensitive]
                   jumpToFirst:YES];
        return;
    }
    size_t caret = NSMaxRange([self.codeEditor currentSelectedRange]);
    auto idx = relay::documents::FindEngine::next_match_index(_findMatches, caret, true);
    if (idx.has_value()) {
        _currentFindIndex = *idx;
        const auto &m = _findMatches[_currentFindIndex];
        [self.codeEditor selectRangeAndReveal:NSMakeRange(m.utf16_start, m.utf16_length)];
        [self.findBar updateMatchStatus:[NSString stringWithFormat:@"%zu of %zu",
                                         _currentFindIndex + 1, _findMatches.size()]];
    }
}

- (void)findPrevious {
    if (_findMatches.empty()) return;
    size_t caret = [self.codeEditor currentSelectedRange].location;
    auto idx = relay::documents::FindEngine::next_match_index(_findMatches, caret, false);
    if (idx.has_value()) {
        _currentFindIndex = *idx;
        const auto &m = _findMatches[_currentFindIndex];
        [self.codeEditor selectRangeAndReveal:NSMakeRange(m.utf16_start, m.utf16_length)];
        [self.findBar updateMatchStatus:[NSString stringWithFormat:@"%zu of %zu",
                                         _currentFindIndex + 1, _findMatches.size()]];
    }
}

- (void)revealLine1Based:(NSUInteger)line1Based {
    [self.codeEditor revealLine1Based:line1Based];
}

- (void)focusEditor {
    [self.codeEditor focusEditor];
}

- (void)clearUndoManagerForDocumentId:(uint64_t)documentId {
    [self.undoManagers removeObjectForKey:@(documentId)];
}

@end
