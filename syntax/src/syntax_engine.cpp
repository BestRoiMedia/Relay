#include <relay/syntax/syntax_engine.hpp>
#include <relay/syntax/utf16_mapper.hpp>

#include <tree_sitter/api.h>

#include <algorithm>
#include <cctype>
#include <fstream>
#include <mutex>
#include <unordered_set>

extern "C" {
const TSLanguage* tree_sitter_swift(void);
const TSLanguage* tree_sitter_json(void);
}

namespace relay::syntax {

namespace {

const char* kFallbackJsonHighlights = R"scm(
(pair key: (_) @string.special.key)
(string) @string
(number) @number
[(null) (true) (false)] @constant.builtin
(escape_sequence) @escape
(comment) @comment
)scm";

const char* kFallbackSwiftHighlights = R"scm(
(comment) @comment
(multiline_comment) @comment
(line_string_literal) @string
(multi_line_string_literal) @string
(integer_literal) @number
(real_literal) @number
(boolean_literal) @constant.builtin
(type_identifier) @type
(function_declaration name: (simple_identifier) @function.method)
(call_expression (simple_identifier) @function)
(navigation_expression suffix: (navigation_suffix (simple_identifier) @property))
[
  "import" "struct" "class" "enum" "protocol" "extension" "func" "init" "deinit"
  "var" "let" "if" "else" "switch" "case" "default" "for" "while" "repeat"
  "return" "break" "continue" "guard" "defer" "do" "try" "catch" "throw" "throws"
  "async" "await" "in" "is" "as" "where" "typealias" "associatedtype"
  "private" "fileprivate" "internal" "public" "open" "static" "final" "mutating" "override"
] @keyword
(self_expression) @variable.builtin
(super_expression) @variable.builtin
)scm";

std::string read_file_if_exists(const std::filesystem::path& p) {
    std::error_code ec;
    if (!std::filesystem::is_regular_file(p, ec)) return {};
    std::ifstream in(p, std::ios::binary);
    if (!in) return {};
    return std::string((std::istreambuf_iterator<char>(in)), std::istreambuf_iterator<char>());
}

TokenKind map_capture_name(std::string_view name) {
    if (name.rfind("comment", 0) == 0) return TokenKind::Comment;
    if (name.rfind("string.special.key", 0) == 0) return TokenKind::Property;
    if (name.rfind("string", 0) == 0 || name == "escape") return TokenKind::String;
    if (name.rfind("number", 0) == 0 || name == "float") return TokenKind::Number;
    if (name.rfind("boolean", 0) == 0 || name.rfind("constant", 0) == 0) return TokenKind::Constant;
    if (name.rfind("keyword", 0) == 0 || name == "include" || name == "conditional" ||
        name == "repeat" || name == "exception" || name == "storageclass") {
        return TokenKind::Keyword;
    }
    if (name.rfind("type", 0) == 0 || name == "constructor") return TokenKind::Type;
    if (name.rfind("function", 0) == 0 || name.rfind("method", 0) == 0) return TokenKind::Function;
    if (name == "property" || name == "field" || name.rfind("attribute", 0) == 0) return TokenKind::Property;
    if (name == "variable.builtin") return TokenKind::Keyword;
    if (name.rfind("operator", 0) == 0) return TokenKind::Operator;
    if (name.rfind("punctuation", 0) == 0) return TokenKind::Punctuation;
    return TokenKind::Default;
}

int token_priority(TokenKind kind) {
    switch (kind) {
        case TokenKind::Property: return 95;
        case TokenKind::Comment: return 90;
        case TokenKind::String: return 85;
        case TokenKind::Keyword: return 80;
        case TokenKind::Constant: return 75;
        case TokenKind::Number: return 70;
        case TokenKind::Type: return 65;
        case TokenKind::Function: return 60;
        case TokenKind::Operator: return 40;
        case TokenKind::Punctuation: return 20;
        case TokenKind::Default: return 0;
    }
    return 0;
}

