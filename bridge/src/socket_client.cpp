#include <relay/bridge/socket_client.hpp>

#include <cerrno>
#include <chrono>
#include <cstring>
#include <fcntl.h>
#include <poll.h>
#include <sys/socket.h>
#include <sys/un.h>
#include <unistd.h>

namespace relay::bridge {

namespace {

int remaining_ms(std::chrono::steady_clock::time_point deadline) {
    auto now = std::chrono::steady_clock::now();
    if (now >= deadline) return 0;
    return static_cast<int>(
        std::chrono::duration_cast<std::chrono::milliseconds>(deadline - now).count());
}

} // namespace

PublishResult publish_event_to_socket(const std::string& socket_path,
                                      const std::string& nonce,
                                      const relay::core::EventEnvelope& event,
                                      int timeout_ms) {
    PublishResult res;
    if (socket_path.empty() || nonce.empty()) {
        res.error = "missing socket_path or nonce";
        return res;
    }

    const auto deadline = std::chrono::steady_clock::now() +
                          std::chrono::milliseconds(timeout_ms > 0 ? timeout_ms : 150);

    int fd = ::socket(AF_UNIX, SOCK_STREAM, 0);
    if (fd < 0) {
        res.error = std::string("socket() failed: ") + std::strerror(errno);
        return res;
    }

    int one = 1;
    ::setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, sizeof(one));
    int flags = ::fcntl(fd, F_GETFL, 0);
    if (flags >= 0) {
        ::fcntl(fd, F_SETFL, flags | O_NONBLOCK);
    }

    sockaddr_un addr{};
    addr.sun_family = AF_UNIX;
    if (socket_path.size() >= sizeof(addr.sun_path)) {
        res.error = "socket path too long";
        ::close(fd);
        return res;
    }
    std::memcpy(addr.sun_path, socket_path.c_str(), socket_path.size() + 1);

    int rc = ::connect(fd, reinterpret_cast<sockaddr*>(&addr), sizeof(addr));
    if (rc < 0) {
        if (errno != EINPROGRESS) {
            res.error = std::string("connect() failed: ") + std::strerror(errno);
            ::close(fd);
            return res;
        }
        pollfd pfd{fd, POLLOUT, 0};
        int rem = remaining_ms(deadline);
        int prc = ::poll(&pfd, 1, rem);
        if (prc <= 0) {
            res.error = "connect timeout";
            ::close(fd);
            return res;
        }
        int so_err = 0;
        socklen_t err_len = sizeof(so_err);
        if (::getsockopt(fd, SOL_SOCKET, SO_ERROR, &so_err, &err_len) != 0 || so_err != 0) {
            res.error = std::string("connect() error: ") + std::strerror(so_err);
            ::close(fd);
            return res;
        }
    }

    uid_t euid = static_cast<uid_t>(-1);
    gid_t egid = static_cast<gid_t>(-1);
    if (::getpeereid(fd, &euid, &egid) != 0 || euid != ::getuid()) {
        res.error = "peer credential mismatch";
        ::close(fd);
        return res;
    }

    nlohmann::json frame{
        {"type", "publish"},
        {"nonce", nonce},
        {"event", event}
    };
    std::string wire = frame.dump() + "\n";
    if (wire.size() > relay::core::kMaxMessageBytes) {
        res.error = "frame exceeds 64 KiB cap";
        ::close(fd);
        return res;
    }

    size_t sent = 0;
    while (sent < wire.size()) {
        ssize_t n = ::write(fd, wire.data() + sent, wire.size() - sent);
        if (n > 0) {
            sent += static_cast<size_t>(n);
        } else if (n < 0 && (errno == EAGAIN || errno == EWOULDBLOCK)) {
            int rem = remaining_ms(deadline);
            if (rem <= 0) {
                res.error = "write timeout";
                ::close(fd);
                return res;
            }
            pollfd pfd{fd, POLLOUT, 0};
            if (::poll(&pfd, 1, rem) <= 0) {
                res.error = "write timeout";
                ::close(fd);
                return res;
            }
        } else if (n < 0 && errno == EINTR) {
            continue;
        } else {
            res.error = std::string("write failed: ") + std::strerror(errno);
            ::close(fd);
            return res;
        }
    }

    std::string reply;
    char buf[1024];
    while (true) {
        auto nl = reply.find('\n');
        if (nl != std::string::npos) {
            reply.resize(nl);
            break;
        }
        int rem = remaining_ms(deadline);
        if (rem <= 0) {
            res.error = "ack timeout";
            ::close(fd);
            return res;
        }
        pollfd pfd{fd, POLLIN, 0};
        if (::poll(&pfd, 1, rem) <= 0) {
            res.error = "ack timeout";
            ::close(fd);
            return res;
        }
        ssize_t n = ::read(fd, buf, sizeof(buf));
        if (n > 0) {
            reply.append(buf, static_cast<size_t>(n));
            if (reply.size() > 16384) break;
        } else if (n == 0) {
            break;
        } else if (errno != EAGAIN && errno != EWOULDBLOCK && errno != EINTR) {
            break;
        }
    }

    ::close(fd);

    if (reply.empty()) {
        res.error = "empty reply";
        return res;
    }
    try {
        auto j = nlohmann::json::parse(reply);
        res.ok = j.value("ok", false);
        res.seq = j.value("seq", int64_t{0});
        res.deduplicated = j.value("deduplicated", false);
        if (!res.ok) {
            res.error = j.value("error", std::string("rejected"));
        }
    } catch (...) {
        res.error = "invalid reply json";
    }
    return res;
}

} // namespace relay::bridge
