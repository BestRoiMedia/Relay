#include <relay/bridge/workspace_observer.hpp>

#include <algorithm>
#include <cctype>
#include <cstdio>
#include <ctime>
#include <libproc.h>
#include <sys/proc_info.h>
#include <sys/stat.h>
#include <sys/types.h>
#include <unistd.h>
#include <unordered_map>

namespace relay::bridge {

namespace {

std::string to_lower_ascii(std::string_view s) {
    std::string out(s);
    for (char& c : out) {
        c = static_cast<char>(std::tolower(static_cast<unsigned char>(c)));
    }
    return out;
}

std::string format_epoch_iso8601_local(int64_t sec) {
    if (sec <= 0) return {};
    std::time_t tt = static_cast<std::time_t>(sec);
    std::tm local_tm{};
    localtime_r(&tt, &local_tm);
    char buf[40];
    std::snprintf(buf, sizeof(buf), "%04d-%02d-%02dT%02d:%02d:%02d",
                  local_tm.tm_year + 1900, local_tm.tm_mon + 1, local_tm.tm_mday,
                  local_tm.tm_hour, local_tm.tm_min, local_tm.tm_sec);
    return std::string(buf);
}

bool is_trivial_shell_child(std::string_view base) {
    return base == "sh" || base == "zsh" || base == "bash" || base == "fish" ||
           base == "login" || base == "cat" || base == "sleep" || base == "ps";
}

} // namespace

std::optional<DetectedAgentIdentity> classify_agent_executable(std::string_view executable_path) {
    if (executable_path.empty()) return std::nullopt;

    std::filesystem::path p(executable_path);
    std::string base = to_lower_ascii(p.filename().string());
    std::string full_lower = to_lower_ascii(executable_path);

    // Exclude crashpad handlers, updaters, chrome native hosts, and Relay itself
    if (full_lower.find("crashpad") != std::string::npos ||
        full_lower.find("updater") != std::string::npos ||
        full_lower.find("chrome-native-host") != std::string::npos ||
        full_lower.find("relay.app") != std::string::npos ||
        base == "relay" || base == "relay-helper" || base == "relay-hook") {
        return std::nullopt;
    }

    if (base == "agy") return DetectedAgentIdentity{"agy", "Antigravity"};
    if (base == "claude") return DetectedAgentIdentity{"claude", "Claude Code"};
    if (base == "codex") return DetectedAgentIdentity{"codex", "Codex"};
    if (base == "gemini") return DetectedAgentIdentity{"gemini", "Gemini CLI"};
    if (base == "aider") return DetectedAgentIdentity{"aider", "Aider"};
    if (base == "opencode") return DetectedAgentIdentity{"opencode", "OpenCode"};
    if (base == "goose") return DetectedAgentIdentity{"goose", "Goose"};
    if (base == "amp") return DetectedAgentIdentity{"amp", "Amp"};
    if (base == "cline") return DetectedAgentIdentity{"cline", "Cline"};
    if (base == "kiro-cli" || base == "kiro") return DetectedAgentIdentity{"kiro", "Kiro"};

    return std::nullopt;
}

std::string decode_darwin_tty_name(int32_t tdev) {
    if (tdev <= 0) return {};
    const int maj = major(static_cast<dev_t>(tdev));
    const int min_num = minor(static_cast<dev_t>(tdev));
    if (maj == 16 && min_num >= 0 && min_num < 1000) {
        char buf[32];
        std::snprintf(buf, sizeof(buf), "ttys%03d", min_num);
        std::string dev_path = std::string("/dev/") + buf;
        struct stat st{};
        if (::stat(dev_path.c_str(), &st) == 0) {
            return std::string(buf);
        }
    }
    return {};
}

bool is_path_within_project(const std::filesystem::path& candidate,
                            const std::filesystem::path& project_root) {
    if (candidate.empty() || project_root.empty()) return false;
    std::error_code ec1, ec2;
    auto canon_cand = std::filesystem::weakly_canonical(candidate, ec1);
    auto canon_root = std::filesystem::weakly_canonical(project_root, ec2);
    if (ec1 || ec2 || canon_cand.empty() || canon_root.empty()) return false;

    auto root_it = canon_root.begin();
    auto cand_it = canon_cand.begin();
    for (; root_it != canon_root.end(); ++root_it, ++cand_it) {
        if (cand_it == canon_cand.end() || *root_it != *cand_it) {
            return false;
        }
    }
    return true;
}

bool is_ignored_workspace_relpath(std::string_view relative_path) {
    if (relative_path.empty()) return true;
    std::filesystem::path p(relative_path);
    for (const auto& part : p) {
        std::string s = part.string();
        if (s == ".git" || s == "build" || s == ".build" || s == "dist" ||
            s == ".next" || s == ".nuxt" || s == ".vercel" || s == ".turbo" || s == ".cache" ||
            s == "node_modules" || s == ".DS_Store" || s == ".Trash" || s == ".swiftpm" ||
            s == "DerivedData" || s == "target" || s == "Pods" || s == ".gradle" ||
            s == "__pycache__" || s == ".venv" || s == "venv" ||
            s == "Intermediate" || s == "Binaries" || s == "Saved" || s == "Temp") {
            return true;
        }
        if (s.rfind(".relay-", 0) == 0 || s.rfind(".#", 0) == 0) {
            return true;
        }
    }
    std::string fname = p.filename().string();
    if (!fname.empty() && (fname.back() == '~' || fname.ends_with(".swp") || fname.ends_with(".tmp"))) {
        return true;
    }
    return false;
}

std::vector<DetectedAgentProcess> scan_agents_in_project(const std::filesystem::path& project_root) {
    std::vector<DetectedAgentProcess> result;
    if (project_root.empty()) return result;

    std::error_code root_ec;
    auto canon_root = std::filesystem::weakly_canonical(project_root, root_ec);
    if (root_ec || !std::filesystem::is_directory(canon_root, root_ec)) {
        return result;
    }

    int bytes_needed = proc_listallpids(nullptr, 0);
    if (bytes_needed <= 0) return result;

    std::vector<pid_t> pids(static_cast<size_t>(bytes_needed) + 64, 0);
    int count = proc_listallpids(pids.data(), static_cast<int>(pids.size() * sizeof(pid_t)));
    if (count <= 0) return result;
    pids.resize(static_cast<size_t>(count));

    const uid_t my_uid = ::getuid();
    const pid_t my_pid = ::getpid();

    struct BasicProc {
        pid_t pid = 0;
        pid_t ppid = 0;
        int32_t tdev = 0;
        int64_t start_sec = 0;
        std::string path;
    };

    std::vector<BasicProc> user_procs;
    user_procs.reserve(256);

    for (pid_t pid : pids) {
        if (pid <= 1 || pid == my_pid) continue;
        struct proc_bsdinfo bsd{};
        if (proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &bsd, sizeof(bsd)) != sizeof(bsd)) {
            continue;
        }
        if (bsd.pbi_uid != my_uid) continue;

        char pathbuf[PROC_PIDPATHINFO_MAXSIZE];
        std::string exec_path;
        if (proc_pidpath(pid, pathbuf, sizeof(pathbuf)) > 0) {
            exec_path = pathbuf;
        } else {
            exec_path = bsd.pbi_name;
        }

        user_procs.push_back(BasicProc{
            pid,
            static_cast<pid_t>(bsd.pbi_ppid),
            static_cast<int32_t>(bsd.e_tdev),
            static_cast<int64_t>(bsd.pbi_start_tvsec),
            std::move(exec_path)
        });
    }

