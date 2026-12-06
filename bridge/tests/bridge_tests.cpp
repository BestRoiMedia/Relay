#undef NDEBUG
#include <cassert>
#include <chrono>
#include <condition_variable>
#include <cstdlib>
#include <cstring>
#include <filesystem>
#include <fstream>
#include <iostream>
#include <mutex>
#include <poll.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/un.h>
#include <thread>
#include <unistd.h>
#include <vector>

#include <relay/bridge/bridge_client.hpp>
#include <relay/bridge/journal.hpp>
#include <relay/bridge/registration.hpp>
#include <relay/bridge/socket_client.hpp>
#include <relay/bridge/socket_server.hpp>
#include <relay/bridge/workspace_observer.hpp>

using namespace relay::bridge;
using namespace relay::core;

namespace {

struct TempDir {
    std::filesystem::path path;
    explicit TempDir(const std::string& name) {
        path = std::filesystem::temp_directory_path() / ("relay_bridge_test_" + name + "_" + std::to_string(::getpid()));
        std::filesystem::remove_all(path);
        std::filesystem::create_directories(path);
    }
    ~TempDir() {
        std::error_code ec;
        std::filesystem::remove_all(path, ec);
    }
};

std::string raw_socket_exchange(const std::string& socket_path, const std::string& payload) {
    int fd = ::socket(AF_UNIX, SOCK_STREAM, 0);
    assert(fd >= 0);
    sockaddr_un addr{};
    addr.sun_family = AF_UNIX;
    std::memcpy(addr.sun_path, socket_path.c_str(), socket_path.size() + 1);
    int rc = ::connect(fd, reinterpret_cast<sockaddr*>(&addr), sizeof(addr));
    if (rc != 0) {
        std::cerr << "connect(" << socket_path << ") failed: " << std::strerror(errno) << "\n";
    }
    assert(rc == 0);

    size_t sent = 0;
    while (sent < payload.size()) {
        ssize_t n = ::write(fd, payload.data() + sent, payload.size() - sent);
        assert(n > 0);
        sent += static_cast<size_t>(n);
    }

    std::string out;
    char buf[1024];
    pollfd pfd{fd, POLLIN, 0};
    if (::poll(&pfd, 1, 500) > 0) {
        ssize_t n = ::read(fd, buf, sizeof(buf));
        if (n > 0) out.append(buf, static_cast<size_t>(n));
    }
    ::close(fd);
    return out;
}

void test_registration_and_stale_cleanup() {
    TempDir tmp("reg");
    auto runs = tmp.path / "runs";
    assert(ensure_runs_directory(runs));

    struct stat st{};
    assert(::stat(runs.c_str(), &st) == 0);
    assert((st.st_mode & 0777) == 0700);

    RunRegistration reg;
    reg.run_id = generate_uuid_v4();
    reg.nonce = generate_nonce_hex();
    assert(reg.nonce.size() == 32);
    reg.helper_pid = 999999; // dead PID
    reg.target_pid = 999999;
    reg.project_root = "/tmp/demo";
    reg.terminal_app = "Terminal";
    reg.tty = "/dev/ttys001";
    reg.started_at = current_iso8601_utc();
    reg.socket_path = make_socket_path(runs, reg.run_id);
    reg.journal_path = (runs / (reg.run_id + ".ndjson")).string();
    reg.origin = SessionOrigin::Live;
    reg.capabilities.provider_name = "agy";
    reg.capabilities.source_references = true;

    assert(write_registration_file(runs, reg));
    auto list = list_registrations(runs);
    assert(list.size() == 1);
    assert(list[0].run_id == reg.run_id);
    assert(list[0].nonce == reg.nonce);

    // Create dummy socket file to verify cleanup
    {
        std::ofstream sf(reg.socket_path);
        sf << "stale";
    }
    assert(cleanup_stale_registration(runs / (reg.run_id + ".json"), reg));
    assert(!std::filesystem::exists(runs / (reg.run_id + ".json")));
    assert(!std::filesystem::exists(reg.socket_path));
    std::cout << "[PASS] test_registration_and_stale_cleanup\n";
}

void test_journal_dedup_and_compaction_gap() {
    TempDir tmp("journal");
    auto jpath = tmp.path / "test.ndjson";

    // Use small max_retained = 5 to test compaction & gap detection
    EventJournal journal(jpath, 5);
    assert(journal.open_or_load());

    for (int i = 1; i <= 8; ++i) {
        EventEnvelope ev;
        ev.run_id = "run-1";
        ev.event_id = "e" + std::to_string(i);
        ev.observed_at = "2026-12-05T17:00:0" + std::to_string(i) + "Z";
        ev.source = "hook";
        ev.kind = "tool.completed";
        ev.actor_id = "coordinator";
        ev.payload = nlohmann::json{{"tool", "read_file"}, {"unknownField", i}};
        auto res = journal.append(ev);
        assert(res.accepted && !res.deduplicated);
        assert(res.seq == i);
    }

    // Duplicate retry
    EventEnvelope dup;
    dup.run_id = "run-1";
    dup.event_id = "e8";
    dup.kind = "tool.completed";
    auto dup_res = journal.append(dup);
    assert(dup_res.accepted && dup_res.deduplicated);

    assert(journal.retained_count() == 5);
    assert(journal.earliest_available_seq() == 4);
    assert(journal.last_seq() == 8);

    // Reconnect from afterSeq=1 -> must detect gap 2..3 and replay 4..8
    auto replay = journal.replay_after(1);
    assert(replay.gap.has_value());
    assert(replay.gap->from_seq == 2);
    assert(replay.gap->to_seq == 3);
    assert(replay.events.size() == 5);
    assert(replay.events.front().seq == 4);
    assert(replay.events.back().seq == 8);
    assert(replay.events.back().payload["unknownField"] == 8);

    // Reload from disk and verify compacted state persists
    EventJournal reloaded(jpath, 5);
    assert(reloaded.open_or_load());
    assert(reloaded.retained_count() == 5);
    assert(reloaded.earliest_available_seq() == 4);
    assert(reloaded.last_seq() == 8);

    std::cout << "[PASS] test_journal_dedup_and_compaction_gap\n";
}

void test_socket_auth_caps_and_reconnect() {
    TempDir tmp("sock");
    auto runs = tmp.path / "runs";
    assert(ensure_runs_directory(runs));

    std::string run_id = generate_uuid_v4();
    std::string nonce = generate_nonce_hex();
    std::string sock_path = make_socket_path(runs, run_id);
    std::filesystem::path jpath = runs / (run_id + ".ndjson");

    EventJournal journal(jpath, 2000);
    assert(journal.open_or_load());

    BridgeServer server(sock_path, nonce, journal);
    std::string err;
    assert(server.start(&err));

    // 1. Reject bad nonce
    std::string bad_reply = raw_socket_exchange(sock_path, R"({"type":"subscribe","nonce":"wrong","afterSeq":0})" "\n");
    assert(bad_reply.find("unauthorized") != std::string::npos);

    // 2. Reject oversized frame (>64 KiB) cleanly without crashing server
    std::string huge(kMaxMessageBytes + 128, 'a');
    huge += "\n";
    std::string huge_reply = raw_socket_exchange(sock_path, huge);
    assert(huge_reply.find("frame_too_large") != std::string::npos);

    // 3. Reject malformed JSON cleanly
    std::string mal_reply = raw_socket_exchange(sock_path, "{not valid json\n");
    assert(mal_reply.find("invalid_json") != std::string::npos);

    // 4. Write registration and test BridgeClient discovery + live streaming + unknown fields
    RunRegistration reg;
    reg.run_id = run_id;
    reg.socket_path = sock_path;
    reg.journal_path = jpath.string();
    reg.nonce = nonce;
    reg.helper_pid = ::getpid();
    reg.target_pid = ::getpid();
    reg.project_root = tmp.path.string();
    reg.terminal_app = "Terminal";
    reg.tty = "/dev/ttys002";
    reg.started_at = current_iso8601_utc();
    reg.origin = SessionOrigin::Live;
    assert(write_registration_file(runs, reg));

    std::mutex mu;
    std::condition_variable cv;
    std::vector<EventEnvelope> received;
    bool session_seen = false;

    BridgeClient::Callbacks cbs;
    cbs.on_session_updated = [&](const RunRegistration& r, bool connected) {
        std::lock_guard<std::mutex> lock(mu);
        if (r.run_id == run_id && connected) session_seen = true;
        cv.notify_all();
    };
    cbs.on_events_batch = [&](const std::string& rid, const std::vector<EventEnvelope>& batch) {
        std::lock_guard<std::mutex> lock(mu);
        if (rid == run_id) {
            received.insert(received.end(), batch.begin(), batch.end());
        }
        cv.notify_all();
    };

    BridgeClient client(runs, cbs);
    client.start();

    {
        std::unique_lock<std::mutex> lock(mu);
        assert(cv.wait_for(lock, std::chrono::seconds(3), [&] { return session_seen; }));
    }

    // Publish 2 events via socket_client
    EventEnvelope ev1;
    ev1.run_id = run_id;
    ev1.event_id = "ev-1";
    ev1.source = "hook";
    ev1.kind = "tool.requested";
    ev1.actor_id = "coordinator";
    ev1.payload = nlohmann::json{{"tool", "read_file"}, {"futureKey", "preserved"}};
    auto p1 = publish_event_to_socket(sock_path, nonce, ev1, 500);
    assert(p1.ok && p1.seq == 1);

    {
        std::unique_lock<std::mutex> lock(mu);
        assert(cv.wait_for(lock, std::chrono::seconds(3), [&] { return received.size() >= 1; }));
        assert(received[0].payload["futureKey"] == "preserved");
    }

    // Drop client, publish ev2 while disconnected, then start a second BridgeClient (simulating app restart)
    client.stop();

    EventEnvelope ev2;
    ev2.run_id = run_id;
    ev2.event_id = "ev-2";
    ev2.source = "hook";
    ev2.kind = "tool.completed";
    ev2.actor_id = "coordinator";
    auto p2 = publish_event_to_socket(sock_path, nonce, ev2, 500);
    assert(p2.ok && p2.seq == 2);

    std::vector<EventEnvelope> replayed;
    BridgeClient::Callbacks cbs2;
    cbs2.on_events_batch = [&](const std::string& rid, const std::vector<EventEnvelope>& batch) {
        std::lock_guard<std::mutex> lock(mu);
        if (rid == run_id) {
            replayed.insert(replayed.end(), batch.begin(), batch.end());
        }
        cv.notify_all();
    };
    BridgeClient client2(runs, cbs2);
    client2.start();
    {
        std::unique_lock<std::mutex> lock(mu);
        assert(cv.wait_for(lock, std::chrono::seconds(3), [&] { return replayed.size() >= 2; }));
        assert(replayed[0].seq == 1);
        assert(replayed[1].seq == 2);
    }
    client2.stop();
    server.stop();
    std::cout << "[PASS] test_socket_auth_caps_and_reconnect\n";
}

void test_workspace_observer_helpers() {
    auto agy = classify_agent_executable("/usr/local/bin/agy");
    assert(agy.has_value() && agy->key == "agy" && agy->display_name == "Antigravity");

    auto claude = classify_agent_executable("/opt/homebrew/bin/claude");
    assert(claude.has_value() && claude->key == "claude" && claude->display_name == "Claude Code");

    auto codex = classify_agent_executable("/Applications/ChatGPT.app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex");
    assert(codex.has_value() && codex->key == "codex");

    assert(!classify_agent_executable("/Applications/Relay.app/Contents/MacOS/Relay").has_value());
    assert(!classify_agent_executable("/Applications/Gemini.app/Contents/Helpers/crashpad_handler").has_value());
    assert(!classify_agent_executable("/usr/bin/clang++").has_value());

    assert(is_ignored_workspace_relpath(".git/HEAD"));
    assert(is_ignored_workspace_relpath("build/app/Relay.app"));
    assert(is_ignored_workspace_relpath("node_modules/pkg/index.js"));
    assert(is_ignored_workspace_relpath(".next/server/app.js"));
    assert(is_ignored_workspace_relpath(".turbo/cache/hash"));
    assert(is_ignored_workspace_relpath("target/debug/relay"));
    assert(is_ignored_workspace_relpath("Pods/Manifest.lock"));
    assert(is_ignored_workspace_relpath("src/.relay-tmp-123"));
    assert(!is_ignored_workspace_relpath("Sources/Timeline.swift"));
    assert(!is_ignored_workspace_relpath("app/relay/page.tsx"));
    assert(!is_ignored_workspace_relpath("app/src/RLAppDelegate.mm"));

    TempDir tmp("relay_ws_obs_test");
    auto sub = tmp.path / "Sources";
    std::filesystem::create_directories(sub);
    assert(is_path_within_project(tmp.path, tmp.path));
    assert(is_path_within_project(sub, tmp.path));
    assert(!is_path_within_project(tmp.path.parent_path(), tmp.path));

    std::cout << "[PASS] test_workspace_observer_helpers\n";
}

} // namespace

int main() {
    test_registration_and_stale_cleanup();
    test_journal_dedup_and_compaction_gap();
    test_socket_auth_caps_and_reconnect();
    test_workspace_observer_helpers();
    return 0;
}
