#include <cerrno>
#include <cstdlib>
#include <cstring>
#include <filesystem>
#include <fstream>
#include <iostream>
#include <limits.h>
#include <mach-o/dyld.h>
#include <poll.h>
#include <sstream>
#include <string>
#include <unistd.h>
#include <vector>

#include <nlohmann/json.hpp>
#include <relay/bridge/registration.hpp>
#include <relay/bridge/socket_client.hpp>
#include <relay/core/types.hpp>

namespace {

std::filesystem::path current_executable_dir() {
    uint32_t size = 0;
    _NSGetExecutablePath(nullptr, &size);
    std::string buf(size, '\0');
    if (_NSGetExecutablePath(buf.data(), &size) == 0) {
        std::error_code ec;
        auto p = std::filesystem::weakly_canonical(std::filesystem::path(buf.c_str()), ec);
        if (!ec) return p.parent_path();
    }
    return {};
}

std::string find_sibling_binary(const std::string& name) {
    auto dir = current_executable_dir();
    if (!dir.empty()) {
        auto cand = dir / name;
        if (::access(cand.c_str(), X_OK) == 0) {
            return cand.string();
        }
    }
    std::filesystem::path app_helper = std::filesystem::path("/Applications/Relay.app/Contents/Helpers") / name;
    if (::access(app_helper.c_str(), X_OK) == 0) {
        return app_helper.string();
    }
    return name;
}

std::string detect_terminal_app() {
    const char* tp = std::getenv("TERM_PROGRAM");
    if (!tp || tp[0] == '\0') return "Terminal";
    std::string s(tp);
    if (s == "Apple_Terminal") return "Terminal.app";
    if (s == "iTerm.app") return "iTerm2";
    return s;
}

std::string detect_tty() {
    if (::isatty(STDIN_FILENO)) {
        if (const char* t = ::ttyname(STDIN_FILENO)) {
            return std::string(t);
        }
    }
    return {};
}

void print_usage() {
    std::cout << "Usage:\n"
              << "  relay watch [--project <dir>] [--origin live|instrumented] -- <cmd...>\n"
              << "  relay status\n"
              << "  relay hook-install <project-dir>\n"
              << "  relay emit --run <id> --kind <kind> --actor <actor> [--parent <parent>] [--role <role>] [--payload <json>]\n"
              << "  relay shell-setup [command]\n"
              << "  relay shell-remove\n";
}

int cmd_watch(int argc, char** argv) {
    std::string project_root;
    std::string origin = "live";
    int cmd_index = -1;

    for (int i = 2; i < argc; ++i) {
        std::string arg = argv[i];
        if (arg == "--") {
            cmd_index = i + 1;
            break;
        } else if (arg == "--project" && i + 1 < argc) {
            project_root = argv[++i];
        } else if (arg == "--origin" && i + 1 < argc) {
            origin = argv[++i];
        } else {
            std::cerr << "relay watch: unexpected argument before --: " << arg << "\n";
            return 2;
        }
    }

    if (cmd_index < 0 || cmd_index >= argc) {
        std::cerr << "relay watch: missing command after --\n";
        return 2;
    }

    if (project_root.empty()) {
        std::error_code ec;
        project_root = std::filesystem::current_path(ec).string();
    } else {
        std::error_code ec;
        auto canon = std::filesystem::weakly_canonical(project_root, ec);
        if (!ec) project_root = canon.string();
    }

    const std::filesystem::path runs_dir = relay::bridge::default_runs_directory();
    std::string err;
    if (!relay::bridge::ensure_runs_directory(runs_dir, &err)) {
        std::cerr << "relay watch: " << err << "\n";
        return 1;
    }

    const std::string run_id = relay::bridge::generate_uuid_v4();
    const std::string nonce = relay::bridge::generate_nonce_hex();
    const std::string socket_path = relay::bridge::make_socket_path(runs_dir, run_id);
    const std::string journal_path = (runs_dir / (run_id + ".ndjson")).string();
    const std::string terminal_app = detect_terminal_app();
    const std::string tty = detect_tty();
    const std::string helper_bin = find_sibling_binary("relay-helper");
    const pid_t parent_pid = ::getpid();

    int ready_pipe[2] = {-1, -1};
    if (::pipe(ready_pipe) != 0) {
        std::cerr << "relay watch: pipe() failed: " << std::strerror(errno) << "\n";
        return 1;
    }

    pid_t pid = ::fork();
    if (pid < 0) {
        std::cerr << "relay watch: fork() failed: " << std::strerror(errno) << "\n";
        ::close(ready_pipe[0]);
        ::close(ready_pipe[1]);
        return 1;
    }

    if (pid == 0) {
        ::close(ready_pipe[0]);
        (void)::setsid();

        std::string target_pid_str = std::to_string(parent_pid);
        std::string ready_fd_str = std::to_string(ready_pipe[1]);
        std::string runs_dir_str = runs_dir.string();

        std::vector<const char*> helper_args = {
            helper_bin.c_str(),
            "--run-id", run_id.c_str(),
            "--socket", socket_path.c_str(),
            "--journal", journal_path.c_str(),
            "--nonce", nonce.c_str(),
            "--target-pid", target_pid_str.c_str(),
            "--project-root", project_root.c_str(),
            "--terminal", terminal_app.c_str(),
            "--tty", tty.c_str(),
            "--origin", origin.c_str(),
            "--ready-fd", ready_fd_str.c_str(),
            "--runs-dir", runs_dir_str.c_str(),
            nullptr
        };

        ::execvp(helper_bin.c_str(), const_cast<char* const*>(helper_args.data()));
        _exit(127);
    }

    ::close(ready_pipe[1]);
    pollfd pfd{ready_pipe[0], POLLIN, 0};
    if (::poll(&pfd, 1, 2500) > 0) {
        char b = 0;
        (void)::read(ready_pipe[0], &b, 1);
    }
    ::close(ready_pipe[0]);

    ::setenv("RELAY_RUN_ID", run_id.c_str(), 1);
    ::setenv("RELAY_SOCKET_PATH", socket_path.c_str(), 1);
    ::setenv("RELAY_NONCE", nonce.c_str(), 1);
    ::setenv("RELAY_PROJECT_ROOT", project_root.c_str(), 1);

    std::vector<char*> child_argv;
    for (int i = cmd_index; i < argc; ++i) {
        child_argv.push_back(argv[i]);
    }
    child_argv.push_back(nullptr);

    ::execvp(child_argv[0], child_argv.data());
    std::cerr << "relay watch: execvp(" << child_argv[0] << ") failed: " << std::strerror(errno) << "\n";
    return 127;
}

int cmd_status() {
    auto runs_dir = relay::bridge::default_runs_directory();
    auto regs = relay::bridge::list_registrations(runs_dir);
    int active = 0;
    for (const auto& reg : regs) {
        if (!relay::bridge::is_process_alive(reg.helper_pid)) continue;
        ++active;
        std::cout << reg.run_id
                  << "  origin=" << relay::core::session_origin_to_string(reg.origin)
                  << "  helper=" << reg.helper_pid
                  << "  target=" << reg.target_pid
                  << "  terminal=" << reg.terminal_app
                  << "  tty=" << (reg.tty.empty() ? "-" : reg.tty)
                  << "  project=" << reg.project_root
                  << "\n";
    }
    if (active == 0) {
        std::cout << "No active Relay sessions.\n";
    }
    return 0;
}

int cmd_hook_install(int argc, char** argv) {
    if (argc < 3) {
        std::cerr << "Usage: relay hook-install <project-dir>\n";
        return 2;
    }
    std::filesystem::path project_dir(argv[2]);
    std::error_code ec;
    if (!std::filesystem::exists(project_dir, ec) || !std::filesystem::is_directory(project_dir, ec)) {
        std::cerr << "relay hook-install: directory does not exist: " << project_dir << "\n";
        return 1;
    }

    std::filesystem::path agents_dir = project_dir / ".agents";
    std::filesystem::create_directories(agents_dir, ec);
    if (ec) {
        std::cerr << "relay hook-install: failed to create .agents: " << ec.message() << "\n";
        return 1;
    }

    std::filesystem::path hooks_file = agents_dir / "hooks.json";
    nlohmann::json root = nlohmann::json::object();
    if (std::filesystem::exists(hooks_file, ec)) {
        std::ifstream in(hooks_file);
        if (in.is_open()) {
            try {
                auto parsed = nlohmann::json::parse(in);
                if (parsed.is_object()) {
                    root = std::move(parsed);
                }
            } catch (const std::exception& e) {
                std::cerr << "relay hook-install: existing hooks.json is invalid JSON: " << e.what() << "\n";
                return 1;
            }
        }
    }

    const std::string hook_bin = find_sibling_binary("relay-hook");
    root["relay-observer"] = nlohmann::json{
        {"enabled", true},
        {"SessionStart", nlohmann::json::array({
            {{"type", "command"}, {"command", hook_bin}, {"timeout", 5}}
        })},
        {"PreToolUse", nlohmann::json::array({
            {{"matcher", "*"}, {"hooks", nlohmann::json::array({
                {{"type", "command"}, {"command", hook_bin}, {"timeout", 5}}
            })}}
        })},
        {"PostToolUse", nlohmann::json::array({
            {{"matcher", "*"}, {"hooks", nlohmann::json::array({
                {{"type", "command"}, {"command", hook_bin}, {"timeout", 5}}
            })}}
        })},
        {"Stop", nlohmann::json::array({
            {{"type", "command"}, {"command", hook_bin}, {"timeout", 5}}
        })}
    };

    std::ofstream out(hooks_file, std::ios::trunc);
    if (!out.is_open()) {
        std::cerr << "relay hook-install: failed to write " << hooks_file << "\n";
        return 1;
    }
    out << root.dump(2) << "\n";
    std::cout << "Installed relay-observer hook in " << hooks_file << " -> " << hook_bin << "\n";
    return 0;
}

int cmd_emit(int argc, char** argv) {
    std::string run_id;
    std::string kind;
    std::string actor_id;
    std::string parent_id;
    std::string role;
    std::string source = "instrumented";
    std::string payload_str;

    for (int i = 2; i < argc; ++i) {
        std::string arg = argv[i];
        if (arg == "--run" && i + 1 < argc) run_id = argv[++i];
        else if (arg == "--kind" && i + 1 < argc) kind = argv[++i];
        else if (arg == "--actor" && i + 1 < argc) actor_id = argv[++i];
        else if (arg == "--parent" && i + 1 < argc) parent_id = argv[++i];
        else if (arg == "--role" && i + 1 < argc) role = argv[++i];
        else if (arg == "--source" && i + 1 < argc) source = argv[++i];
        else if (arg == "--payload" && i + 1 < argc) payload_str = argv[++i];
    }

    if (run_id.empty() || kind.empty() || actor_id.empty()) {
        std::cerr << "Usage: relay emit --run <id> --kind <kind> --actor <actor> [--parent <parent>] [--role <role>] [--payload <json>]\n";
        return 2;
    }

    std::string socket_path;
    std::string nonce;
    auto reg_path = relay::bridge::default_runs_directory() / (run_id + ".json");
    if (auto reg = relay::bridge::read_registration_file(reg_path)) {
        socket_path = reg->socket_path;
        nonce = reg->nonce;
    } else {
        const char* env_run = std::getenv("RELAY_RUN_ID");
        const char* env_sock = std::getenv("RELAY_SOCKET_PATH");
        const char* env_nonce = std::getenv("RELAY_NONCE");
        if (env_run && env_sock && env_nonce && run_id == env_run) {
            socket_path = env_sock;
            nonce = env_nonce;
        }
    }

    if (socket_path.empty() || nonce.empty()) {
        std::cerr << "relay emit: run not found: " << run_id << "\n";
        return 1;
    }

    nlohmann::json payload = nlohmann::json::object();
    if (!payload_str.empty()) {
        try {
            auto parsed = nlohmann::json::parse(payload_str);
            if (!parsed.is_object()) {
                std::cerr << "relay emit: --payload must be a JSON object\n";
                return 2;
            }
            payload = std::move(parsed);
        } catch (const std::exception& e) {
            std::cerr << "relay emit: invalid --payload JSON: " << e.what() << "\n";
            return 2;
        }
    }
    if (!parent_id.empty()) payload["parentActorId"] = parent_id;
    if (!role.empty()) payload["role"] = role;

    relay::core::EventEnvelope env;
    env.v = 1;
    env.run_id = run_id;
    env.event_id = "emit-" + relay::bridge::generate_uuid_v4();
    env.observed_at = relay::bridge::current_iso8601_utc();
    env.source = source;
    env.kind = kind;
    env.actor_id = actor_id;
    env.payload = std::move(payload);

    auto res = relay::bridge::publish_event_to_socket(socket_path, nonce, env, 500);
    if (!res.ok) {
        std::cerr << "relay emit: failed: " << res.error << "\n";
        return 1;
    }
    std::cout << R"({"ok":true,"seq":)" << res.seq << "}\n";
    return 0;
}

const char* kWrapperStart = "# >>> relay-shell-wrapper >>>";
const char* kWrapperEnd = "# <<< relay-shell-wrapper <<<";

bool is_valid_command_name(const std::string& name) {
    if (name.empty() || name.size() > 64) return false;
    for (unsigned char c : name) {
        if (!(std::isalnum(c) || c == '_' || c == '-')) return false;
    }
    return true;
}

std::filesystem::path zshrc_path() {
    const char* home = std::getenv("HOME");
    std::filesystem::path base = home ? std::filesystem::path(home) : std::filesystem::temp_directory_path();
    return base / ".zshrc";
}

std::string strip_wrapper_block(const std::string& content) {
    std::string result = content;
    const std::pair<const char*, const char*> markers[] = {
        {kWrapperStart, kWrapperEnd},
        {"# >>> relay-clg-wrapper >>>", "# <<< relay-clg-wrapper <<<"}
    };
    for (const auto& [start_m, end_m] : markers) {
        auto start = result.find(start_m);
        if (start == std::string::npos) continue;
        auto end = result.find(end_m, start);
        if (end == std::string::npos) continue;
        end += std::strlen(end_m);
        if (end < result.size() && result[end] == '\n') ++end;
        if (start > 0 && result[start - 1] == '\n') --start;
        result.erase(start, end - start);
    }
    return result;
}

int cmd_shell_setup(int argc, char** argv) {
    std::string target_cmd = "agy";
    if (argc >= 3 && argv[2][0] != '\0') {
        target_cmd = argv[2];
    }
    if (!is_valid_command_name(target_cmd)) {
        std::cerr << "relay shell-setup: invalid command name '" << target_cmd << "'\n";
        return 2;
    }

    const std::filesystem::path zpath = zshrc_path();
    std::string content;
    if (std::filesystem::exists(zpath)) {
        std::ifstream in(zpath);
        std::ostringstream ss;
        ss << in.rdbuf();
        content = strip_wrapper_block(ss.str());
    }

    std::string relay_bin = find_sibling_binary("relay");
    if (relay_bin == "relay") {
        auto dir = current_executable_dir();
        if (!dir.empty()) relay_bin = (dir / "relay").string();
    }

    std::ostringstream block;
    if (!content.empty() && content.back() != '\n') block << "\n";
    block << "\n" << kWrapperStart << "\n"
          << target_cmd << "() {\n"
          << "  local real_bin\n"
          << "  real_bin=\"$(whence -p " << target_cmd << " 2>/dev/null)\"\n"
          << "  if [[ -n \"$real_bin\" && -x \"$real_bin\" ]]; then\n"
          << "    \"" << relay_bin << "\" watch -- \"$real_bin\" \"$@\"\n"
          << "  else\n"
          << "    command " << target_cmd << " \"$@\"\n"
          << "  fi\n"
          << "}\n"
          << kWrapperEnd << "\n";

    std::ofstream out(zpath, std::ios::trunc);
    if (!out.is_open()) {
        std::cerr << "relay shell-setup: failed to write " << zpath << "\n";
        return 1;
    }
    out << content << block.str();
    std::cout << "Configured Relay wrapper for '" << target_cmd << "' in " << zpath << "\n";
    return 0;
}

int cmd_shell_remove() {
    const std::filesystem::path zpath = zshrc_path();
    if (!std::filesystem::exists(zpath)) {
        std::cout << "No " << zpath << " found; nothing to remove.\n";
        return 0;
    }
    std::ifstream in(zpath);
    std::ostringstream ss;
    ss << in.rdbuf();
    std::string original = ss.str();
    std::string updated = strip_wrapper_block(original);
    if (updated == original) {
        std::cout << "Relay shell wrapper was not present in " << zpath << "\n";
        return 0;
    }
    std::ofstream out(zpath, std::ios::trunc);
    if (!out.is_open()) {
        std::cerr << "relay shell-remove: failed to write " << zpath << "\n";
        return 1;
    }
    out << updated;
    std::cout << "Removed Relay shell wrapper from " << zpath << "\n";
    return 0;
}

} // namespace

int main(int argc, char** argv) {
    if (argc < 2) {
        print_usage();
        return 2;
    }
    const std::string sub = argv[1];
    if (sub == "watch") return cmd_watch(argc, argv);
    if (sub == "status") return cmd_status();
    if (sub == "hook-install") return cmd_hook_install(argc, argv);
    if (sub == "emit") return cmd_emit(argc, argv);
    if (sub == "shell-setup") return cmd_shell_setup(argc, argv);
    if (sub == "shell-remove") return cmd_shell_remove();
    if (sub == "--help" || sub == "-h" || sub == "help") {
        print_usage();
        return 0;
    }
    std::cerr << "relay: unknown subcommand '" << sub << "'\n";
    print_usage();
    return 2;
}