struct ByteSpan {
    uint32_t start = 0;
    uint32_t end = 0;
    TokenKind kind = TokenKind::Default;
};

std::vector<HighlightSpan> convert_and_resolve_spans(const std::vector<ByteSpan>& raw_spans,
                                                     const Utf16Mapper& mapper) {
    if (raw_spans.empty()) return {};

    std::vector<ByteSpan> sorted = raw_spans;
    std::sort(sorted.begin(), sorted.end(), [](const ByteSpan& a, const ByteSpan& b) {
        if (a.start != b.start) return a.start < b.start;
        return token_priority(a.kind) > token_priority(b.kind);
    });

    std::vector<HighlightSpan> out;
    out.reserve(sorted.size());
    uint32_t last_end_u16 = 0;

    for (const auto& s : sorted) {
        if (s.end <= s.start || s.kind == TokenKind::Default) continue;
        uint32_t u16_start = mapper.utf16_offset_for_byte(s.start);
        uint32_t u16_end = mapper.utf16_offset_for_byte(s.end);
        if (u16_end <= u16_start) continue;

        if (u16_start < last_end_u16) {
            // Skip lower-priority overlapping spans (e.g. @variable inside @keyword or @string)
            continue;
        }
        out.push_back({u16_start, u16_end - u16_start, s.kind});
        last_end_u16 = u16_end;
    }
    return out;
}

bool is_ident_start(unsigned char c) {
    return std::isalpha(c) || c == '_';
}

bool is_ident_char(unsigned char c) {
    return std::isalnum(c) || c == '_';
}

const std::unordered_set<std::string_view>& keywords_for(LanguageId lang) {
    static const std::unordered_set<std::string_view> kPython = {
        "False", "None", "True", "and", "as", "assert", "async", "await", "break",
        "class", "continue", "def", "del", "elif", "else", "except", "finally",
        "for", "from", "global", "if", "import", "in", "is", "lambda", "nonlocal",
        "not", "or", "pass", "raise", "return", "try", "while", "with", "yield", "self"
    };
    static const std::unordered_set<std::string_view> kJsTs = {
        "async", "await", "break", "case", "catch", "class", "const", "continue",
        "debugger", "default", "delete", "do", "else", "enum", "export", "extends",
        "false", "finally", "for", "from", "function", "if", "implements", "import",
        "in", "instanceof", "interface", "let", "new", "null", "of", "package",
        "private", "protected", "public", "return", "static", "super", "switch",
        "this", "throw", "true", "try", "type", "typeof", "undefined", "var",
        "void", "while", "with", "yield"
    };
    static const std::unordered_set<std::string_view> kShell = {
        "if", "then", "else", "elif", "fi", "case", "esac", "for", "select",
        "while", "until", "do", "done", "in", "function", "time", "export",
        "local", "readonly", "return", "exit", "true", "false"
    };
    static const std::unordered_set<std::string_view> kCpp = {
        "alignas", "alignof", "auto", "bool", "break", "case", "catch", "char",
        "class", "const", "constexpr", "consteval", "continue", "default", "delete",
        "do", "double", "else", "enum", "explicit", "export", "extern", "false",
        "float", "for", "friend", "if", "inline", "int", "long", "mutable",
        "namespace", "new", "noexcept", "nullptr", "operator", "override", "private",
        "protected", "public", "return", "short", "signed", "sizeof", "static",
        "struct", "switch", "template", "this", "throw", "true", "try", "typedef",
        "typename", "union", "unsigned", "using", "virtual", "void", "volatile", "while"
    };
    static const std::unordered_set<std::string_view> kEmpty = {};

    switch (lang) {
        case LanguageId::Python: return kPython;
        case LanguageId::TypeScript:
        case LanguageId::JavaScript: return kJsTs;
        case LanguageId::Shell: return kShell;
        case LanguageId::Cpp: return kCpp;
        default: return kEmpty;
    }
}

