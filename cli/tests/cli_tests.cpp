#undef NDEBUG
#include <cassert>
#include <chrono>
#include <cstdlib>
#include <filesystem>
#include <fstream>
#include <iostream>
#include <sstream>
#include <string>
#include <sys/wait.h>
#include <thread>
#include <unistd.h>
#include <vector>

#include <nlohmann/json.hpp>
#include <relay/bridge/registration.hpp>

namespace {

struct TempEnv {
    std::filesystem::path root;
    std::filesystem::path runs_dir;
    std::filesystem::path home_dir;

    explicit TempEnv(const std::string& name) {
        root = std::filesystem::temp_directory_path() / ("relay_cli_test_" + name + "_" + std::to_string(::getpid()));
        std::filesystem::remove_all(root);
        runs_dir = root / "runs";
        home_dir = root / "home";
        std::filesystem::create_directories(runs_dir);
        std::filesystem::create_directories(home_dir);
        ::setenv("RELAY_RUNS_DIR", runs_dir.c_str(), 1);
    }

    ~TempEnv() {
        std::error_code ec;
        std::filesystem::remove_all(root, ec);
    }
};

struct CmdResult {
    int exit_code = -1;
    std::string stdout_str;
};

CmdResult run_shell(const std::string& cmd) {
    CmdResult res;
    FILE* pipe = ::popen(cmd.c_str(), "r");
    assert(pipe != nullptr);
    char buf[4096];
    while (std::fgets(buf, sizeof(buf), pipe) != nullptr) {
        res.stdout_str += buf;
    }
    int status = ::pclose(pipe);
    if (WIFEXITED(status)) {
        res.exit_code = WEXITSTATUS(status);
    } else if (WIFSIGNALED(status)) {
        res.exit_code = 128 + WTERMSIG(status);
    }
    return res;
}

std::filesystem::path cli_bin_dir() {
    // Passed via RELAY_CLI_BIN_DIR or relative to current executable
    if (const char* d = std::getenv("RELAY_CLI_BIN_DIR"); d && d[0] != '\0') {
        return std::filesystem::path(d);
    }
    return std::filesystem::current_path();
}

void test_watch_exit_code_and_output() {
    TempEnv env("watch");
    auto relay_bin = cli_bin_dir() / "relay";

    std::string cmd = "\"" + relay_bin.string() + "\" watch --project \"" + env.root.string() +
                      "\" -- /bin/sh -c 'echo hello-relay; exit 42'";
    auto res = run_shell(cmd);
    assert(res.exit_code == 42);
    assert(res.stdout_str.find("hello-relay") != std::string::npos);

    // Wait briefly for helper to exit after target exited
    std::this_thread::sleep_for(std::chrono::milliseconds(250));
    std::cout << "[PASS] test_watch_exit_code_and_output\n";
}

void test_concurrent_sessions_distinct_ids() {
    TempEnv env("concurrent");
    auto relay_bin = cli_bin_dir() / "relay";
    auto f1 = env.root / "run1.txt";
    auto f2 = env.root / "run2.txt";

    std::string c1 = "\"" + relay_bin.string() + "\" watch --project \"" + env.root.string() +
                     "\" -- /bin/sh -c 'echo $RELAY_RUN_ID > \"" + f1.string() + "\"; sleep 0.4'";
    std::string c2 = "\"" + relay_bin.string() + "\" watch --project \"" + env.root.string() +
                     "\" -- /bin/sh -c 'echo $RELAY_RUN_ID > \"" + f2.string() + "\"; sleep 0.4'";

    std::thread t1([&] { auto r = run_shell(c1); assert(r.exit_code == 0); });
    std::thread t2([&] { auto r = run_shell(c2); assert(r.exit_code == 0); });
    t1.join();
    t2.join();

    std::ifstream in1(f1), in2(f2);
    std::string id1, id2;
    std::getline(in1, id1);
    std::getline(in2, id2);
    assert(!id1.empty() && !id2.empty() && id1 != id2);

    std::this_thread::sleep_for(std::chrono::milliseconds(250));
    std::cout << "[PASS] test_concurrent_sessions_distinct_ids\n";
}

void test_hook_neutral_absent_and_present() {
    TempEnv env("hook");
    auto relay_bin = cli_bin_dir() / "relay";
    auto hook_bin = cli_bin_dir() / "relay-hook";

    // 1. Helper absent: PreToolUse must return {"decision":"ask"}, PostToolUse & Stop must return {}
    {
        auto r_pre = run_shell(
            "env -u RELAY_SOCKET_PATH -u RELAY_NONCE /bin/sh -c '"
            "printf \"%s\" \"{\\\"hookEventName\\\":\\\"PreToolUse\\\",\\\"toolCall\\\":{\\\"id\\\":\\\"c1\\\",\\\"name\\\":\\\"read_file\\\"}}\" | "
            "\"" + hook_bin.string() + "\"'");
        assert(r_pre.exit_code == 0);
        auto j = nlohmann::json::parse(r_pre.stdout_str);
        assert(j["decision"] == "ask");

        auto r_post = run_shell(
            "env -u RELAY_SOCKET_PATH -u RELAY_NONCE /bin/sh -c '"
            "printf \"%s\" \"{\\\"hookEventName\\\":\\\"PostToolUse\\\",\\\"toolCall\\\":{\\\"id\\\":\\\"c1\\\",\\\"name\\\":\\\"read_file\\\"}}\" | "
            "\"" + hook_bin.string() + "\"'");
        assert(r_post.exit_code == 0);
        auto jp = nlohmann::json::parse(r_post.stdout_str);
        assert(jp.is_object() && jp.empty());
    }

    // 2. Helper present: verify allowlisted metadata & secret exclusion in journal
    {
        auto proj = env.root / "proj";
        std::filesystem::create_directories(proj / "Sources");
        {
            std::ofstream sf(proj / "Sources" / "App.swift");
            sf << "print(1)\n";
        }
        std::string payload =
            "{\"hookEventName\":\"PostToolUse\",\"conversationId\":\"conv-1\","
            "\"rootConversationId\":\"conv-1\",\"cwd\":\"" + proj.string() + "\","
            "\"lastUserInput\":\"SECRET_PROMPT_DO_NOT_LEAK\","
            "\"result\":\"SECRET_RESULT_DO_NOT_LEAK\","
            "\"toolCall\":{\"id\":\"c99\",\"name\":\"read_file\","
            "\"args\":{\"Path\":\"" + (proj / "Sources" / "App.swift").string() + "\",\"Prompt\":\"SECRET_ARG\"}}}";

        auto payload_file = env.root / "hook_in.json";
        {
            std::ofstream pf(payload_file);
            pf << payload;
        }

        auto journal_copy = env.root / "captured.ndjson";
        std::string cmd = "\"" + relay_bin.string() + "\" watch --project \"" + proj.string() +
                          "\" -- /bin/sh -c '\"" + hook_bin.string() + "\" < \"" + payload_file.string() +
                          "\" && sleep 0.2 && cp \"" + env.runs_dir.string() + "\"/*.ndjson \"" +
                          journal_copy.string() + "\"'";
        auto res = run_shell(cmd);
        assert(res.exit_code == 0);
        assert(res.stdout_str.find("{}") != std::string::npos);

        std::ifstream jin(journal_copy);
        std::string all((std::istreambuf_iterator<char>(jin)), std::istreambuf_iterator<char>());
        if (all.find("Sources/App.swift") == std::string::npos) {
            std::cerr << "captured.ndjson content:\n" << all << "\n";
        }
        assert(all.find("Sources/App.swift") != std::string::npos);
        assert(all.find("SECRET_PROMPT_DO_NOT_LEAK") == std::string::npos);
        assert(all.find("SECRET_RESULT_DO_NOT_LEAK") == std::string::npos);
        assert(all.find("SECRET_ARG") == std::string::npos);
    }

    std::this_thread::sleep_for(std::chrono::milliseconds(250));
    std::cout << "[PASS] test_hook_neutral_absent_and_present\n";
}

void test_emit_and_hook_install_and_shell_setup() {
    TempEnv env("misc");
    auto relay_bin = cli_bin_dir() / "relay";

    // 1. relay hook-install preserves existing hooks
    auto proj = env.root / "proj";
    std::filesystem::create_directories(proj / ".agents");
    {
        std::ofstream hf(proj / ".agents" / "hooks.json");
        hf << R"({"user-custom":{"enabled":true}})" << "\n";
    }
    auto r_inst = run_shell("\"" + relay_bin.string() + "\" hook-install \"" + proj.string() + "\"");
    assert(r_inst.exit_code == 0);
    {
        std::ifstream hf(proj / ".agents" / "hooks.json");
        auto j = nlohmann::json::parse(hf);
        assert(j.contains("user-custom"));
        assert(j.contains("relay-observer"));
        assert(j["relay-observer"]["PreToolUse"][0]["matcher"] == "*");
    }

    // 2. relay shell-setup & shell-remove round-trip in temp HOME
    {
        std::ofstream zf(env.home_dir / ".zshrc");
        zf << "export FOO=bar\n";
    }
    auto r_setup = run_shell("HOME=\"" + env.home_dir.string() + "\" \"" + relay_bin.string() + "\" shell-setup agy");
    assert(r_setup.exit_code == 0);
    {
        std::ifstream zf(env.home_dir / ".zshrc");
        std::string s((std::istreambuf_iterator<char>(zf)), std::istreambuf_iterator<char>());
        assert(s.find("export FOO=bar") != std::string::npos);
        assert(s.find("relay-shell-wrapper") != std::string::npos);
        assert(s.find("whence -p agy") != std::string::npos);
    }
    auto r_rem = run_shell("HOME=\"" + env.home_dir.string() + "\" \"" + relay_bin.string() + "\" shell-remove");
    assert(r_rem.exit_code == 0);
    {
        std::ifstream zf(env.home_dir / ".zshrc");
        std::string s((std::istreambuf_iterator<char>(zf)), std::istreambuf_iterator<char>());
        assert(s.find("export FOO=bar") != std::string::npos);
        assert(s.find("relay-shell-wrapper") == std::string::npos);
    }

    // 3. relay emit coordinator + 2 workers
    auto journal_copy = env.root / "emit.ndjson";
    std::string emit_cmd =
        "\"" + relay_bin.string() + "\" watch --origin instrumented --project \"" + proj.string() +
        "\" -- /bin/sh -c '"
        "\"" + relay_bin.string() + "\" emit --run \"$RELAY_RUN_ID\" --kind agent.assigned --actor builder --parent coordinator --role Builder --payload \"{\\\"file\\\":\\\"Sources/App.swift\\\"}\" && "
        "\"" + relay_bin.string() + "\" emit --run \"$RELAY_RUN_ID\" --kind agent.assigned --actor verifier --parent coordinator --role Verifier && "
        "sleep 0.15 && cp \"$RELAY_RUNS_DIR\"/*.ndjson \"" + journal_copy.string() + "\"'";
    auto r_emit = run_shell(emit_cmd);
    assert(r_emit.exit_code == 0);
    {
        std::ifstream jin(journal_copy);
        std::string s((std::istreambuf_iterator<char>(jin)), std::istreambuf_iterator<char>());
        assert(s.find("\"actorId\":\"builder\"") != std::string::npos);
        assert(s.find("\"actorId\":\"verifier\"") != std::string::npos);
        assert(s.find("\"parentActorId\":\"coordinator\"") != std::string::npos);
        assert(s.find("\"source\":\"instrumented\"") != std::string::npos);
    }

    std::this_thread::sleep_for(std::chrono::milliseconds(250));
    std::cout << "[PASS] test_emit_and_hook_install_and_shell_setup\n";
}

} // namespace

int main() {
    test_watch_exit_code_and_output();
    test_concurrent_sessions_distinct_ids();
    test_hook_neutral_absent_and_present();
    test_emit_and_hook_install_and_shell_setup();
    return 0;
}
