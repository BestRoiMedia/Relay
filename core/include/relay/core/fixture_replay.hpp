#pragma once

#include <relay/core/reducer.hpp>
#include <relay/core/types.hpp>

#include <filesystem>
#include <string>
#include <vector>

namespace relay::core {

class FixtureReplay {
public:
    static constexpr size_t kCheckpointIndex = 3; // After e04

    FixtureReplay() = default;

    bool load_from_file(const std::filesystem::path& ndjson_path);
    bool load_from_ndjson_text(std::string_view ndjson_text);

    void reset_to_empty();
    void reset_to_checkpoint();
    void step_next();

    void select_actor(std::string_view actor_id);
    void select_event(std::string_view event_id);
    void clear_history();

    size_t event_count() const { return fixture_events_.size(); }
    size_t current_index() const { return current_index_; }
    bool is_at_empty() const { return at_empty_; }

    SessionSnapshot current_snapshot() const;

private:
    void apply_up_to(size_t target_index);

    std::vector<EventEnvelope> fixture_events_;
    SessionReducer reducer_{"tidepool-01", SessionOrigin::Simulated};
    size_t current_index_ = 0;
    bool at_empty_ = true;
};

} // namespace relay::core
