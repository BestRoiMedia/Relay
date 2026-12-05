#pragma once

#include <atomic>
#include <cstddef>
#include <cstdint>
#include <filesystem>
#include <mutex>
#include <string>
#include <thread>
#include <vector>

#include <relay/bridge/journal.hpp>
#include <relay/core/types.hpp>

namespace relay::bridge {

class BridgeServer {
public:
    BridgeServer(std::filesystem::path socket_path,
                 std::string nonce,
                 EventJournal& journal);
    ~BridgeServer();

    BridgeServer(const BridgeServer&) = delete;
    BridgeServer& operator=(const BridgeServer&) = delete;

    bool start(std::string* error = nullptr);
    void stop();

    bool publish_local(relay::core::EventEnvelope event, int64_t* out_seq = nullptr);
    size_t subscriber_count() const;
    const std::filesystem::path& socket_path() const { return socket_path_; }

private:
    struct ClientConn {
        int fd = -1;
        bool subscribed = false;
        std::string read_buf;
        std::string write_buf;
        bool close_after_write = false;
    };

    void run_loop();
    void accept_pending();
    void handle_client_read(ClientConn& client);
    void handle_client_line(ClientConn& client, const std::string& line);
    void handle_client_write(ClientConn& client);
    void queue_line(ClientConn& client, const std::string& line);
    void broadcast_envelope_locked(const relay::core::EventEnvelope& env);
    void wake_loop();

    std::filesystem::path socket_path_;
    std::string nonce_;
    EventJournal& journal_;

    int listen_fd_ = -1;
    int wake_pipe_[2] = {-1, -1};
    std::atomic<bool> running_{false};
    std::thread thread_;

    mutable std::mutex clients_mutex_;
    std::vector<ClientConn> clients_;
};

} // namespace relay::bridge