    std::unordered_map<pid_t, size_t> agent_index_by_pid;

    for (const auto& up : user_procs) {
        auto id = classify_agent_executable(up.path);
        if (!id.has_value()) continue;

        struct proc_vnodepathinfo vpi{};
        if (proc_pidinfo(up.pid, PROC_PIDVNODEPATHINFO, 0, &vpi, sizeof(vpi)) != sizeof(vpi)) {
            continue;
        }
        std::string cwd = vpi.pvi_cdir.vip_path;
        if (cwd.empty()) continue;

        bool matches = is_path_within_project(cwd, canon_root);
        if (!matches) {
            // Also match if agent was launched in a parent workspace folder (deeper than $HOME)
            const char* home = std::getenv("HOME");
            std::filesystem::path home_p = home ? std::filesystem::path(home) : std::filesystem::path("/");
            if (is_path_within_project(canon_root, cwd) &&
                !is_path_within_project(home_p, cwd)) {
                matches = true;
            }
        }
        if (!matches) {
            continue;
        }

        DetectedAgentProcess dap;
        dap.pid = static_cast<int32_t>(up.pid);
        dap.ppid = static_cast<int32_t>(up.ppid);
        dap.agent_key = id->key;
        dap.display_name = id->display_name;
        dap.executable_path = up.path;
        dap.cwd = cwd;
        dap.tty = decode_darwin_tty_name(up.tdev);
        dap.started_at = format_epoch_iso8601_local(up.start_sec);

        agent_index_by_pid[up.pid] = result.size();
        result.push_back(std::move(dap));
    }

    // Attach direct child worker/command processes (e.g., cmake, clang++, git, swift, npm)
    for (const auto& up : user_procs) {
        auto it = agent_index_by_pid.find(up.ppid);
        if (it == agent_index_by_pid.end()) continue;
        // Skip if child is itself a tracked agent
        if (agent_index_by_pid.contains(up.pid)) continue;

        std::string cmd = std::filesystem::path(up.path).filename().string();
        if (cmd.empty() || is_trivial_shell_child(to_lower_ascii(cmd))) continue;

        result[it->second].children.push_back(DetectedChildProcess{
            static_cast<int32_t>(up.pid),
            std::move(cmd),
            format_epoch_iso8601_local(up.start_sec)
        });
    }

    // Deterministic order by start time then PID
    std::sort(result.begin(), result.end(), [](const DetectedAgentProcess& a, const DetectedAgentProcess& b) {
        if (a.started_at != b.started_at) return a.started_at < b.started_at;
        return a.pid < b.pid;
    });

    return result;
}

} // namespace relay::bridge
