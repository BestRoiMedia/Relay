#pragma once

#include <cstddef>
#include <cstdint>
#include <deque>
#include <filesystem>
#include <mutex>
#include <optional>
#include <string>
#include <unordered_set>
#include <vector>

#include <relay/core/types.hpp>

namespace relay::bridge {

class EventJournal {
public:
    explicit EventJournal(std::filesystem::path journal_path,
                          size_t max_retained = relay::core::kMaxRetainedEvents);

    bool open_or_load(std::string* error = nullptr);

    struct AppendResult {
        bool accepted = false;
        bool deduplicated = false;
        int64_t seq = 0;
        relay::core::EventEnvelope envelope;
    };

    AppendResult append(relay::core::EventEnvelope envelope);

    struct ReplayResult {
        std::optional<relay::core::SequenceGap> gap;
        std::vector<relay::core::EventEnvelope> events;
    };

    ReplayResult replay_after(int64_t after_seq) const;

    int64_t last_seq() const;
    int64_t earliest_available_seq() const;
    size_t retained_count() const;
    size_t total_ingested() const;
    const std::filesystem::path& path() const { return journal_path_; }

private:
    bool rewrite_compacted_locked(std::string* error = nullptr);
    bool append_line_locked(const std::string& line, std::string* error = nullptr);
    static std::string extract_dedup_key(const relay::core::EventEnvelope& env);

    std::filesystem::path journal_path_;
    size_t max_retained_;

    mutable std::mutex mutex_;
    std::deque<relay::core::EventEnvelope> events_;
    std::unordered_set<std::string> seen_event_ids_;
    std::unordered_set<std::string> seen_source_ids_;
    int64_t last_seq_ = 0;
    int64_t earliest_available_seq_ = 1;
    size_t total_ingested_ = 0;
};

} // namespace relay::bridge
