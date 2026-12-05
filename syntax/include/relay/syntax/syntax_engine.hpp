#pragma once

#include <relay/syntax/syntax_types.hpp>

#include <condition_variable>
#include <deque>
#include <filesystem>
#include <functional>
#include <memory>
#include <mutex>
#include <string>
#include <string_view>
#include <thread>
#include <unordered_map>
#include <vector>

namespace relay::syntax {

class SyntaxEngine {
public:
    SyntaxEngine();
    ~SyntaxEngine();

    SyntaxEngine(const SyntaxEngine&) = delete;
    SyntaxEngine& operator=(const SyntaxEngine&) = delete;

    // Optional search directories for highlights.scm (e.g. App Bundle Resources/Queries)
    void add_query_search_path(const std::filesystem::path& dir);

    HighlightResult highlight_sync(uint64_t document_id,
                                   uint64_t revision,
                                   LanguageId language,
                                   std::string_view utf8_text) const;

private:
    struct Impl;
    std::unique_ptr<Impl> impl_;
};

class AsyncSyntaxQueue {
public:
    explicit AsyncSyntaxQueue(std::shared_ptr<SyntaxEngine> engine);
    ~AsyncSyntaxQueue();

    AsyncSyntaxQueue(const AsyncSyntaxQueue&) = delete;
    AsyncSyntaxQueue& operator=(const AsyncSyntaxQueue&) = delete;

    using Callback = std::function<void(HighlightResult)>;

    void enqueue(uint64_t document_id,
                 uint64_t revision,
                 LanguageId language,
                 std::string utf8_snapshot,
                 Callback callback);

    void cancel_document(uint64_t document_id);
    void shutdown();

private:
    struct Job {
        uint64_t document_id = 0;
        uint64_t revision = 0;
        LanguageId language = LanguageId::PlainText;
        std::string utf8_snapshot;
        Callback callback;
    };

    void worker_loop();

    std::shared_ptr<SyntaxEngine> engine_;
    std::mutex mutex_;
    std::condition_variable cv_;
    std::deque<uint64_t> queue_order_;
    std::unordered_map<uint64_t, Job> pending_by_doc_;
    bool stopping_ = false;
    std::thread worker_;
};

} // namespace relay::syntax