std::vector<ByteSpan> highlight_markdown_lexical(std::string_view text) {
    std::vector<ByteSpan> spans;
    size_t i = 0;
    const size_t n = text.size();
    bool in_fence = false;

    while (i < n) {
        size_t line_end = text.find('\n', i);
        if (line_end == std::string_view::npos) line_end = n;
        std::string_view line = text.substr(i, line_end - i);

        if (line.rfind("```", 0) == 0) {
            spans.push_back({static_cast<uint32_t>(i), static_cast<uint32_t>(line_end), TokenKind::Comment});
            in_fence = !in_fence;
        } else if (in_fence) {
            spans.push_back({static_cast<uint32_t>(i), static_cast<uint32_t>(line_end), TokenKind::String});
        } else if (!line.empty() && line[0] == '#') {
            spans.push_back({static_cast<uint32_t>(i), static_cast<uint32_t>(line_end), TokenKind::Keyword});
        } else {
            // Inline code `...`
            size_t pos = i;
            while (pos < line_end) {
                if (text[pos] == '`') {
                    size_t close = text.find('`', pos + 1);
                    if (close != std::string_view::npos && close < line_end) {
                        spans.push_back({static_cast<uint32_t>(pos), static_cast<uint32_t>(close + 1), TokenKind::String});
                        pos = close + 1;
                        continue;
                    }
                }
                ++pos;
            }
        }
        i = (line_end < n) ? line_end + 1 : n;
    }
    return spans;
}

std::vector<ByteSpan> highlight_generic_lexical(LanguageId lang, std::string_view text) {
    if (lang == LanguageId::Markdown) {
        return highlight_markdown_lexical(text);
    }

    std::vector<ByteSpan> spans;
    const auto& kw = keywords_for(lang);
    const bool hash_comment = (lang == LanguageId::Python || lang == LanguageId::Shell);
    const bool slash_comment = (lang == LanguageId::Cpp || lang == LanguageId::TypeScript ||
                                lang == LanguageId::JavaScript);

    size_t i = 0;
    const size_t n = text.size();
    while (i < n) {
        unsigned char c = static_cast<unsigned char>(text[i]);

        if (hash_comment && c == '#') {
            size_t end = text.find('\n', i);
            if (end == std::string_view::npos) end = n;
            spans.push_back({static_cast<uint32_t>(i), static_cast<uint32_t>(end), TokenKind::Comment});
            i = end;
            continue;
        }
        if (slash_comment && c == '/' && i + 1 < n) {
            if (text[i + 1] == '/') {
                size_t end = text.find('\n', i);
                if (end == std::string_view::npos) end = n;
                spans.push_back({static_cast<uint32_t>(i), static_cast<uint32_t>(end), TokenKind::Comment});
                i = end;
                continue;
            }
            if (text[i + 1] == '*') {
                size_t end = text.find("*/", i + 2);
                end = (end == std::string_view::npos) ? n : (end + 2);
                spans.push_back({static_cast<uint32_t>(i), static_cast<uint32_t>(end), TokenKind::Comment});
                i = end;
                continue;
            }
        }
        if (c == '"' || c == '\'' || (c == '`' && (lang == LanguageId::JavaScript || lang == LanguageId::TypeScript))) {
            char quote = static_cast<char>(c);
            size_t start = i++;
            while (i < n) {
                if (text[i] == '\\' && i + 1 < n) {
                    i += 2;
                    continue;
                }
                if (text[i] == quote) {
                    ++i;
                    break;
                }
                if (text[i] == '\n' && quote != '`') {
                    break;
                }
                ++i;
            }
            spans.push_back({static_cast<uint32_t>(start), static_cast<uint32_t>(i), TokenKind::String});
            continue;
        }
        if (std::isdigit(c)) {
            size_t start = i++;
            while (i < n && (std::isalnum(static_cast<unsigned char>(text[i])) || text[i] == '.' || text[i] == '_')) {
                ++i;
            }
            spans.push_back({static_cast<uint32_t>(start), static_cast<uint32_t>(i), TokenKind::Number});
            continue;
        }
        if (is_ident_start(c)) {
            size_t start = i++;
            while (i < n && is_ident_char(static_cast<unsigned char>(text[i]))) {
                ++i;
            }
            std::string_view word = text.substr(start, i - start);
            if (kw.find(word) != kw.end()) {
                spans.push_back({static_cast<uint32_t>(start), static_cast<uint32_t>(i), TokenKind::Keyword});
            } else if (std::isupper(static_cast<unsigned char>(word[0]))) {
                spans.push_back({static_cast<uint32_t>(start), static_cast<uint32_t>(i), TokenKind::Type});
            }
            continue;
        }
        ++i;
    }
    return spans;
}

} // namespace

