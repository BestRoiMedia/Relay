#pragma once

#include <cstdint>
#include <filesystem>
#include <optional>
#include <string>
#include <vector>
#include <relay/core/types.hpp>

namespace relay::bridge {

struct RunRegistration {
    std::string run_id;
    std::string socket_path;
    std::string journal_path;
    std::string nonce;
    int32_t helper_pid = 0;
    int32_t target_pid = 0;
    std::string project_root;
    std::string terminal_app;
    std::string tty;
    std::string started_at;
    relay::core::SessionOrigin origin = relay::core::SessionOrigin::Live;
    relay::core::ProviderCapabilities capabilities;

    bool operator==(const RunRegistration&) const = default;
};

void to_json(nlohmann::json& j, const RunRegistration& r);
void from_json(const nlohmann::json& j, RunRegistration& r);

std::filesystem::path default_runs_directory();
bool ensure_runs_directory(const std::filesystem::path& dir, std::string* error = nullptr);

std::string generate_nonce_hex();
std::string generate_uuid_v4();
std::string current_iso8601_utc();
std::string make_socket_path(const std::filesystem::path& runs_dir, const std::string& run_id);

bool write_registration_file(const std::filesystem::path& runs_dir,
                             const RunRegistration& reg,
                             std::string* error = nullptr);
std::optional<RunRegistration> read_registration_file(const std::filesystem::path& path);
std::vector<RunRegistration> list_registrations(const std::filesystem::path& runs_dir);

bool is_process_alive(int32_t pid);
bool is_owned_by_current_user(const std::filesystem::path& path);
bool cleanup_stale_registration(const std::filesystem::path& json_path, const RunRegistration& reg);

} // namespace relay::bridge
