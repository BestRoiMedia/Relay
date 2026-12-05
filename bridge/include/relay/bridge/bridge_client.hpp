#pragma once

#include <atomic>
#include <cstdint>
#include <filesystem>
#include <functional>
#include <mutex>
#include <string>
#include <thread>
#include <unordered_map>
#include <vector>

#include <relay/bridge/registration.hpp>
#include <relay/core/types.hpp>

namespace relay::bridge {

class BridgeClient {
public:
    struct Callbacks {
        std::function<void(const RunRegistration& reg, bool connected)> on_session_updated;
        std::function<void(const std::string& run_id, const std::vector<relay::core::EventEnvelope>& events)> on_events_batch;
        std::function<void(const std::string& run_id, const std::string& observed_at)> on_session_disconnected;
        std::function<void(const std::string& run_id)> on_session_removed;
    };

    BridgeClient(std::filesystem::path runs_dir, Callbacks callbacks);
    ~BridgeClient();

    BridgeClient(const BridgeClient&) = delete;
    BridgeClient& operator=(const BridgeClient&) = delete;

    void start();
    void stop();
    void rescan();

    std::vector<RunRegistration> active_registrations() const;

private:
    struct RunConnection {
        RunRegistration reg;
        int fd = -1;
        bool subscribed = false;
        bool connected = false;
        int64_t last_seq = 0;
        std::string read_buf;
    };

    void run_loop();
    void scan_runs_directory();
    void connect_run(RunConnection& conn);
    void disconnect_run(RunConnection& conn, bool helper_dead);
    void handle_socket_read(RunConnection& conn);
    void schedule_reconnect_timer(bool enable);
    void wake_loop();

    std::filesystem::path runs_dir_;
    Callbacks callbacks_;

    int kq_fd_ = -1;
    int dir_fd_ = -1;
    int wake_pipe_[2] = {-1, -1};
    std::atomic<bool> running_{false};
    std::thread thread_;

    mutable std::mutex mutex_;
    std::unordered_map<std::string, RunConnection> connections_;
    std::unordered_map<std::string, int64_t> last_seq_by_run_;
};

} // namespace relay::bridge
