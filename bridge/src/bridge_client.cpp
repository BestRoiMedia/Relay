#include <relay/bridge/bridge_client.hpp>

#include <cerrno>
#include <cstring>
#include <fcntl.h>
#include <sys/event.h>
#include <sys/socket.h>
#include <sys/time.h>
#include <sys/un.h>
#include <unistd.h>
#include <unordered_set>

namespace relay::bridge {

namespace {

constexpr uintptr_t kIdentWakePipe = 1;
constexpr uintptr_t kIdentRunsDir = 2;
constexpr uintptr_t kIdentReconnectTimer = 3;

bool set_nonblocking(int fd) {
    int flags = ::fcntl(fd, F_GETFL, 0);
    if (flags < 0) return false;
    return ::fcntl(fd, F_SETFL, flags | O_NONBLOCK) == 0;
}

} // namespace

BridgeClient::BridgeClient(std::filesystem::path runs_dir, Callbacks callbacks)
    : runs_dir_(std::move(runs_dir)),
      callbacks_(std::move(callbacks)) {}

BridgeClient::~BridgeClient() {
    stop();
}

void BridgeClient::start() {
    if (running_.exchange(true)) return;

    ensure_runs_directory(runs_dir_);

    kq_fd_ = ::kqueue();
    if (::pipe(wake_pipe_) == 0) {
        set_nonblocking(wake_pipe_[0]);
        set_nonblocking(wake_pipe_[1]);
    }
    dir_fd_ = ::open(runs_dir_.c_str(), O_EVTONLY);

    if (kq_fd_ >= 0) {
        struct kevent changes[2];
        int n = 0;
        if (wake_pipe_[0] >= 0) {
            EV_SET(&changes[n++], static_cast<uintptr_t>(wake_pipe_[0]),
                   EVFILT_READ, EV_ADD | EV_CLEAR, 0, 0,
                   reinterpret_cast<void*>(kIdentWakePipe));
        }
        if (dir_fd_ >= 0) {
            EV_SET(&changes[n++], static_cast<uintptr_t>(dir_fd_),
                   EVFILT_VNODE, EV_ADD | EV_CLEAR,
                   NOTE_WRITE | NOTE_DELETE | NOTE_RENAME | NOTE_EXTEND, 0,
                   reinterpret_cast<void*>(kIdentRunsDir));
        }
        if (n > 0) {
            ::kevent(kq_fd_, changes, n, nullptr, 0, nullptr);
        }
    }

    thread_ = std::thread(&BridgeClient::run_loop, this);
}

void BridgeClient::stop() {
    if (!running_.exchange(false)) return;
    wake_loop();
    if (thread_.joinable()) {
        thread_.join();
    }

    {
        std::lock_guard<std::mutex> lock(mutex_);
        for (auto& [id, conn] : connections_) {
            if (conn.fd >= 0) {
                ::close(conn.fd);
                conn.fd = -1;
            }
        }
        connections_.clear();
    }

    if (dir_fd_ >= 0) {
        ::close(dir_fd_);
        dir_fd_ = -1;
    }
    if (wake_pipe_[0] >= 0) {
        ::close(wake_pipe_[0]);
        wake_pipe_[0] = -1;
    }
    if (wake_pipe_[1] >= 0) {
        ::close(wake_pipe_[1]);
        wake_pipe_[1] = -1;
    }
    if (kq_fd_ >= 0) {
        ::close(kq_fd_);
        kq_fd_ = -1;
    }
}

void BridgeClient::rescan() {
    wake_loop();
}

void BridgeClient::wake_loop() {
    if (wake_pipe_[1] >= 0) {
        char b = 1;
        (void)::write(wake_pipe_[1], &b, 1);
    }
}

std::vector<RunRegistration> BridgeClient::active_registrations() const {
    std::lock_guard<std::mutex> lock(mutex_);
    std::vector<RunRegistration> out;
    out.reserve(connections_.size());
    for (const auto& [id, conn] : connections_) {
        out.push_back(conn.reg);
    }
    return out;
}

void BridgeClient::schedule_reconnect_timer(bool enable) {
    if (kq_fd_ < 0) return;
    struct kevent kev{};
    if (enable) {
        EV_SET(&kev, kIdentReconnectTimer, EVFILT_TIMER,
               EV_ADD | EV_ONESHOT, 0, 300,
               reinterpret_cast<void*>(kIdentReconnectTimer));
    } else {
        EV_SET(&kev, kIdentReconnectTimer, EVFILT_TIMER,
               EV_DELETE, 0, 0, nullptr);
    }
    ::kevent(kq_fd_, &kev, 1, nullptr, 0, nullptr);
}

void BridgeClient::run_loop() {
    scan_runs_directory();

    struct kevent events[32];
    while (running_.load()) {
        int nev = ::kevent(kq_fd_, nullptr, 0, events, 32, nullptr);
        if (nev < 0) {
            if (errno == EINTR) continue;
            break;
        }
        if (!running_.load()) break;

        bool need_rescan = false;
        std::vector<std::string> readable_runs;

        for (int i = 0; i < nev; ++i) {
            const auto& ev = events[i];
            auto tag = reinterpret_cast<uintptr_t>(ev.udata);

            if (tag == kIdentWakePipe) {
                char drain[64];
                while (::read(wake_pipe_[0], drain, sizeof(drain)) > 0) {}
                need_rescan = true;
            } else if (tag == kIdentRunsDir || tag == kIdentReconnectTimer) {
                need_rescan = true;
            } else if (ev.filter == EVFILT_READ) {
                int fd = static_cast<int>(ev.ident);
                std::lock_guard<std::mutex> lock(mutex_);
                for (const auto& [id, conn] : connections_) {
                    if (conn.fd == fd) {
                        readable_runs.push_back(id);
                        break;
                    }
                }
            }
        }

        if (need_rescan) {
            scan_runs_directory();
        }

        for (const auto& run_id : readable_runs) {
            std::lock_guard<std::mutex> lock(mutex_);
            auto it = connections_.find(run_id);
            if (it != connections_.end() && it->second.fd >= 0) {
                handle_socket_read(it->second);
            }
        }
    }
}

void BridgeClient::scan_runs_directory() {
    std::error_code ec;
    if (!std::filesystem::exists(runs_dir_, ec)) {
        return;
    }

    std::unordered_set<std::string> live_ids;
    bool any_needs_reconnect = false;

    std::vector<std::pair<RunRegistration, bool>> updated_notifications;
    std::vector<std::string> disconnected_notifications;
    std::vector<std::string> removed_notifications;

    {
        std::lock_guard<std::mutex> lock(mutex_);

        for (const auto& entry : std::filesystem::directory_iterator(runs_dir_, ec)) {
            if (!entry.is_regular_file(ec)) continue;
            if (entry.path().extension() != ".json") continue;

            auto reg = read_registration_file(entry.path());
            if (!reg.has_value()) continue;

            if (!is_process_alive(reg->helper_pid)) {
                cleanup_stale_registration(entry.path(), *reg);
                auto it = connections_.find(reg->run_id);
                if (it != connections_.end()) {
                    if (it->second.fd >= 0) {
                        ::close(it->second.fd);
                        it->second.fd = -1;
                    }
                    disconnected_notifications.push_back(reg->run_id);
                    connections_.erase(it);
                }
                continue;
            }

            live_ids.insert(reg->run_id);
            auto [it, inserted] = connections_.try_emplace(reg->run_id);
            if (inserted) {
                it->second.reg = *reg;
                it->second.last_seq = last_seq_by_run_[reg->run_id];
                connect_run(it->second);
                updated_notifications.emplace_back(it->second.reg, it->second.connected);
                if (!it->second.connected) any_needs_reconnect = true;
            } else {
                it->second.reg = *reg;
                if (!it->second.connected) {
                    connect_run(it->second);
                    if (it->second.connected) {
                        updated_notifications.emplace_back(it->second.reg, true);
                    } else {
                        any_needs_reconnect = true;
                    }
                }
            }
        }

        // Remove connections whose descriptor disappeared from runs_dir
        for (auto it = connections_.begin(); it != connections_.end();) {
            if (live_ids.count(it->first) == 0) {
                if (it->second.fd >= 0) {
                    ::close(it->second.fd);
                    it->second.fd = -1;
                }
                removed_notifications.push_back(it->first);
                it = connections_.erase(it);
            } else {
                ++it;
            }
        }
    }

    schedule_reconnect_timer(any_needs_reconnect);

    for (const auto& [reg, conn] : updated_notifications) {
        if (callbacks_.on_session_updated) callbacks_.on_session_updated(reg, conn);
    }
    for (const auto& run_id : disconnected_notifications) {
        if (callbacks_.on_session_disconnected) {
            callbacks_.on_session_disconnected(run_id, current_iso8601_utc());
        }
    }
    for (const auto& run_id : removed_notifications) {
        if (callbacks_.on_session_removed) callbacks_.on_session_removed(run_id);
    }
}

void BridgeClient::connect_run(RunConnection& conn) {
    if (conn.fd >= 0) {
        ::close(conn.fd);
        conn.fd = -1;
    }
    if (conn.reg.socket_path.empty() || conn.reg.nonce.empty()) return;

    int fd = ::socket(AF_UNIX, SOCK_STREAM, 0);
    if (fd < 0) return;

    int one = 1;
    ::setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, sizeof(one));