struct SyntaxEngine::Impl {
    mutable std::mutex mutex;
    std::vector<std::filesystem::path> search_paths;
    mutable TSQuery* swift_query = nullptr;
    mutable TSQuery* json_query = nullptr;

    ~Impl() {
        if (swift_query) ts_query_delete(swift_query);
        if (json_query) ts_query_delete(json_query);
    }

    std::string load_query_source(std::string_view lang_dir, const char* fallback) const {
        for (const auto& base : search_paths) {
            auto p1 = base / lang_dir / "highlights.scm";
            if (auto s = read_file_if_exists(p1); !s.empty()) return s;
            auto p2 = base / ("tree-sitter-" + std::string(lang_dir)) / "queries" / "highlights.scm";
            if (auto s = read_file_if_exists(p2); !s.empty()) return s;
        }
        return std::string(fallback);
    }

    TSQuery* compile_query(const TSLanguage* lang, std::string_view lang_dir, const char* fallback) const {
        std::string src = load_query_source(lang_dir, fallback);
        uint32_t err_offset = 0;
        TSQueryError err_type = TSQueryErrorNone;
        TSQuery* q = ts_query_new(lang, src.data(), static_cast<uint32_t>(src.size()), &err_offset, &err_type);
        if (!q && src != fallback) {
            std::string fb(fallback);
            q = ts_query_new(lang, fb.data(), static_cast<uint32_t>(fb.size()), &err_offset, &err_type);
        }
        return q;
    }

    const TSQuery* get_swift_query() const {
        std::lock_guard<std::mutex> lock(mutex);
        if (!swift_query) {
            swift_query = compile_query(tree_sitter_swift(), "swift", kFallbackSwiftHighlights);
        }
        return swift_query;
    }

    const TSQuery* get_json_query() const {
        std::lock_guard<std::mutex> lock(mutex);
        if (!json_query) {
            json_query = compile_query(tree_sitter_json(), "json", kFallbackJsonHighlights);
        }
        return json_query;
    }
};

SyntaxEngine::SyntaxEngine() : impl_(std::make_unique<Impl>()) {}
SyntaxEngine::~SyntaxEngine() = default;

void SyntaxEngine::add_query_search_path(const std::filesystem::path& dir) {
    std::lock_guard<std::mutex> lock(impl_->mutex);
    impl_->search_paths.push_back(dir);
    if (impl_->swift_query) {
        ts_query_delete(impl_->swift_query);
        impl_->swift_query = nullptr;
    }
    if (impl_->json_query) {
        ts_query_delete(impl_->json_query);
        impl_->json_query = nullptr;
    }
}

