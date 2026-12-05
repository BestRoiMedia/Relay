#include <relay/bridge/socket_server.hpp>
#include <relay/bridge/registration.hpp>

#include <algorithm>
#include <cerrno>
#include <cstring>
#include <fcntl.h>
#include <poll.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/un.h>
#include <unistd.h>

namespace relay::bridge {

namespace {

bool set_nonblocking(int fd) {
    int flags = ::fcntl(fd, F_GETFL, 0);
    if (flags < 0) return false;
    return ::fcntl(fd, F_SETFL, flags | O_NONBLOCK) == 0;
}

void set_nosigpipe(int fd) {
    int one = 1;
    ::setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, sizeof(one));
}

} // namespace

BridgeServer::BridgeServer(std::filesystem::path socket_path,
                           std::string nonce,
                           EventJournal& journal)
    : socket_path_(std::move(socket_path)),
      nonce_(std::move(nonce)),
      journal_(journal) {}

BridgeServer::~BridgeServer() {
    stop();
}

bool BridgeServer::start(std::string* error) {
    if (running_.load()) return true;

    std::error_code ec;
    if (!socket_path_.parent_path().empty()) {
        std::filesystem::create_directories(socket_path_.parent_path(), ec);
    }

    if (std::filesystem::exists(socket_path_, ec)) {
        if (is_owned_by_current_user(socket_path_)) {
            ::unlink(socket_path_.c_str());
        }
    }

    listen_fd_ = ::socket(AF_UNIX, SOCK_STREAM, 0);
    if (listen_fd_ < 0) {
        if (error) *error = std::string("socket() failed: ") + std::strerror(errno);
        return false;
    }

    set_nonblocking(listen_fd_);
    set_nosigpipe(listen_fd_);

    sockaddr_un addr{};
    addr.sun_family = AF_UNIX;
    const std::string path_str = socket_path_.string();
    if (path_str.size() >= sizeof(addr.sun_path)) {
        if (error) *error = "Socket path exceeds AF_UNIX sun_path limit";
        ::close(listen_fd_);
        listen_fd_ = -1;
        return false;
    }
    std::memcpy(addr.sun_path, path_str.c_str(), path_str.size() + 1);

    if (::bind(listen_fd_, reinterpret_cast<sockaddr*>(&addr), sizeof(addr)) != 0) {
        if (error) *error = std::string("bind() failed: ") + std::strerror(errno);
        ::close(listen_fd_);
        listen_fd_ = -1;
        return false;
    }

    if (::chmod(socket_path_.c_str(), 0600) != 0) {
        if (error) *error = std::string("chmod 0600 failed: ") + std::strerror(errno);
        ::close(listen_fd_);
        listen_fd_ = -1;
        ::unlink(socket_path_.c_str());
        return false;
    }

    if (::listen(listen_fd_, 32) != 0) {
        if (error) *error = std::string("listen() failed: ") + std::strerror(errno);
        ::close(listen_fd_);
        listen_fd_ = -1;
        ::unlink(socket_path_.c_str());
        return false;
    }

    if (::pipe(wake_pipe_) != 0) {
        if (error) *error = std::string("pipe() failed: ") + std::strerror(errno);
        ::close(listen_fd_);
        listen_fd_ = -1;
        ::unlink(socket_path_.c_str());
        return false;
    }
    set_nonblocking(wake_pipe_[0]);
    set_nonblocking(wake_pipe_[1]);

    running_.store(true);
    thread_ = std::thread(&BridgeServer::run_loop, this);
    return true;
}

void BridgeServer::stop() {
    if (!running_.exchange(false)) {
        return;
    }
    wake_loop();
    if (thread_.joinable()) {
        thread_.join();
    }

    {
        std::lock_guard<std::mutex> lock(clients_mutex_);
        for (auto& c : clients_) {
            if (c.fd >= 0) ::close(c.fd);
        }
        clients_.clear();
    }

    if (listen_fd_ >= 0) {
        ::close(listen_fd_);
        listen_fd_ = -1;
    }
    if (wake_pipe_[0] >= 0) {
        ::close(wake_pipe_[0]);
        wake_pipe_[0] = -1;
    }
    if (wake_pipe_[1] >= 0) {
        ::close(wake_pipe_[1]);
        wake_pipe_[1] = -1;
    }
    if (!socket_path_.empty() && is_owned_by_current_user(socket_path_)) {
        ::unlink(socket_path_.c_str());
    }
}

void BridgeServer::wake_loop() {
    if (wake_pipe_[1] >= 0) {
        char b = 1;
        (void)::write(wake_pipe_[1], &b, 1);
    }
}