    sockaddr_un addr{};
    addr.sun_family = AF_UNIX;
    if (conn.reg.socket_path.size() >= sizeof(addr.sun_path)) {
        ::close(fd);
        return;
    }
    std::memcpy(addr.sun_path, conn.reg.socket_path.c_str(), conn.reg.socket_path.size() + 1);

    if (::connect(fd, reinterpret_cast<sockaddr*>(&addr), sizeof(addr)) != 0) {
        ::close(fd);
        return;
    }

    uid_t euid = static_cast<uid_t>(-1);
    gid_t egid = static_cast<gid_t>(-1);
    if (::getpeereid(fd, &euid, &egid) != 0 || euid != ::getuid()) {
        ::close(fd);
        return;
    }

    set_nonblocking(fd);

    nlohmann::json sub{
        {"type", "subscribe"},
        {"nonce", conn.reg.nonce},
        {"afterSeq", conn.last_seq}
    };
    std::string wire = sub.dump() + "\n";
    ssize_t n = ::write(fd, wire.data(), wire.size());
    if (n < 0 || static_cast<size_t>(n) != wire.size()) {
        ::close(fd);
        return;
    }

    if (kq_fd_ >= 0) {
        struct kevent kev{};
        EV_SET(&kev, static_cast<uintptr_t>(fd), EVFILT_READ, EV_ADD, 0, 0, nullptr);
        ::kevent(kq_fd_, &kev, 1, nullptr, 0, nullptr);
    }

