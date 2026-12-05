#pragma once

#include <cstdint>
#include <filesystem>
#include <optional>
#include <string>
#include <string_view>
#include <vector>

namespace relay::bridge {

struct DetectedAgentIdentity {
    std::string key;          // e.g. "agy", "claude", "codex"
    std::string display_name; // e.g. "Antigravity", "Claude Code", "Codex"
};

struct DetectedChildProcess {
    int32_t pid = 0;
    std::string command;      // Basename of child executable (e.g. "cmake", "git")
    std::string started_at;   // ISO-8601 UTC
};

struct DetectedAgentProcess {
    int32_t pid = 0;
    int32_t ppid = 0;
    std::string agent_key;
    std::string display_name;
    std::string executable_path;
    std::string cwd;
    std::string tty;          // e.g. "ttys000" or empty if detached
    std::string started_at;   // ISO-8601 UTC
    std::vector<DetectedChildProcess> children;
};

std::optional<DetectedAgentIdentity> classify_agent_executable(std::string_view executable_path);
std::string decode_darwin_tty_name(int32_t tdev);
bool is_path_within_project(const std::filesystem::path& candidate,
                            const std::filesystem::path& project_root);
bool is_ignored_workspace_relpath(std::string_view relative_path);

// Scans current user's running processes for AI coding agents working inside project_root.
std::vector<DetectedAgentProcess> scan_agents_in_project(const std::filesystem::path& project_root);

} // namespace relay::bridge
