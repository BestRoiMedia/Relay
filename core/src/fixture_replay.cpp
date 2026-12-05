#include <relay/core/fixture_replay.hpp>

#include <algorithm>
#include <fstream>
#include <sstream>

namespace relay::core {

bool FixtureReplay::load_from_file(const std::filesystem::path& ndjson_path) {
    std::ifstream in(ndjson_path);
    if (!in.is_open()) {
        return false;
    }
    std::ostringstream ss;
    ss << in.rdbuf();
    return load_from_ndjson_text(ss.str());
}

bool FixtureReplay::load_from_ndjson_text(std::string_view ndjson_text) {
    std::vector<EventEnvelope> parsed;
    size_t start = 0;
    while (start < ndjson_text.size()) {
        size_t nl = ndjson_text.find('\n', start);
        std::string_view line = (nl == std::string_view::npos)
            ? ndjson_text.substr(start)
            : ndjson_text.substr(start, nl - start);
        if (auto ev = parse_ndjson_line(line)) {
            parsed.push_back(std::move(*ev));
        }
        if (nl == std::string_view::npos) {
            break;
        }
        start = nl + 1;
    }

    if (parsed.empty()) {
        return false;
    }

    fixture_events_ = std::move(parsed);
    reset_to_checkpoint();
    return true;
}

void FixtureReplay::reset_to_empty() {
    std::string run_id = fixture_events_.empty() ? "tidepool-01" : fixture_events_.front().run_id;
    reducer_ = SessionReducer(run_id, SessionOrigin::Simulated);
    current_index_ = 0;
    at_empty_ = true;
}

void FixtureReplay::reset_to_checkpoint() {
    if (fixture_events_.empty()) {
        reset_to_empty();
        return;
    }
    const size_t target = std::min(kCheckpointIndex, fixture_events_.size() - 1);
    apply_up_to(target);
}

void FixtureReplay::step_next() {
    if (fixture_events_.empty()) {
        return;
    }
    if (at_empty_) {
        apply_up_to(0);
        return;
    }
    if (current_index_ + 1 < fixture_events_.size()) {
        ++current_index_;
        reducer_.ingest(fixture_events_[current_index_]);
    } else {
        // Wrap back to e04 checkpoint (matching Relay.html)
        reset_to_checkpoint();
    }
}

void FixtureReplay::apply_up_to(size_t target_index) {
    std::string run_id = fixture_events_.empty() ? "tidepool-01" : fixture_events_.front().run_id;
    reducer_ = SessionReducer(run_id, SessionOrigin::Simulated);
    at_empty_ = false;
    current_index_ = std::min(target_index, fixture_events_.size() - 1);
    for (size_t i = 0; i <= current_index_; ++i) {
        reducer_.ingest(fixture_events_[i]);
    }
}

void FixtureReplay::select_actor(std::string_view actor_id) {
    reducer_.select_actor(actor_id);
}

void FixtureReplay::select_event(std::string_view event_id) {
    reducer_.select_event(event_id);
}

void FixtureReplay::clear_history() {
    reducer_.clear_history();
}

SessionSnapshot FixtureReplay::current_snapshot() const {
    SessionSnapshot snap = reducer_.snapshot();
    snap.origin = SessionOrigin::Simulated;
    snap.replay_total = fixture_events_.size();
    snap.replay_index = at_empty_ ? 0 : (fixture_events_.empty() ? 0 : current_index_ + 1);
    return snap;
}

} // namespace relay::core
