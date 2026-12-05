#include <relay/core/reducer.hpp>

#include <algorithm>
#include <filesystem>
#include <utility>

namespace relay::core {

namespace {

std::string payload_string(const nlohmann::json& payload, const char* key) {
    auto it = payload.find(key);
    if (it != payload.end() && it->is_string()) {
        return it->get<std::string>();
    }
    return {};
}

int payload_int(const nlohmann::json& payload, const char* key, int fallback) {
    auto it = payload.find(key);
    if (it != payload.end() && it->is_number_integer()) {
        return it->get<int>();
    }
    return fallback;
}

int64_t payload_int64(const nlohmann::json& payload, const char* key, int64_t fallback) {
    auto it = payload.find(key);
    if (it != payload.end() && it->is_number_integer()) {
        return it->get<int64_t>();
    }
    return fallback;
}

std::string basename_of(std::string_view rel_path) {
    std::filesystem::path p(rel_path);
    return p.filename().string();
}

std::string format_time_hms(std::string_view iso) {
    auto t_pos = iso.find('T');
    if (t_pos != std::string_view::npos && t_pos + 9 <= iso.size()) {
        return std::string(iso.substr(t_pos + 1, 8));
    }
    return std::string(iso);
}

bool is_terminal_actor_status(ActorStatus status) {
    return status == ActorStatus::Completed || status == ActorStatus::Failed;
}

} // namespace

SessionReducer::SessionReducer(std::string run_id, SessionOrigin origin)
    : run_id_(std::move(run_id)), origin_(origin) {}

void SessionReducer::set_session_metadata(std::string title,
                                          std::string project_name,
                                          std::string project_root,
                                          std::string terminal_label,
                                          std::string tty,
                                          std::string started_at,
                                          SessionOrigin origin,
                                          ProviderCapabilities capabilities) {
    if (!title.empty()) title_ = sanitize_untrusted_text(title);
    if (!project_name.empty()) project_name_ = sanitize_untrusted_text(project_name);
    if (!project_root.empty()) project_root_ = sanitize_untrusted_text(project_root);
    if (!terminal_label.empty()) terminal_label_ = sanitize_untrusted_text(terminal_label);
    if (!tty.empty()) tty_ = sanitize_untrusted_text(tty);
    if (!started_at.empty()) started_at_ = sanitize_untrusted_text(started_at);
    origin_ = origin;
    capabilities_ = std::move(capabilities);
}

bool SessionReducer::ingest(const EventEnvelope& raw_event) {
    if (raw_event.event_id.empty() || raw_event.kind.empty()) {
        return false;
    }

    EventEnvelope event = raw_event;
    event.run_id = sanitize_untrusted_text(event.run_id);
    event.event_id = sanitize_untrusted_text(event.event_id);
    event.observed_at = sanitize_untrusted_text(event.observed_at);
    event.source = sanitize_untrusted_text(event.source);
    event.kind = sanitize_untrusted_text(event.kind);
    event.actor_id = sanitize_untrusted_text(event.actor_id);

    if (run_id_.empty() && !event.run_id.empty()) {
        run_id_ = event.run_id;
    } else if (!run_id_.empty() && !event.run_id.empty() && event.run_id != run_id_) {
        return false;
    }

    if (seen_event_ids_.contains(event.event_id)) {
        return false;
    }

    // Deduplicate retries by sourceEventId or (kind + callId)
    std::string source_event_id = payload_string(event.payload, "sourceEventId");
    if (!source_event_id.empty()) {
        std::string key = "src:" + source_event_id;
        if (seen_dedup_keys_.contains(key)) {
            return false;
        }
        seen_dedup_keys_.insert(std::move(key));
    }

    std::string call_id = payload_string(event.payload, "callId");
    if (!call_id.empty()) {
        std::string key = "call:" + event.kind + ":" + call_id;
        if (seen_dedup_keys_.contains(key)) {
            return false;
        }
        seen_dedup_keys_.insert(std::move(key));
    }

    seen_event_ids_.insert(event.event_id);
    ++total_ingested_count_;

    if (event.source == "fixture") {
        origin_ = SessionOrigin::Simulated;
    } else if (event.source == "instrumented") {
        origin_ = SessionOrigin::Instrumented;
    }

    // Sequence tracking & gap detection
    if (event.kind == "gap.detected") {
        int64_t from_seq = payload_int64(event.payload, "fromSeq", 0);
        int64_t to_seq = payload_int64(event.payload, "toSeq", 0);
        if (from_seq > 0 && to_seq >= from_seq) {
            report_gap(from_seq, to_seq);
        }
        if (event.seq > last_accepted_seq_) {
            last_accepted_seq_ = event.seq;
        }
    } else if (event.seq > 0) {
        if (last_accepted_seq_ > 0 && event.seq > last_accepted_seq_ + 1) {
            report_gap(last_accepted_seq_ + 1, event.seq - 1);
        } else if (event.seq <= last_accepted_seq_) {
            reconcile_gap_for_seq(event.seq);
        }
        if (event.seq > last_accepted_seq_) {
            last_accepted_seq_ = event.seq;
        }
    }

    // Extract optional file reference
    if (auto ref = extract_file_reference(event)) {
        file_refs_by_event_id_[event.event_id] = *ref;
    }

    // Retain bounded event list
    events_.push_back(event);
    if (events_.size() > kMaxRetainedEvents) {
        std::string dropped_id = events_.front().event_id;
        events_.pop_front();
        file_refs_by_event_id_.erase(dropped_id);
    }

    const std::string parent_id = payload_string(event.payload, "parentActorId");

    // Apply state transitions without resurrecting completed runs
    if (event.kind == "session.started") {
        if (title_.empty()) title_ = payload_string(event.payload, "title");
        if (project_name_.empty()) project_name_ = payload_string(event.payload, "project");
        if (project_root_.empty()) project_root_ = payload_string(event.payload, "projectRoot");
        if (tty_.empty()) tty_ = payload_string(event.payload, "terminal");
        if (terminal_label_.empty()) {
            terminal_label_ = payload_string(event.payload, "terminalApp");
            if (terminal_label_.empty() && !tty_.empty()) {
                terminal_label_ = "Terminal";
            }
        }
        if (started_at_.empty()) started_at_ = event.observed_at;

        if (!is_completed_) {
            is_connected_ = true;
            if (!event.actor_id.empty()) {
                ActorState& coord = ensure_actor(event.actor_id, "Coordinator", {});
                coord.status = ActorStatus::Active;
                coord.status_label = "Coordinator";
                coord.last_event_id = event.event_id;
                coord.last_observed_at = event.observed_at;
            }
        }
    } else if (event.kind == "session.completed" ||
               event.kind == "process.exited" ||
               event.kind == "session.exited") {
        is_completed_ = true;
        std::string outcome = payload_string(event.payload, "outcome");
        int exit_status = payload_int(event.payload, "exitStatus", 0);
        bool failed = (outcome == "failed" || exit_status != 0);

        std::string target_actor = !event.actor_id.empty() ? event.actor_id : coordinator_id_;
        if (!target_actor.empty()) {
            ActorState& actor = ensure_actor(target_actor, "Coordinator", {});
            actor.status = failed ? ActorStatus::Failed : ActorStatus::Completed;
            actor.status_label = failed ? "Failed" : "Completed";
            actor.last_event_id = event.event_id;
            actor.last_observed_at = event.observed_at;
        }
    } else if (event.kind == "session.disconnected") {
        mark_disconnected(event.observed_at);
    } else if (!event.actor_id.empty()) {
        // Worker / actor events
        std::string role_hint = (event.actor_id == coordinator_id_) ? "Coordinator" : "Worker";
        ActorState& actor = ensure_actor(event.actor_id, role_hint, parent_id);

        // Late metadata on a completed run updates metadata/last_event_id without resurrecting coordinator
        const bool allow_status_transition = !is_completed_ || actor.actor_id != coordinator_id_;

        if (event.kind == "agent.requested" || event.kind == "worker.requested") {
            actor.is_requested_only = true;
            if (allow_status_transition) {
                actor.status = ActorStatus::Waiting;
                actor.status_label = "Requested worker";
            }
        } else if (event.kind == "agent.assigned") {
            actor.is_requested_only = false;
            if (allow_status_transition) {
                actor.status = ActorStatus::Active;
                actor.status_label = "Assigned";
            }
        } else if (event.kind == "agent.queued") {
            actor.is_requested_only = false;
            if (allow_status_transition) {
                actor.status = ActorStatus::Queued;
                actor.status_label = "Queued";
            }
        } else if (event.kind == "file.written" || event.kind == "file.saved") {
            actor.is_requested_only = false;
            last_written_actor_ = event.actor_id;
            last_written_event_id_ = event.event_id;
            std::string rel_path = payload_string(event.payload, "relativePath");
            if (!rel_path.empty()) {
                last_written_file_ = basename_of(rel_path);
            }
            if (allow_status_transition) {
                actor.status = ActorStatus::Active;
                actor.status_label = "File saved";
            }
        } else if (event.kind == "test.started") {
            actor.is_requested_only = false;
            last_test_name_ = payload_string(event.payload, "testName");
            if (allow_status_transition) {
                actor.status = ActorStatus::Active;
                actor.status_label = "Testing";
            }
        } else if (event.kind == "test.completed") {
            actor.is_requested_only = false;
            int failed_count = payload_int(event.payload, "failed", 0);
            int exit_status = payload_int(event.payload, "exitStatus", 0);
            last_test_name_ = payload_string(event.payload, "testName");
            last_test_event_id_ = event.event_id;
            last_test_passed_ = (failed_count == 0 && exit_status == 0);
            if (allow_status_transition) {
                actor.status = last_test_passed_ ? ActorStatus::Completed : ActorStatus::Failed;
                actor.status_label = last_test_passed_ ? "Passed" : "Failed";
            }
        } else if (event.kind == "tool.requested") {
            actor.is_requested_only = false;
            if (allow_status_transition) {
                actor.status = ActorStatus::Active;
                actor.status_label = "Running tool";
            }
        } else if (event.kind == "tool.completed") {
            actor.is_requested_only = false;
            if (allow_status_transition) {
                actor.status = ActorStatus::Active;
                actor.status_label = "Tool done";
            }
        } else if (event.kind == "tool.failed") {
            actor.is_requested_only = false;
            if (allow_status_transition) {
                actor.status = ActorStatus::Failed;
                actor.status_label = "Tool failed";
            }
        } else if (event.kind == "permission.requested") {
            actor.is_requested_only = false;
            if (allow_status_transition) {
                actor.status = ActorStatus::Waiting;
                actor.status_label = "Waiting for permission";
            }
        } else if (event.kind == "agent.update") {
            actor.is_requested_only = false;
            if (allow_status_transition) {
                actor.status = ActorStatus::Active;
                actor.status_label = "Agent update";
            }
        } else {
            // Unknown event kind: retain safely without crashing
            if (actor.status_label.empty()) {
                actor.status = ActorStatus::Unknown;
                actor.status_label = "Unknown";
            }
        }

        actor.last_event_id = event.event_id;
        actor.last_observed_at = event.observed_at;
    }

    selected_event_id_ = event.event_id;
    if (!event.actor_id.empty()) {
        selected_actor_id_ = event.actor_id;
    }
    auto ref_it = file_refs_by_event_id_.find(event.event_id);
    selected_file_reference_ = (ref_it != file_refs_by_event_id_.end())
        ? std::optional<FileReference>(ref_it->second)
        : std::nullopt;

    update_summary(event);
    return true;
}

ActorState& SessionReducer::ensure_actor(const std::string& actor_id,
                                         const std::string& role_hint,
                                         const std::string& parent_actor_id) {
    auto it = actors_by_id_.find(actor_id);
    if (it != actors_by_id_.end()) {
        if (!parent_actor_id.empty() && it->second.parent_actor_id.empty()) {
            it->second.parent_actor_id = parent_actor_id;
        }
        return it->second;
    }

    ActorState state;
    state.actor_id = actor_id;
    // Only set parent_actor_id on explicit verified parent field
    state.parent_actor_id = parent_actor_id;

    if (parent_actor_id.empty() && (role_hint == "Coordinator" || coordinator_id_.empty())) {
        coordinator_id_ = actor_id;
        state.role = "Coordinator";
        state.lane_index = 0;
    } else {
        state.role = role_hint.empty() ? "Worker" : role_hint;
        state.lane_index = next_worker_lane_++;
    }

    auto [inserted_it, _] = actors_by_id_.emplace(actor_id, std::move(state));
    return inserted_it->second;
}

void SessionReducer::mark_disconnected(std::string_view observed_at) {
    is_connected_ = false;
    std::string ts = sanitize_untrusted_text(observed_at);
    for (auto& [id, actor] : actors_by_id_) {
        if (!is_terminal_actor_status(actor.status)) {
            actor.status = ActorStatus::Disconnected;
            actor.status_label = "Disconnected";
        }
    }
    if (!ts.empty()) {
        summary_text_ = "Session disconnected. Last event at " + format_time_hms(ts) + ".";
    } else {
        summary_text_ = "Session disconnected.";
    }
}

void SessionReducer::mark_connected() {
    if (!is_completed_) {
        is_connected_ = true;
    }
}

void SessionReducer::mark_unknown_if_stale() {
    for (auto& [id, actor] : actors_by_id_) {
        if (actor.status == ActorStatus::Active ||
            actor.status == ActorStatus::Queued ||
            actor.status == ActorStatus::Waiting) {
            actor.status = ActorStatus::Unknown;
            actor.status_label = "Unknown";
        }
    }
}

void SessionReducer::report_gap(int64_t from_seq, int64_t to_seq) {
    if (from_seq <= 0 || to_seq < from_seq) {
        return;
    }
    for (const auto& existing : gaps_) {
        if (existing.from_seq == from_seq && existing.to_seq == to_seq) {
            return;
        }
    }
    gaps_.push_back(SequenceGap{from_seq, to_seq});
}

void SessionReducer::reconcile_gap_for_seq(int64_t seq) {
    std::vector<SequenceGap> updated;
    updated.reserve(gaps_.size());
    for (const auto& g : gaps_) {
        if (seq < g.from_seq || seq > g.to_seq) {
            updated.push_back(g);
            continue;
        }
        if (g.from_seq < seq) {
            updated.push_back(SequenceGap{g.from_seq, seq - 1});
        }
        if (seq < g.to_seq) {
            updated.push_back(SequenceGap{seq + 1, g.to_seq});
        }
    }
    gaps_ = std::move(updated);
}

void SessionReducer::select_actor(std::string_view actor_id) {
    std::string target(actor_id);
    if (!actors_by_id_.contains(target)) {
        return;
    }
    selected_actor_id_ = target;

    // Select most recent event for this actor
    for (auto it = events_.rbegin(); it != events_.rend(); ++it) {
        if (it->actor_id == target) {
            selected_event_id_ = it->event_id;
            auto ref_it = file_refs_by_event_id_.find(it->event_id);
            selected_file_reference_ = (ref_it != file_refs_by_event_id_.end())
                ? std::optional<FileReference>(ref_it->second)
                : std::nullopt;
            return;
        }
    }
}

void SessionReducer::select_event(std::string_view event_id) {
    std::string target(event_id);
    for (const auto& ev : events_) {
        if (ev.event_id == target) {
            selected_event_id_ = target;
            if (!ev.actor_id.empty()) {
                selected_actor_id_ = ev.actor_id;
            }
            auto ref_it = file_refs_by_event_id_.find(target);
            selected_file_reference_ = (ref_it != file_refs_by_event_id_.end())
                ? std::optional<FileReference>(ref_it->second)
                : std::nullopt;
            return;
        }
    }
}

void SessionReducer::clear_history() {
    events_.clear();
    gaps_.clear();
    file_refs_by_event_id_.clear();
    selected_event_id_.clear();
    selected_file_reference_.reset();
    summary_evidence_ids_.clear();
}

std::optional<FileReference> SessionReducer::extract_file_reference(const EventEnvelope& event) const {
    std::string rel = payload_string(event.payload, "relativePath");
    if (rel.empty()) {
        return std::nullopt;
    }
    // Reject obvious unsafe paths even before project_root resolution
    if (rel.front() == '/' || rel.find("..") != std::string::npos) {
        return std::nullopt;
    }
    FileReference ref;
    ref.run_id = run_id_;
    ref.relative_path = rel;
    int line = payload_int(event.payload, "line", 0);
    if (line > 0) {
        ref.line = line;
    }
    ref.captured_at = event.observed_at;
    return ref;
}

void SessionReducer::update_summary(const EventEnvelope& latest_event) {
    summary_evidence_ids_.clear();
    const std::string& kind = latest_event.kind;
    const std::string actor = latest_event.actor_id.empty() ? "Session" : latest_event.actor_id;

    if (kind == "session.started") {
        summary_text_ = actor + " started " + (title_.empty() ? "the session" : title_) + ".";
        summary_evidence_ids_.push_back(latest_event.event_id);
        return;
    }

    if (kind == "agent.assigned" || kind == "agent.queued") {
        summary_text_ = actor + (kind == "agent.queued" ? " is queued." : " was assigned.");
        summary_evidence_ids_.push_back(latest_event.event_id);
        return;
    }

    if (kind == "agent.requested" || kind == "worker.requested") {
        summary_text_ = "Requested worker " + actor + ".";
        summary_evidence_ids_.push_back(latest_event.event_id);
        return;
    }

    if (kind == "file.written" || kind == "file.saved") {
        std::string file = last_written_file_.empty() ? "a file" : last_written_file_;
        std::string change = payload_string(latest_event.payload, "changeLabel");
        if (change == "Timestamp sort" && actors_by_id_.contains("Verifier") &&
            actors_by_id_.at("Verifier").status == ActorStatus::Queued) {
            summary_text_ = actor + " saved the timestamp sort. Verifier is queued to check the ordering test.";
            summary_evidence_ids_.push_back(latest_event.event_id);
            if (!actors_by_id_.at("Verifier").last_event_id.empty()) {
                summary_evidence_ids_.push_back(actors_by_id_.at("Verifier").last_event_id);
            }
        } else {
            summary_text_ = actor + " saved " + file + ".";
            summary_evidence_ids_.push_back(latest_event.event_id);
        }
        return;
    }

    if (kind == "test.started") {
        if (last_test_name_ == "orderedByTimestamp" && !last_written_actor_.empty()) {
            summary_text_ = actor + " started the ordering test against " + last_written_actor_ +
                            "’s timestamp sort.";
            summary_evidence_ids_.push_back(latest_event.event_id);
            if (!last_written_event_id_.empty()) {
                summary_evidence_ids_.push_back(last_written_event_id_);
            }
        } else {
            std::string test_label = last_test_name_.empty() ? "tests" : last_test_name_;
            summary_text_ = actor + " started " + test_label + ".";
            summary_evidence_ids_.push_back(latest_event.event_id);
        }
        return;
    }

    if (kind == "test.completed") {
        if (last_test_name_ == "orderedByTimestamp" && last_test_passed_ && !last_written_file_.empty()) {
            summary_text_ = "The ordering test passed. " +
                            (last_written_actor_.empty() ? std::string("The") : last_written_actor_ + "’s") +
                            " change is in " + last_written_file_ + ".";
            summary_evidence_ids_.push_back(latest_event.event_id);
            if (!last_written_event_id_.empty()) {
                summary_evidence_ids_.push_back(last_written_event_id_);
            }
        } else {
            std::string test_label = last_test_name_.empty() ? "The test" : last_test_name_;
            summary_text_ = test_label + (last_test_passed_ ? " passed." : " failed.");
            summary_evidence_ids_.push_back(latest_event.event_id);
        }
        return;
    }

    if (kind == "session.completed" || kind == "process.exited" || kind == "session.exited") {
        if (last_written_file_ == "Timeline.swift" && last_test_passed_) {
            summary_text_ = actor + " closed the session. Timeline.swift changed and the ordering test passed.";
            summary_evidence_ids_.push_back(latest_event.event_id);
            if (!last_written_event_id_.empty()) summary_evidence_ids_.push_back(last_written_event_id_);
            if (!last_test_event_id_.empty()) summary_evidence_ids_.push_back(last_test_event_id_);
        } else {
            summary_text_ = actor + " closed the session.";
            summary_evidence_ids_.push_back(latest_event.event_id);
        }
        return;
    }

    if (kind == "tool.requested") {
        std::string tool = payload_string(latest_event.payload, "toolName");
        summary_text_ = actor + " requested " + (tool.empty() ? "a tool" : tool) + ".";
        summary_evidence_ids_.push_back(latest_event.event_id);
        return;
    }

    if (kind == "tool.completed") {
        std::string tool = payload_string(latest_event.payload, "toolName");
        summary_text_ = actor + " completed " + (tool.empty() ? "a tool" : tool) + ".";
        summary_evidence_ids_.push_back(latest_event.event_id);
        return;
    }

    if (kind == "tool.failed") {
        std::string tool = payload_string(latest_event.payload, "toolName");
        summary_text_ = actor + " failed " + (tool.empty() ? "a tool" : tool) + ".";
        summary_evidence_ids_.push_back(latest_event.event_id);
        return;
    }

    if (kind == "permission.requested") {
        summary_text_ = actor + " is waiting for permission.";
        summary_evidence_ids_.push_back(latest_event.event_id);
        return;
    }

    if (kind == "agent.update") {
        std::string msg = payload_string(latest_event.payload, "message");
        std::string src = latest_event.source.empty() ? "provider" : latest_event.source;
        summary_text_ = "Agent update (" + src + ")" + (msg.empty() ? "." : ": " + msg);
        summary_evidence_ids_.push_back(latest_event.event_id);
        return;
    }

    if (kind == "gap.detected") {
        if (!gaps_.empty()) {
            const auto& g = gaps_.back();
            summary_text_ = "Sequence gap detected (" + std::to_string(g.from_seq) +
                            "–" + std::to_string(g.to_seq) + ").";
        } else {
            summary_text_ = "Sequence gap detected.";
        }
        summary_evidence_ids_.push_back(latest_event.event_id);
        return;
    }

    if (kind == "session.disconnected") {
        summary_evidence_ids_.push_back(latest_event.event_id);
        return;
    }

    summary_text_ = actor + " recorded " + kind + ".";
    summary_evidence_ids_.push_back(latest_event.event_id);
}

SessionSnapshot SessionReducer::snapshot() const {
    SessionSnapshot snap;
    snap.run_id = run_id_;
    snap.title = title_;
    snap.project_name = project_name_;
    snap.project_root = project_root_;
    snap.terminal_label = terminal_label_;
    snap.tty = tty_;
    snap.started_at = started_at_;
    snap.origin = origin_;
    snap.capabilities = capabilities_;
    snap.is_connected = is_connected_;
    snap.is_completed = is_completed_;
    snap.last_accepted_seq = last_accepted_seq_;
    snap.total_ingested_count = total_ingested_count_;

    snap.actors.reserve(actors_by_id_.size());
    for (const auto& [_, actor] : actors_by_id_) {
        snap.actors.push_back(actor);
    }
    std::sort(snap.actors.begin(), snap.actors.end(),
              [this](const ActorState& a, const ActorState& b) {
                  const bool a_coord = (a.actor_id == coordinator_id_);
                  const bool b_coord = (b.actor_id == coordinator_id_);
                  if (a_coord != b_coord) return a_coord > b_coord;
                  if (a.lane_index != b.lane_index) return a.lane_index < b.lane_index;
                  return a.actor_id < b.actor_id;
              });

    snap.events.assign(events_.begin(), events_.end());
    snap.gaps = gaps_;
    snap.summary_text = summary_text_;
    snap.summary_evidence_ids = summary_evidence_ids_;
    snap.selected_event_id = selected_event_id_;
    snap.selected_actor_id = selected_actor_id_;
    snap.selected_file_reference = selected_file_reference_;
    return snap;
}

} // namespace relay::core
