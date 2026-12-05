#include <relay/syntax/syntax_engine.hpp>
#include <relay/syntax/syntax_types.hpp>
#include <relay/syntax/utf16_mapper.hpp>

#include <atomic>
#undef NDEBUG
#include <cassert>
#include <chrono>
#include <condition_variable>
#include <iostream>
#include <mutex>
#include <string>

using namespace relay::syntax;

namespace {

bool has_span_with(const HighlightResult& res, TokenKind kind, uint32_t start, uint32_t len) {
    for (const auto& s : res.spans) {
        if (s.kind == kind && s.utf16_start == start && s.utf16_length == len) {
            return true;
        }
    }
    return false;
}

bool has_kind(const HighlightResult& res, TokenKind kind) {
    for (const auto& s : res.spans) {
        if (s.kind == kind) return true;
    }
    return false;
}

void test_language_registry() {
    assert(detect_language_for_path("Sources/Timeline.swift") == LanguageId::Swift);
    assert(detect_language_for_path("Fixtures/events.json") == LanguageId::Json);
    assert(detect_language_for_path("README.md") == LanguageId::Markdown);
    assert(detect_language_for_path("script.py") == LanguageId::Python);
    assert(detect_language_for_path("app.ts") == LanguageId::TypeScript);
    assert(detect_language_for_path("index.js") == LanguageId::JavaScript);
    assert(detect_language_for_path("run.sh") == LanguageId::Shell);
    assert(detect_language_for_path("main.cpp") == LanguageId::Cpp);
    assert(detect_language_for_path("notes.txt") == LanguageId::PlainText);

    assert(language_from_name("Plain Text") == LanguageId::PlainText);
    assert(language_from_name("Swift") == LanguageId::Swift);
    assert(language_from_name("JSON") == LanguageId::Json);
}

void test_swift_and_json_treesitter(SyntaxEngine& engine) {
    const std::string swift_code =
        "import Foundation\n"
        "// Comment\n"
        "struct Timeline {\n"
        "    let count = 42\n"
        "    let label = \"ok\"\n"
        "}\n";

    auto swift_res = engine.highlight_sync(1, 1, LanguageId::Swift, swift_code);
    assert(!swift_res.spans.empty());
    assert(has_kind(swift_res, TokenKind::Keyword));
    assert(has_kind(swift_res, TokenKind::Comment));
    assert(has_kind(swift_res, TokenKind::Type));
    assert(has_kind(swift_res, TokenKind::Number));
    assert(has_kind(swift_res, TokenKind::String));

    const std::string json_code = "{\"event\": \"e04\", \"seq\": 4, \"ok\": true}\n";
    auto json_res = engine.highlight_sync(2, 1, LanguageId::Json, json_code);
    assert(!json_res.spans.empty());
    assert(has_kind(json_res, TokenKind::Property));
    assert(has_kind(json_res, TokenKind::String));
    assert(has_kind(json_res, TokenKind::Number));
    assert(has_kind(json_res, TokenKind::Constant));

    auto plain_res = engine.highlight_sync(1, 2, LanguageId::PlainText, swift_code);
    assert(plain_res.spans.empty());
}

void test_utf16_emoji_and_combining_accuracy(SyntaxEngine& engine) {
    // "🚀" is 4 UTF-8 bytes, 2 UTF-16 code units.
    // "e\u0301" is 'e' (1 UTF-16) + combining acute (1 UTF-16) = 2 UTF-16 units, 3 UTF-8 bytes.
    const std::string code = "let s = \"🚀e\u0301\"\nlet x = 99\n";
    // Line 1 in UTF-16:
    // "let s = " -> 8
    // "\"🚀e\u0301\"" -> 1 (") + 2 (🚀) + 1 (e) + 1 (\u0301) + 1 (") = 6
    // "\n" -> 1
    // "let" on line 2 starts at UTF-16 offset 15, length 3
    // "99" on line 2 starts at UTF-16 offset 23, length 2

    Utf16Mapper mapper(code);
    assert(mapper.total_utf16_length() == 26);

    auto res = engine.highlight_sync(3, 1, LanguageId::Swift, code);
    assert(has_span_with(res, TokenKind::Keyword, 0, 3));
    assert(has_span_with(res, TokenKind::Keyword, 15, 3));
    assert(has_span_with(res, TokenKind::Number, 23, 2));
}

void test_async_queue_and_staleness(std::shared_ptr<SyntaxEngine> engine) {
    AsyncSyntaxQueue queue(engine);
    std::mutex m;
    std::condition_variable cv;
    uint64_t latest_applied_rev = 0;
    std::atomic<uint64_t> expected_doc_rev{2};
    bool got_rev2 = false;

    // Enqueue rev 1 and rev 2 rapidly; rev 2 should win or stale rev 1 is dropped by UI check
    queue.enqueue(10, 1, LanguageId::Swift, "let a = 1\n", [&](HighlightResult res) {
        std::lock_guard<std::mutex> lock(m);
        if (res.revision == expected_doc_rev.load()) {
            latest_applied_rev = res.revision;
            got_rev2 = true;
            cv.notify_all();
        }
    });
    queue.enqueue(10, 2, LanguageId::Swift, "let b = 2\n", [&](HighlightResult res) {
        std::lock_guard<std::mutex> lock(m);
        if (res.revision == expected_doc_rev.load()) {
            latest_applied_rev = res.revision;
            got_rev2 = true;
            cv.notify_all();
        }
    });

    {
        std::unique_lock<std::mutex> lock(m);
        bool ok = cv.wait_for(lock, std::chrono::seconds(5), [&]() { return got_rev2; });
        assert(ok);
        assert(latest_applied_rev == 2);
    }
    queue.shutdown();
}

void test_large_1mib_swift_throughput(SyntaxEngine& engine) {
    std::string chunk = "struct Item { let value: Int = 42 }\n";
    std::string big;
    big.reserve(1050000);
    while (big.size() < 1024 * 1024) {
        big.append(chunk);
    }

    auto t0 = std::chrono::steady_clock::now();
    auto res = engine.highlight_sync(99, 1, LanguageId::Swift, big);
    auto t1 = std::chrono::steady_clock::now();
    auto ms = std::chrono::duration_cast<std::chrono::milliseconds>(t1 - t0).count();

    assert(!res.spans.empty());
    std::cout << "1 MiB Swift parse+highlight took " << ms << " ms (" << res.spans.size() << " spans)\n";
    assert(ms < 2000); // Should be well under 2s even in debug, ~50-200ms in Release
}

void test_other_languages(SyntaxEngine& engine) {
    assert(!engine.highlight_sync(5, 1, LanguageId::Markdown, "# Title\n`code`\n").spans.empty());
    assert(!engine.highlight_sync(6, 1, LanguageId::Python, "def foo():\n    return 1\n").spans.empty());
    assert(!engine.highlight_sync(7, 1, LanguageId::TypeScript, "const x: number = 1;\n").spans.empty());
    assert(!engine.highlight_sync(8, 1, LanguageId::Shell, "export FOO=\"bar\"\n").spans.empty());
    assert(!engine.highlight_sync(9, 1, LanguageId::Cpp, "int main() { return 0; }\n").spans.empty());
}

} // namespace

int main() {
    auto engine = std::make_shared<SyntaxEngine>();
    engine->add_query_search_path(std::filesystem::path(RELAY_SOURCE_DIR) / "third_party");

    test_language_registry();
    test_swift_and_json_treesitter(*engine);
    test_utf16_emoji_and_combining_accuracy(*engine);
    test_async_queue_and_staleness(engine);
    test_large_1mib_swift_throughput(*engine);
    test_other_languages(*engine);

    std::cout << "relay_syntax_tests: all tests passed.\n";
    return 0;
}
