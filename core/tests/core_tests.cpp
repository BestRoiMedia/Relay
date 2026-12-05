#include <relay/core/fixture_replay.hpp>
#include <relay/core/reducer.hpp>
#include <relay/core/types.hpp>

#undef NDEBUG
#include <cassert>
#include <filesystem>
#include <fstream>
#include <iostream>
#include <string>
#include <unistd.h>

using namespace relay::core;

namespace {

void test_sanitization() {
    std::string dirty = "\x1b[31mRed\x1b[0m \x1b]0;EvilTitle\x07Text\x01\x02\x7f\t\nOK";
    std::string clean = sanitize_untrusted_text(dirty);
    assert(clean == "Red Text\t\nOK");

    // ST-terminated OSC sequence
    std::string osc_st = "Before\x1b]8;;http://bad\x1b\\After";
    assert(sanitize_untrusted_text(osc_st) == "BeforeAfter");
}

void test_safe_project_path() {
    namespace fs = std::filesystem;
    fs::path temp_root = fs::temp_directory_path() / ("relay_path_test_" + std::to_string(getpid()));
    fs::path outside_dir = fs::temp_directory_path() / ("relay_outside_test_" + std::to_string(getpid()));
    fs::remove_all(temp_root);
    fs::remove_all(outside_dir);
    fs::create_directories(temp_root / "Sources");
    fs::create_directories(outside_dir);

    {
        std::ofstream f(temp_root / "Sources" / "Timeline.swift");
        f << "// swift\n";
    }
    {
        std::ofstream f(outside_dir / "secret.txt");
        f << "secret\n";
    }

    // Valid relative path
    auto ok = resolve_safe_project_path(temp_root, "Sources/Timeline.swift");
    assert(ok.has_value());
    assert(ok->filename() == "Timeline.swift");

    // Reject absolute, .., control chars, backslash
    assert(!resolve_safe_project_path(temp_root, "/etc/passwd").has_value());
    assert(!resolve_safe_project_path(temp_root, "../secret.txt").has_value());
    assert(!resolve_safe_project_path(temp_root, "Sources/../../secret.txt").has_value());
    assert(!resolve_safe_project_path(temp_root, "Sources\\Timeline.swift").has_value());
    assert(!resolve_safe_project_path(temp_root, std::string_view("Sources/\x01" "bad", 12)).has_value());

    // Symlink escape (existing target outside root)
    fs::create_symlink(outside_dir / "secret.txt", temp_root / "Sources" / "escape_link.txt");
    assert(!resolve_safe_project_path(temp_root, "Sources/escape_link.txt").has_value());

    // Dangling symlink escape outside root
    fs::create_symlink(outside_dir / "nonexistent.txt", temp_root / "Sources" / "dangling_escape.txt");
    assert(!resolve_safe_project_path(temp_root, "Sources/dangling_escape.txt").has_value());

    fs::remove_all(temp_root);
    fs::remove_all(outside_dir);
}

void test_ndjson_resilience() {
    assert(!parse_ndjson_line("").has_value());
    assert(!parse_ndjson_line("   \r\n").has_value());
    assert(!parse_ndjson_line("{truncated").has_value());
    assert(!parse_ndjson_line("[1,2,3]").has_value());
    assert(!parse_ndjson_line(R"({"v":1,"runId":123,"eventId":"e1","kind":"test"})").has_value());

    // Oversized > 64 KiB rejected
    std::string huge(kMaxMessageBytes + 10, 'a');
    assert(!parse_ndjson_line(huge).has_value());

    // Unknown fields retained safely + ANSI stripped
    auto parsed = parse_ndjson_line(
        R"({"v":1,"runId":"r1","eventId":"e1","seq":1,"observedAt":"2026-12-05T09:41:00Z","source":"hook","kind":"custom.unknown","actorId":"\u001b[31mWorker\u001b[0m","payload":{"extraField":42,"nested":"\u001b]0;x\u0007hi"}})");
    assert(parsed.has_value());
    assert(parsed->actor_id == "Worker");
    assert(parsed->payload["extraField"] == 42);
    assert(parsed->payload["nested"] == "hi");
}

void test_tidepool_replay_and_checkpoint() {
    FixtureReplay replay;
    assert(replay.load_from_file(RELAY_TIDEPOOL_FIXTURE_PATH));
    assert(replay.event_count() == 7);

    // Default loads at checkpoint e04 (index 3, replay_index 4 of 7)
    SessionSnapshot snap = replay.current_snapshot();
    assert(snap.origin == SessionOrigin::Simulated);
    assert(snap.replay_index == 4);
    assert(snap.replay_total == 7);
    assert(snap.selected_event_id == "e04");
    assert(snap.selected_actor_id == "Builder");
    assert(snap.selected_file_reference.has_value());
    assert(snap.selected_file_reference->relative_path == "Sources/Timeline.swift");
    assert(snap.selected_file_reference->line == 12);
    assert(snap.summary_text == "Builder saved the timestamp sort. Verifier is queued to check the ordering test.");
    assert(!snap.is_completed);

    // Step e05 -> e06 -> e07 -> wrap to e04
    replay.step_next();
    snap = replay.current_snapshot();
    assert(snap.replay_index == 5);
    assert(snap.selected_event_id == "e05");
    assert(snap.summary_text == "Verifier started the ordering test against Builder’s timestamp sort.");

    replay.step_next();
    snap = replay.current_snapshot();
    assert(snap.replay_index == 6);
    assert(snap.selected_event_id == "e06");
    assert(snap.summary_text == "The ordering test passed. Builder’s change is in Timeline.swift.");
    assert(!snap.is_completed);

    replay.step_next();
    snap = replay.current_snapshot();
    assert(snap.replay_index == 7);
    assert(snap.selected_event_id == "e07");
    assert(snap.is_completed);
    assert(snap.summary_text == "Gemini closed the session. Timeline.swift changed and the ordering test passed.");

    // Wrap back to checkpoint e04
    replay.step_next();
    snap = replay.current_snapshot();
    assert(snap.replay_index == 4);
    assert(!snap.is_completed);

    // Full 7-record replay from empty state
    replay.reset_to_empty();
    snap = replay.current_snapshot();
    assert(snap.replay_index == 0);
    assert(snap.events.empty());
    for (int i = 0; i < 7; ++i) {
        replay.step_next();
    }
    snap = replay.current_snapshot();
    assert(snap.replay_index == 7);
    assert(snap.events.size() == 7);
    assert(snap.is_completed);
    assert(snap.actors.size() == 3);
    assert(snap.actors[0].actor_id == "Gemini");
    assert(snap.actors[1].actor_id == "Builder");
    assert(snap.actors[2].actor_id == "Verifier");
}

void test_idempotency_ooo_gaps_and_late_metadata() {
    SessionReducer reducer("run-1", SessionOrigin::Live);

    EventEnvelope e1{1, "run-1", "e1", 1, "2026-12-05T10:00:00Z", "hook", "session.started", "Coord", {{"title", "Test"}}};
    EventEnvelope e3{1, "run-1", "e3", 3, "2026-12-05T10:00:02Z", "hook", "tool.requested", "WorkerA", {{"parentActorId", "Coord"}, {"toolName", "read_file"}, {"callId", "c1"}}};
    EventEnvelope e2{1, "run-1", "e2", 2, "2026-12-05T10:00:01Z", "hook", "agent.assigned", "WorkerA", {{"parentActorId", "Coord"}}};

    assert(reducer.ingest(e1));
    assert(!reducer.ingest(e1)); // Duplicate eventId ignored

    // seq 3 before seq 2 creates gap (2, 2)
    assert(reducer.ingest(e3));
    assert(reducer.snapshot().gaps.size() == 1);
    assert(reducer.snapshot().gaps[0] == (SequenceGap{2, 2}));

    // Duplicate callId for same kind ignored
    EventEnvelope e3_dup = e3;
    e3_dup.event_id = "e3-retry";
    assert(!reducer.ingest(e3_dup));

    // Out-of-order seq 2 reconciles gap (2, 2)
    assert(reducer.ingest(e2));
    assert(reducer.snapshot().gaps.empty());

    // Explicit gap.detected
    EventEnvelope gap_ev{1, "run-1", "g1", 10, "2026-12-05T10:00:05Z", "bridge", "gap.detected", "", {{"fromSeq", 4}, {"toSeq", 9}}};
    assert(reducer.ingest(gap_ev));
    assert(reducer.snapshot().gaps.size() == 1);
    assert(reducer.snapshot().gaps[0] == (SequenceGap{4, 9}));

    // Requested-only worker never fabricates child activity
    EventEnvelope req{1, "run-1", "e11", 11, "2026-12-05T10:00:06Z", "hook", "agent.requested", "HelperB", {{"parentActorId", "Coord"}}};
    assert(reducer.ingest(req));
    bool found_req = false;
    for (const auto& a : reducer.snapshot().actors) {
        if (a.actor_id == "HelperB") {
            found_req = true;
            assert(a.is_requested_only);
            assert(a.status_label == "Requested worker");
        }
    }
    assert(found_req);

    // Unknown event kind
    EventEnvelope unk{1, "run-1", "e12", 12, "2026-12-05T10:00:07Z", "hook", "provider.mystery", "WorkerA", {{"foo", "bar"}}};
    assert(reducer.ingest(unk));

    // Complete session, then send late metadata: must NOT resurrect
    EventEnvelope done{1, "run-1", "e13", 13, "2026-12-05T10:00:08Z", "hook", "session.completed", "Coord", {{"outcome", "completed"}}};
    assert(reducer.ingest(done));
    assert(reducer.snapshot().is_completed);

    EventEnvelope late{1, "run-1", "e14", 14, "2026-12-05T10:00:09Z", "hook", "agent.update", "Coord", {{"message", "late note"}}};
    assert(reducer.ingest(late));
    auto snap = reducer.snapshot();
    assert(snap.is_completed);
    assert(snap.actors[0].status == ActorStatus::Completed);
}

void test_disconnect_unknown_and_event_cap() {
    SessionReducer reducer("run-cap", SessionOrigin::Live);
    EventEnvelope start{1, "run-cap", "e0", 1, "2026-12-05T10:00:00Z", "hook", "session.started", "Coord", {}};
    assert(reducer.ingest(start));

    reducer.mark_unknown_if_stale();
    assert(reducer.snapshot().actors[0].status == ActorStatus::Unknown);

    reducer.mark_disconnected("2026-12-05T10:01:00Z");
    assert(!reducer.snapshot().is_connected);
    assert(reducer.snapshot().actors[0].status == ActorStatus::Disconnected);

    for (int i = 2; i <= 2505; ++i) {
        EventEnvelope ev{1, "run-cap", "ev-" + std::to_string(i), i, "2026-12-05T10:02:00Z", "hook", "agent.update", "Coord", {{"message", "tick"}}};
        assert(reducer.ingest(ev));
    }

    auto snap = reducer.snapshot();
    assert(snap.events.size() == kMaxRetainedEvents);
    assert(snap.total_ingested_count == 2505);
    assert(snap.last_accepted_seq == 2505);

    reducer.clear_history();
    snap = reducer.snapshot();
    assert(snap.events.empty());
    assert(snap.last_accepted_seq == 2505);
}

} // namespace

int main() {
    test_sanitization();
    test_safe_project_path();
    test_ndjson_resilience();
    test_tidepool_replay_and_checkpoint();
    test_idempotency_ooo_gaps_and_late_metadata();
    test_disconnect_unknown_and_event_cap();
    std::cout << "All relay_core_tests passed!\n";
    return 0;
}
