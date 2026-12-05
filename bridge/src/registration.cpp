#include <relay/bridge/registration.hpp>

#include <cerrno>
#include <chrono>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <fcntl.h>
#include <iomanip>
#include <signal.h>
#include <sstream>
#include <sys/stat.h>
#include <sys/un.h>
#include <unistd.h>

namespace relay::bridge {

void to_json(nlohmann::json& j, const RunRegistration& r) {
    j = nlohmann::json{
        {"runId", r.run_id},
        {"socketPath", r.socket_path},
        {"journalPath", r.journal_path},
        {"nonce", r.nonce},
        {"helperPid", r.helper_pid},
        {"targetPid", r.target_pid},
        {"projectRoot", r.project_root},
        {"terminalApp", r.terminal_app},
        {"tty", r.tty},
        {"startedAt", r.started_at},
        {"origin", relay::core::session_origin_to_string(r.origin)},
        {"capabilities", r.capabilities}
    };
}

void from_json(const nlohmann::json& j, RunRegistration& r) {
    r.run_id = j.value("runId", std::string{});
    r.socket_path = j.value("socketPath", std::string{});
    r.journal_path = j.value("journalPath", std::string{});
    r.nonce = j.value("nonce", std::string{});
    r.helper_pid = j.value("helperPid", int32_t{0});
    r.target_pid = j.value("targetPid", int32_t{0});
    r.project_root = j.value("projectRoot", std::string{});
    r.terminal_app = j.value("terminalApp", std::string{});
    r.tty = j.value("tty", std::string{});
    r.started_at = j.value("startedAt", std::string{});
    std::string orig = j.value("origin", std::string("live"));
    if (orig == "simulated") r.origin = relay::core::SessionOrigin::Simulated;
    else if (orig == "instrumented") r.origin = relay::core::SessionOrigin::Instrumented;
    else r.origin = relay::core::SessionOrigin::Live;
    if (j.contains("capabilities") && j["capabilities"].is_object()) {
        r.capabilities = j["capabilities"].get<relay::core::ProviderCapabilities>();
    }
}

std::filesystem::path default_runs_directory() {
    if (const char* override_dir = std::getenv("RELAY_RUNS_DIR"); override_dir && override_dir[0] != '\0') {
        return std::filesystem::path(override_dir);
    }
    const char* home = std::getenv("HOME");
    std::filesystem::path base = home ? std::filesystem::path(home) : std::filesystem::temp_directory_path();
    return base / "Library" / "Application Support" / "Relay" / "runs";
}

bool ensure_runs_directory(const std::filesystem::path& dir, std::string* error) {
    std::error_code ec;
    std::filesystem::create_directories(dir, ec);
    if (ec) {
        if (error) *error = "Failed to create runs directory: " + ec.message();
        return false;
    }
    if (::chmod(dir.c_str(), 0700) != 0) {
        if (error) *error = std::string("chmod 0700 failed: ") + std::strerror(errno);
        return false;
    }
    return true;
}

std::string generate_nonce_hex() {
    uint8_t bytes[16];
    ::arc4random_buf(bytes, sizeof(bytes));
    std::ostringstream oss;
    oss << std::hex << std::setfill('0');
    for (uint8_t b : bytes) {
        oss << std::setw(2) << static_cast<unsigned int>(b);
    }
    return oss.str();
}

std::string generate_uuid_v4() {
    uint8_t b[16];
    ::arc4random_buf(b, sizeof(b));
    b[6] = static_cast<uint8_t>((b[6] & 0x0F) | 0x40);
    b[8] = static_cast<uint8_t>((b[8] & 0x3F) | 0x80);
    char buf[37];
    std::snprintf(buf, sizeof(buf),
                  "%02x%02x%02x%02x-%02x%02x-%02x%02x-%02x%02x-%02x%02x%02x%02x%02x%02x",
                  b[0], b[1], b[2], b[3],
                  b[4], b[5],
                  b[6], b[7],
                  b[8], b[9],
                  b[10], b[11], b[12], b[13], b[14], b[15]);
    return std::string(buf);
}

std::string current_iso8601_utc() {
    using namespace std::chrono;
    const auto now = system_clock::now();
    const auto secs = time_point_cast<seconds>(now);
    const auto ms = duration_cast<milliseconds>(now - secs).count();
    std::time_t tt = system_clock::to_time_t(secs);
    std::tm tm_utc{};
    ::gmtime_r(&tt, &tm_utc);
    char buf[32];
    std::snprintf(buf, sizeof(buf),
                  "%04d-%02d-%02dT%02d:%02d:%02d.%03lldZ",
                  tm_utc.tm_year + 1900, tm_utc.tm_mon + 1, tm_utc.tm_mday,
                  tm_utc.tm_hour, tm_utc.tm_min, tm_utc.tm_sec,
                  static_cast<long long>(ms));
    return std::string(buf);
}

std::string make_socket_path(const std::filesystem::path& runs_dir, const std::string& run_id) {
    std::string short_id = run_id.substr(0, std::min<size_t>(run_id.size(), 8));
    std::filesystem::path candidate = runs_dir / (short_id + ".sock");
    constexpr size_t kMaxSunPath = sizeof(sockaddr_un::sun_path) - 1;
    if (candidate.string().size() <= kMaxSunPath) {
        return candidate.string();
    }
    // Fallback to TMPDIR if RELAY_RUNS_DIR is deeply nested
    std::error_code ec;
    std::filesystem::path tmp_base = std::filesystem::temp_directory_path(ec);
    if (ec || tmp_base.empty()) tmp_base = "/tmp";
    std::filesystem::path fallback = tmp_base / ("r" + std::to_string(::getuid()) + "-" + short_id + ".sock");
    return fallback.string();
}

bool write_registration_file(const std::filesystem::path& runs_dir,
                             const RunRegistration& reg,
                             std::string* error) {
    if (!ensure_runs_directory(runs_dir, error)) {
        return false;
    }
    if (reg.run_id.empty()) {
        if (error) *error = "run_id must not be empty";
        return false;
    }
    std::filesystem::path final_path = runs_dir / (reg.run_id + ".json");
    std::filesystem::path tmp_path = runs_dir / (reg.run_id + ".json.tmp." + std::to_string(::getpid()));

    nlohmann::json j = reg;
    std::string content = j.dump(2) + "\n";

    int fd = ::open(tmp_path.c_str(), O_WRONLY | O_CREAT | O_TRUNC, 0600);
    if (fd < 0) {
        if (error) *error = std::string("Failed to open temp registration file: ") + std::strerror(errno);
        return false;
    }
    (void)::fchmod(fd, 0600);

    size_t written = 0;
    while (written < content.size()) {
        ssize_t n = ::write(fd, content.data() + written, content.size() - written);
        if (n < 0) {
            if (errno == EINTR) continue;
            if (error) *error = std::string("Write failed: ") + std::strerror(errno);
            ::close(fd);
            ::unlink(tmp_path.c_str());
            return false;
        }
        written += static_cast<size_t>(n);
    }
    ::close(fd);

    if (::rename(tmp_path.c_str(), final_path.c_str()) != 0) {
        if (error) *error = std::string("Rename failed: ") + std::strerror(errno);
        ::unlink(tmp_path.c_str());
        return false;
    }
    return true;
}

std::optional<RunRegistration> read_registration_file(const std::filesystem::path& path) {
    int fd = ::open(path.c_str(), O_RDONLY);
    if (fd < 0) return std::nullopt;

    std::string content;
    char buf[4096];
    ssize_t n = 0;
    while ((n = ::read(fd, buf, sizeof(buf))) > 0) {
        content.append(buf, static_cast<size_t>(n));
        if (content.size() > 65536) {
            ::close(fd);
            return std::nullopt;
        }
    }
    ::close(fd);
    if (n < 0 || content.empty()) return std::nullopt;

    try {
        auto j = nlohmann::json::parse(content);
        if (!j.is_object()) return std::nullopt;
        RunRegistration reg = j.get<RunRegistration>();
        if (reg.run_id.empty()) return std::nullopt;
        return reg;
    } catch (...) {
        return std::nullopt;
    }
}

std::vector<RunRegistration> list_registrations(const std::filesystem::path& runs_dir) {
    std::vector<RunRegistration> out;
    std::error_code ec;
    if (!std::filesystem::exists(runs_dir, ec) || !std::filesystem::is_directory(runs_dir, ec)) {
        return out;
    }
    for (const auto& entry : std::filesystem::directory_iterator(runs_dir, ec)) {
        if (!entry.is_regular_file(ec)) continue;
        if (entry.path().extension() != ".json") continue;
        if (auto reg = read_registration_file(entry.path())) {
            out.push_back(std::move(*reg));
        }
    }
    return out;
}

bool is_process_alive(int32_t pid) {
    if (pid <= 0) return false;
    if (::kill(pid, 0) == 0) return true;
    return errno == EPERM;
}

bool is_owned_by_current_user(const std::filesystem::path& path) {
    struct stat st{};
    if (::lstat(path.c_str(), &st) != 0) return false;
    return st.st_uid == ::getuid();
}

bool cleanup_stale_registration(const std::filesystem::path& json_path, const RunRegistration& reg) {
    if (!is_owned_by_current_user(json_path)) return false;
    if (is_process_alive(reg.helper_pid)) return false;

    if (!reg.socket_path.empty()) {
        std::filesystem::path sock_path(reg.socket_path);
        if (is_owned_by_current_user(sock_path)) {
            ::unlink(sock_path.c_str());
        }
    }
    return ::unlink(json_path.c_str()) == 0;
}

} // namespace relay::bridge