bool BridgeServer::publish_local(relay::core::EventEnvelope event, int64_t* out_seq) {
    auto res = journal_.append(std::move(event));
    if (!res.accepted) return false;
    if (out_seq) *out_seq = res.seq;

    if (!res.deduplicated) {
        std::lock_guard<std::mutex> lock(clients_mutex_);
        broadcast_envelope_locked(res.envelope);
        wake_loop();
    }
    return true;
}

size_t BridgeServer::subscriber_count() const {
    std::lock_guard<std::mutex> lock(clients_mutex_);
    size_t count = 0;
    for (const auto& c : clients_) {
        if (c.subscribed && c.fd >= 0) ++count;
    }
    return count;
}

void BridgeServer::queue_line(ClientConn& client, const std::string& line) {
    client.write_buf.append(line);
    client.write_buf.push_back('\n');
}

void BridgeServer::broadcast_envelope_locked(const relay::core::EventEnvelope& env) {
    nlohmann::json j = env;
    std::string line = j.dump();
    for (auto& c : clients_) {
        if (c.subscribed && c.fd >= 0 && !c.close_after_write) {
            queue_line(c, line);
        }
    }
}

void BridgeServer::run_loop() {
    while (running_.load()) {
        std::vector<pollfd> pfds;
        std::vector<int> client_fds;
        {
            std::lock_guard<std::mutex> lock(clients_mutex_);
            pfds.reserve(2 + clients_.size());
            pfds.push_back(pollfd{listen_fd_, POLLIN, 0});
            pfds.push_back(pollfd{wake_pipe_[0], POLLIN, 0});
            for (const auto& c : clients_) {
                short ev = POLLIN;
                if (!c.write_buf.empty()) ev |= POLLOUT;
                pfds.push_back(pollfd{c.fd, ev, 0});
                client_fds.push_back(c.fd);
            }
        }

        int rc = ::poll(pfds.data(), static_cast<nfds_t>(pfds.size()), -1);
        if (rc < 0) {
            if (errno == EINTR) continue;
            break;
        }
        if (!running_.load()) break;

        if (pfds[1].revents & POLLIN) {
            char drain[64];
            while (::read(wake_pipe_[0], drain, sizeof(drain)) > 0) {}
        }

        if (pfds[0].revents & POLLIN) {
            accept_pending();
        }

        std::lock_guard<std::mutex> lock(clients_mutex_);
        for (size_t i = 0; i < client_fds.size(); ++i) {
            int fd = client_fds[i];
            short revents = pfds[2 + i].revents;
            if (revents == 0) continue;

            auto it = std::find_if(clients_.begin(), clients_.end(),
                                   [fd](const ClientConn& c) { return c.fd == fd; });
            if (it == clients_.end()) continue;

            if (revents & (POLLERR | POLLNVAL)) {
                ::close(it->fd);
                it->fd = -1;
                continue;
            }
            if (revents & POLLIN) {
                handle_client_read(*it);
            }
            if (it->fd >= 0 && (revents & POLLOUT)) {
                handle_client_write(*it);
            }
            if (it->fd >= 0 && (revents & POLLHUP) && it->write_buf.empty()) {
                ::close(it->fd);
                it->fd = -1;
            }
        }

        clients_.erase(
            std::remove_if(clients_.begin(), clients_.end(),
                           [](const ClientConn& c) { return c.fd < 0; }),
            clients_.end());
    }
}

void BridgeServer::accept_pending() {
    while (true) {
        sockaddr_un peer{};
        socklen_t len = sizeof(peer);
        int cfd = ::accept(listen_fd_, reinterpret_cast<sockaddr*>(&peer), &len);
        if (cfd < 0) {
            if (errno == EAGAIN || errno == EWOULDBLOCK) break;
            if (errno == EINTR) continue;
            break;
        }

        uid_t euid = static_cast<uid_t>(-1);
        gid_t egid = static_cast<gid_t>(-1);
        if (::getpeereid(cfd, &euid, &egid) != 0 || euid != ::getuid()) {
            ::close(cfd);
            continue;
        }

        set_nonblocking(cfd);
        set_nosigpipe(cfd);

        std::lock_guard<std::mutex> lock(clients_mutex_);
        ClientConn conn;
        conn.fd = cfd;
        clients_.push_back(std::move(conn));
    }
}

