#include <cerrno>
#include <chrono>
#include <csignal>
#include <cstdlib>
#include <cstring>
#include <fcntl.h>
#include <iostream>
#include <string>
#include <sys/event.h>
#include <thread>
#include <unistd.h>

#include <relay/bridge/journal.hpp>
#include <relay/bridge/registration.hpp>
#include <relay/bridge/socket_server.hpp>
#include <relay/core/types.hpp>

namespace {

volatile sig_atomic_t g_stop_requested = 0;

void handle_signal(int) {
    g_stop_requested = 1;
}

std::string get_arg(int argc, char** argv, const std::string& flag) {
    for (int i = 1; i + 1 < argc; ++i) {
        if (flag == argv[i]) {
            return argv[i + 1];
        }
    }
    return {};
}

} // namespace

int main(int argc, char** argv) {
    std::signal(SIGPIPE, SIG_IGN);
    std::signal(SIGTERM, handle_signal);
    std::signal(SIGINT, handle_signal);

    const std::string run_id = get_arg(argc, argv, "--run-id");
    const std::string socket_path = get_arg(argc, argv, "--socket");
    const std::string journal_path = get_arg(argc, argv, "--journal");
    const std::string nonce = get_arg(argc, argv, "--nonce");
    const std::string target_pid_str = get_arg(argc, argv, "--target-pid");
    const std::string project_root = get_arg(argc, argv, "--project-root");
    const std::string terminal_app = get_arg(argc, argv, "--terminal");
    const std::string tty = get_arg(argc, argv, "--tty");
    const std::string origin_str = get_arg(argc, argv, "--origin");
    const std::string ready_fd_str = get_arg(argc, argv, "--ready-fd");
    const std::string runs_dir_str = get_arg(argc, argv, "--runs-dir");

    if (run_id.empty() || socket_path.empty() || journal_path.empty() || nonce.empty()) {
        std::cerr << "relay-helper: missing required arguments\n";
        return 2;
    }

    int32_t target_pid = target_pid_str.empty() ? 0 : static_cast<int32_t>(std::stoi(target_pid_str));
    int ready_fd = ready_fd_str.empty() ? -1 : std::stoi(ready_fd_str);

    std::filesystem::path runs_dir = runs_dir_str.empty()
        ? relay::bridge::default_runs_directory()
        : std::filesystem::path(runs_dir_str);

    std::string err;
    if (!relay::bridge::ensure_runs_directory(runs_dir, &err)) {
        std::cerr << "relay-helper: " << err << "\n";
        return 1;
    }

    relay::bridge::EventJournal journal(journal_path);
    if (!journal.open_or_load(&err)) {
        std::cerr << "relay-helper: " << err << "\n";
        return 1;
    }

    relay::bridge::BridgeServer server(socket_path, nonce, journal);
    if (!server.start(&err)) {
        std::cerr << "relay-helper: " << err << "\n";
        return 1;
    }

    relay::bridge::RunRegistration reg;
    reg.run_id = run_id;
    reg.socket_path = socket_path;
    reg.journal_path = journal_path;
    reg.nonce = nonce;
    reg.helper_pid = ::getpid();
    reg.target_pid = target_pid;
    reg.project_root = project_root;
    reg.terminal_app = terminal_app;
    reg.tty = tty;
    reg.started_at = relay::bridge::current_iso8601_utc();
    reg.origin = (origin_str == "instrumented")
        ? relay::core::SessionOrigin::Instrumented
        : relay::core::SessionOrigin::Live;
    reg.capabilities.provider_name = "agy";
    reg.capabilities.source_references = true;
    reg.capabilities.worker_identity = true;
    reg.capabilities.parentage = true;
    reg.capabilities.terminal_activation = true;
    reg.capabilities.terminal_tab_addressing = false;

    if (!relay::bridge::write_registration_file(runs_dir, reg, &err)) {
        std::cerr << "relay-helper: " << err << "\n";
        server.stop();
        return 1;
    }

    // Emit initial session.started event
    {
        relay::core::EventEnvelope started;
        started.v = 1;
        started.run_id = run_id;
        started.event_id = "start-" + run_id;
        started.observed_at = reg.started_at;
        started.source = "bridge";
        started.kind = "session.started";
        started.actor_id = "coordinator";
        started.payload = nlohmann::json{
            {"projectRoot", project_root},
            {"terminalApp", terminal_app},
            {"tty", tty}
        };
        server.publish_local(std::move(started));
    }

    // Signal readiness to parent relay watch process
    if (ready_fd >= 0) {
        char ok = 1;
        (void)::write(ready_fd, &ok, 1);
        ::close(ready_fd);
    }

    // Detach stdio to /dev/null if not already
    int devnull = ::open("/dev/null", O_RDWR);
    if (devnull >= 0) {
        ::dup2(devnull, STDIN_FILENO);
        ::dup2(devnull, STDOUT_FILENO);
        ::dup2(devnull, STDERR_FILENO);
        if (devnull > STDERR_FILENO) ::close(devnull);
    }

    // Monitor target_pid exit via kqueue EVFILT_PROC (NOTE_EXIT)
    if (target_pid > 0) {
        bool watched_via_kqueue = false;
        int kq = ::kqueue();
        if (kq >= 0) {
            struct kevent kev{};
            EV_SET(&kev, static_cast<uintptr_t>(target_pid), EVFILT_PROC,
                   EV_ADD | EV_ONESHOT, NOTE_EXIT, 0, nullptr);
            if (::kevent(kq, &kev, 1, nullptr, 0, nullptr) == 0) {
                watched_via_kqueue = true;
                while (!g_stop_requested) {
                    struct kevent out{};
                    struct timespec ts{1, 0};
                    int nev = ::kevent(kq, nullptr, 0, &out, 1, &ts);
                    if (nev > 0) {
                        break;
                    }
                    if (nev < 0 && errno != EINTR) {
                        break;
                    }
                    if (!relay::bridge::is_process_alive(target_pid)) {
                        break;
                    }
                }
            }
            ::close(kq);
        }
        if (!watched_via_kqueue) {
            while (!g_stop_requested && relay::bridge::is_process_alive(target_pid)) {
                std::this_thread::sleep_for(std::chrono::milliseconds(200));
            }
        }
    } else {
        while (!g_stop_requested) {
            std::this_thread::sleep_for(std::chrono::milliseconds(500));
        }
    }

    // Target exited or helper signaled: emit session.disconnected (never claim task completion)
    {
        relay::core::EventEnvelope disc;
        disc.v = 1;
        disc.run_id = run_id;
        disc.event_id = "disc-" + run_id;
        disc.observed_at = relay::bridge::current_iso8601_utc();
        disc.source = "bridge";
        disc.kind = "session.disconnected";
        disc.actor_id = "coordinator";
        disc.payload = nlohmann::json{
            {"reason", g_stop_requested ? "helper_stopped" : "process_exited"}
        };
        server.publish_local(std::move(disc));
    }

    // Brief flush window for connected BridgeClients before closing socket
    std::this_thread::sleep_for(std::chrono::milliseconds(100));

    server.stop();
    std::error_code ec;
    std::filesystem::remove(runs_dir / (run_id + ".json"), ec);
    return 0;
}