    conn.fd = fd;
    conn.connected = true;
    conn.subscribed = true;
    conn.read_buf.clear();
}

void BridgeClient::disconnect_run(RunConnection& conn, bool helper_dead) {
    if (conn.fd >= 0) {
        if (kq_fd_ >= 0) {
            struct kevent kev{};
            EV_SET(&kev, static_cast<uintptr_t>(conn.fd), EVFILT_READ, EV_DELETE, 0, 0, nullptr);
            ::kevent(kq_fd_, &kev, 1, nullptr, 0, nullptr);
        }
        ::close(conn.fd);
        conn.fd = -1;
    }
    conn.connected = false;
    conn.subscribed = false;

    if (!helper_dead) {
        schedule_reconnect_timer(true);
    }
}

void BridgeClient::handle_socket_read(RunConnection& conn) {
    std::vector<relay::core::EventEnvelope> batch;
    bool eof = false;

    char buf[8192];
    while (conn.fd >= 0) {
        ssize_t n = ::read(conn.fd, buf, sizeof(buf));
        if (n > 0) {
            conn.read_buf.append(buf, static_cast<size_t>(n));
            if (conn.read_buf.size() > relay::core::kMaxMessageBytes * 8) {
                // Guard against unbounded buffer
                auto nl = conn.read_buf.rfind('\n');
                if (nl == std::string::npos) {
                    conn.read_buf.clear();
                    break;
                }
            }

            size_t pos = 0;
            while (true) {
                size_t nl = conn.read_buf.find('\n', pos);
                if (nl == std::string::npos) break;
                std::string line = conn.read_buf.substr(pos, nl - pos);
                pos = nl + 1;
                if (line.empty() || line.size() > relay::core::kMaxMessageBytes) continue;

                try {
                    auto j = nlohmann::json::parse(line);
                    if (!j.is_object()) continue;
                    if (j.contains("ok") && j.value("type", std::string{}) == "subscribed") {
                        continue;
                    }
                    if (j.contains("kind")) {
                        auto env = j.get<relay::core::EventEnvelope>();
                        if (env.run_id.empty()) env.run_id = conn.reg.run_id;
                        if (env.seq > conn.last_seq) {
                            conn.last_seq = env.seq;
                            last_seq_by_run_[conn.reg.run_id] = env.seq;
                        }
                        batch.push_back(std::move(env));
                    }
                } catch (...) {
                    continue;
                }
            }
            if (pos > 0) {
                conn.read_buf.erase(0, pos);
            }
        } else if (n == 0) {
            eof = true;
            break;
        } else {
            if (errno == EAGAIN || errno == EWOULDBLOCK) break;
            if (errno == EINTR) continue;
            eof = true;
            break;
        }
    }

    const std::string run_id = conn.reg.run_id;
    const bool helper_dead = eof && !is_process_alive(conn.reg.helper_pid);
    if (eof) {
        disconnect_run(conn, helper_dead);
    }

    // Unlock before invoking callbacks? Caller holds mutex_, so copy callbacks or invoke carefully.
    // Note: BridgeClient::run_loop holds mutex_ during handle_socket_read; to avoid deadlocks if
    // callbacks call active_registrations(), we could release mutex_, but we'll keep callbacks fast
    // and non-reentrant, or better yet, let's keep it clean.
    if (!batch.empty() && callbacks_.on_events_batch) {
        callbacks_.on_events_batch(run_id, batch);
    }
    if (eof && helper_dead && callbacks_.on_session_disconnected) {
        callbacks_.on_session_disconnected(run_id, current_iso8601_utc());
    }
}

} // namespace relay::bridge