HighlightResult SyntaxEngine::highlight_sync(uint64_t document_id,
                                             uint64_t revision,
                                             LanguageId language,
                                             std::string_view utf8_text) const {
    HighlightResult result;
    result.document_id = document_id;
    result.revision = revision;
    result.language = language;

    if (language == LanguageId::PlainText || utf8_text.empty()) {
        return result;
    }

    Utf16Mapper mapper(utf8_text);

    if (language == LanguageId::Swift || language == LanguageId::Json) {
        const TSLanguage* ts_lang = (language == LanguageId::Swift) ? tree_sitter_swift() : tree_sitter_json();
        const TSQuery* ts_query = (language == LanguageId::Swift) ? impl_->get_swift_query() : impl_->get_json_query();
        if (!ts_lang || !ts_query) {
            return result;
        }

        TSParser* parser = ts_parser_new();
        if (!parser) return result;

        if (!ts_parser_set_language(parser, ts_lang)) {
            ts_parser_delete(parser);
            return result;
        }

        TSTree* tree = ts_parser_parse_string(parser, nullptr, utf8_text.data(), static_cast<uint32_t>(utf8_text.size()));
        if (!tree) {
            ts_parser_delete(parser);
            return result;
        }

        TSQueryCursor* cursor = ts_query_cursor_new();
        ts_query_cursor_exec(cursor, ts_query, ts_tree_root_node(tree));

        std::vector<ByteSpan> raw_spans;
        TSQueryMatch match;
        uint32_t capture_idx = 0;
        while (ts_query_cursor_next_capture(cursor, &match, &capture_idx)) {
            if (capture_idx >= match.capture_count) continue;
            const TSQueryCapture& cap = match.captures[capture_idx];
            uint32_t name_len = 0;
            const char* name_ptr = ts_query_capture_name_for_id(ts_query, cap.index, &name_len);
            if (!name_ptr || name_len == 0) continue;

            TokenKind kind = map_capture_name(std::string_view(name_ptr, name_len));
            if (kind == TokenKind::Default) continue;

            uint32_t start = ts_node_start_byte(cap.node);
            uint32_t end = ts_node_end_byte(cap.node);
            if (end > start) {
                raw_spans.push_back({start, end, kind});
            }
        }

        ts_query_cursor_delete(cursor);
        ts_tree_delete(tree);
        ts_parser_delete(parser);

        result.spans = convert_and_resolve_spans(raw_spans, mapper);
        return result;
    }

    auto raw_spans = highlight_generic_lexical(language, utf8_text);
    result.spans = convert_and_resolve_spans(raw_spans, mapper);
    return result;
}

AsyncSyntaxQueue::AsyncSyntaxQueue(std::shared_ptr<SyntaxEngine> engine)
    : engine_(std::move(engine)), worker_(&AsyncSyntaxQueue::worker_loop, this) {}

AsyncSyntaxQueue::~AsyncSyntaxQueue() {
    shutdown();
}

void AsyncSyntaxQueue::enqueue(uint64_t document_id,
                               uint64_t revision,
                               LanguageId language,
                               std::string utf8_snapshot,
                               Callback callback) {
    {
        std::lock_guard<std::mutex> lock(mutex_);
        if (stopping_) return;
        bool already_queued = (pending_by_doc_.find(document_id) != pending_by_doc_.end());
        pending_by_doc_[document_id] = Job{
            document_id,
            revision,
            language,
            std::move(utf8_snapshot),
            std::move(callback)
        };
        if (!already_queued) {
            queue_order_.push_back(document_id);
        }
    }
    cv_.notify_one();
}

void AsyncSyntaxQueue::cancel_document(uint64_t document_id) {
    std::lock_guard<std::mutex> lock(mutex_);
    pending_by_doc_.erase(document_id);
}

void AsyncSyntaxQueue::shutdown() {
    {
        std::lock_guard<std::mutex> lock(mutex_);
        if (stopping_) return;
        stopping_ = true;
    }
    cv_.notify_all();
    if (worker_.joinable()) {
        worker_.join();
    }
}

void AsyncSyntaxQueue::worker_loop() {
    while (true) {
        Job job;
        {
            std::unique_lock<std::mutex> lock(mutex_);
            cv_.wait(lock, [this]() { return stopping_ || !queue_order_.empty(); });
            if (stopping_ && queue_order_.empty()) {
                return;
            }
            uint64_t doc_id = queue_order_.front();
            queue_order_.pop_front();
            auto it = pending_by_doc_.find(doc_id);
            if (it == pending_by_doc_.end()) {
                continue;
            }
            job = std::move(it->second);
            pending_by_doc_.erase(it);
        }

        if (engine_ && job.callback) {
            HighlightResult res = engine_->highlight_sync(
                job.document_id, job.revision, job.language, job.utf8_snapshot);
            job.callback(std::move(res));
        }
    }
}

} // namespace relay::syntax
