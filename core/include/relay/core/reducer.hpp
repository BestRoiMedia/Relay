#pragma once

#include <relay/core/types.hpp>

#include <cstdint>
#include <deque>
#include <optional>
#include <string>
#include <string_view>
#include <unordered_map>
#include <unordered_set>
#include <vector>

namespace relay::core {

class SessionReducer {
public:
    explicit SessionReducer(std::string run_id = {},
                            SessionOrigin origin = SessionOrigin::Live);

    // Returns true if the event was accepted, false if deduplicated or invalid.
    bool ingest(const EventEnvelope& event);

    void set_session_metadata(std::string title,
                              std::string project_name,
                              std::string project_root,
                              std::string terminal_label,
                              std::string tty,
                              std::string started_at,
                              SessionOrigin origin,
                              ProviderCapabilities capabilities);

    void mark_disconnected(std::string_view observed_at);
    void mark_connected();
    void mark_unknown_if_stale();
    void report_gap(int64_t from_seq, int64_t to_seq);

    void select_actor(std::string_view actor_id);
    void select_event(std::string_view event_id);
    void clear_history();

    SessionSnapshot snapshot() const;

private:
    ActorState& ensure_actor(const std::string& actor_id,
                             const std::string& role_hint,
                             const std::string& parent_actor_id);
    void reconcile_gap_for_seq(int64_t seq);
    void update_summary(const EventEnvelope& latest_event);
    std::optional<FileReference> extract_file_reference(const EventEnvelope& event) const;

    std::string run_id_;
    std::string title_;
    std::string project_name_;
    std::string project_root_;
    std::string terminal_label_;
    std::string tty_;
    std::string started_at_;
    SessionOrigin origin_ = SessionOrigin::Live;
    ProviderCapabilities capabilities_;

    bool is_connected_ = true;
    bool is_completed_ = false;
    int64_t last_accepted_seq_ = 0;
    size_t total_ingested_count_ = 0;

    std::unordered_set<std::string> seen_event_ids_;
    std::unordered_set<std::string> seen_dedup_keys_;

    std::unordered_map<std::string, ActorState> actors_by_id_;
    int next_worker_lane_ = 1;
    std::string coordinator_id_;

    std::deque<EventEnvelope> events_;
    std::vector<SequenceGap> gaps_;
    std::unordered_map<std::string, FileReference> file_refs_by_event_id_;

    std::string summary_text_;
    std::vector<std::string> summary_evidence_ids_;
    std::string selected_event_id_;
    std::string selected_actor_id_;
    std::optional<FileReference> selected_file_reference_;

    // Track last written file & test for deterministic summaries
    std::string last_written_file_;
    std::string last_written_event_id_;
    std::string last_written_actor_;
    std::string last_test_name_;
    std::string last_test_event_id_;
    bool last_test_passed_ = false;
};

} // namespace relay::core
