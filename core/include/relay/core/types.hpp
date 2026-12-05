#pragma once

#include <cstdint>
#include <filesystem>
#include <optional>
#include <string>
#include <string_view>
#include <vector>
#include <nlohmann/json.hpp>

namespace relay::core {

inline constexpr size_t kMaxRetainedEvents = 2000;
inline constexpr size_t kMaxMessageBytes = 65536;

enum class ViewMode {
    Editor,
    Workspace,
    Observatory
};

enum class SessionOrigin {
    Simulated,
    Live,
    Instrumented
};

enum class ActorStatus {
    Idle,
    Active,
    Queued,
    Waiting,
    Completed,
    Failed,
    Disconnected,
    Unknown
};

struct ProviderCapabilities {
    bool source_references = false;
    bool test_counts = false;
    bool worker_identity = false;
    bool parentage = false;
    bool terminal_activation = false;
    bool terminal_tab_addressing = false;
    std::string provider_name;
    std::string provider_version;

    bool operator==(const ProviderCapabilities&) const = default;
};

struct EventEnvelope {
    int v = 1;
    std::string run_id;
    std::string event_id;
    int64_t seq = 0;
    std::string observed_at;
    std::string source;
    std::string kind;
    std::string actor_id;
    nlohmann::json payload = nlohmann::json::object();

    bool operator==(const EventEnvelope&) const = default;
};

struct FileReference {
    std::string run_id;
    std::string relative_path;
    std::optional<int> line;
    std::string captured_at;

    bool operator==(const FileReference&) const = default;
};

struct SequenceGap {
    int64_t from_seq = 0;
    int64_t to_seq = 0;

    bool operator==(const SequenceGap&) const = default;
};

struct ActorState {
    std::string actor_id;
    std::string parent_actor_id;
    std::string role;
    ActorStatus status = ActorStatus::Idle;
    std::string status_label;
    std::string last_event_id;
    std::string last_observed_at;
    bool is_requested_only = false;
    int lane_index = 0;

    bool operator==(const ActorState&) const = default;
};

struct SessionSnapshot {
    std::string run_id;
    std::string title;
    std::string project_name;
    std::string project_root;
    std::string terminal_label;
    std::string tty;
    std::string started_at;
    SessionOrigin origin = SessionOrigin::Simulated;
    ProviderCapabilities capabilities;
    bool is_connected = true;
    bool is_completed = false;
    int64_t last_accepted_seq = 0;
    size_t total_ingested_count = 0;
    std::vector<ActorState> actors;
    std::vector<EventEnvelope> events;
    std::vector<SequenceGap> gaps;
    std::string summary_text;
    std::vector<std::string> summary_evidence_ids;
    std::string selected_event_id;
    std::string selected_actor_id;
    std::optional<FileReference> selected_file_reference;
    size_t replay_index = 0;
    size_t replay_total = 0;
};

// JSON serialization helpers
void to_json(nlohmann::json& j, const ProviderCapabilities& c);
void from_json(const nlohmann::json& j, ProviderCapabilities& c);
void to_json(nlohmann::json& j, const EventEnvelope& e);
void from_json(const nlohmann::json& j, EventEnvelope& e);

std::string view_mode_to_string(ViewMode mode);
std::string session_origin_to_string(SessionOrigin origin);
std::string actor_status_to_string(ActorStatus status);
std::string sanitize_untrusted_text(std::string_view input);
std::optional<std::filesystem::path> resolve_safe_project_path(
    const std::filesystem::path& project_root,
    std::string_view relative_path);
std::optional<EventEnvelope> parse_ndjson_line(std::string_view line);

} // namespace relay::core