void BridgeServer::handle_client_read(ClientConn& client) {
    char buf[4096];
    while (client.fd >= 0) {
        ssize_t n = ::read(client.fd, buf, sizeof(buf));
        if (n > 0) {
            client.read_buf.append(buf, static_cast<size_t>(n));
            if (client.read_buf.size() > relay::core::kMaxMessageBytes) {
                // Check if a newline exists within kMaxMessageBytes
                auto nl = client.read_buf.find('\n');
                if (nl == std::string::npos || nl > relay::core::kMaxMessageBytes) {
                    queue_line(client, R"({"ok":false,"error":"frame_too_large"})");
                    client.close_after_write = true;
                    handle_client_write(client);
                    return;
                }
            }

            size_t pos = 0;
            while (client.fd >= 0 && !client.close_after_write) {
                size_t nl = client.read_buf.find('\n', pos);
                if (nl == std::string::npos) break;
                size_t line_len = nl - pos;
                if (line_len > relay::core::kMaxMessageBytes) {
                    queue_line(client, R"({"ok":false,"error":"frame_too_large"})");
                    client.close_after_write = true;
                    break;
                }
                std::string line = client.read_buf.substr(pos, line_len);
                pos = nl + 1;
                if (!line.empty()) {
                    handle_client_line(client, line);
                }
            }
            if (pos > 0) {
                client.read_buf.erase(0, pos);
            }
            if (client.close_after_write) {
                handle_client_write(client);
                return;
            }
        } else if (n == 0) {
            if (client.write_buf.empty()) {
                ::close(client.fd);
                client.fd = -1;
            } else {
                client.close_after_write = true;
            }
            return;
        } else {
            if (errno == EAGAIN || errno == EWOULDBLOCK) break;
            if (errno == EINTR) continue;
            ::close(client.fd);
            client.fd = -1;
            return;
        }
    }
}

void BridgeServer::handle_client_line(ClientConn& client, const std::string& line) {
    nlohmann::json msg;
    try {
        msg = nlohmann::json::parse(line);
        if (!msg.is_object()) {
            queue_line(client, R"({"ok":false,"error":"invalid_json"})");
            return;
        }
    } catch (...) {
        queue_line(client, R"({"ok":false,"error":"invalid_json"})");
        return;
    }

    const std::string nonce = msg.value("nonce", std::string{});
    if (nonce != nonce_) {
        queue_line(client, R"({"ok":false,"error":"unauthorized"})");
        client.close_after_write = true;
        return;
    }

    const std::string type = msg.value("type", std::string{});
    if (type == "subscribe") {
        int64_t after_seq = msg.value("afterSeq", int64_t{0});
        client.subscribed = true;
        queue_line(client, R"({"ok":true,"type":"subscribed"})");

        auto replay = journal_.replay_after(after_seq);
        if (replay.gap.has_value()) {
            relay::core::EventEnvelope gap_env;
            gap_env.v = 1;
            gap_env.event_id = "gap-" + std::to_string(replay.gap->from_seq) + "-" + std::to_string(replay.gap->to_seq);
            gap_env.seq = replay.gap->to_seq;
            gap_env.observed_at = current_iso8601_utc();
            gap_env.source = "bridge";
            gap_env.kind = "gap.detected";
            gap_env.payload = nlohmann::json{
                {"fromSeq", replay.gap->from_seq},
                {"toSeq", replay.gap->to_seq}
            };
            nlohmann::json gj = gap_env;
            queue_line(client, gj.dump());
        }
        for (const auto& ev : replay.events) {
            nlohmann::json ej = ev;
            queue_line(client, ej.dump());
        }
        handle_client_write(client);
        return;
    }

    if (type == "publish") {
        if (!msg.contains("event") || !msg["event"].is_object()) {
            queue_line(client, R"({"ok":false,"error":"missing_event"})");
            return;
        }
        relay::core::EventEnvelope env;
        try {
            env = msg["event"].get<relay::core::EventEnvelope>();
        } catch (...) {
            queue_line(client, R"({"ok":false,"error":"invalid_event"})");
            return;
        }

        auto res = journal_.append(std::move(env));
        if (!res.accepted) {
            queue_line(client, R"({"ok":false,"error":"append_failed"})");
            return;
        }

        if (!res.deduplicated) {
            broadcast_envelope_locked(res.envelope);
        }

        nlohmann::json ack{
            {"ok", true},
            {"seq", res.seq},
            {"deduplicated", res.deduplicated}
        };
        queue_line(client, ack.dump());
        handle_client_write(client);
        return;
    }

    queue_line(client, R"({"ok":false,"error":"unknown_type"})");
}

void BridgeServer::handle_client_write(ClientConn& client) {
    while (client.fd >= 0 && !client.write_buf.empty()) {
        ssize_t n = ::write(client.fd, client.write_buf.data(), client.write_buf.size());
        if (n > 0) {
            client.write_buf.erase(0, static_cast<size_t>(n));
        } else if (n < 0 && (errno == EAGAIN || errno == EWOULDBLOCK)) {
            break;
        } else if (n < 0 && errno == EINTR) {
            continue;
        } else {
            ::close(client.fd);
            client.fd = -1;
            return;
        }
    }

    if (client.fd >= 0 && client.close_after_write && client.write_buf.empty()) {
        ::close(client.fd);
        client.fd = -1;
    }
}

} // namespace relay::bridge
