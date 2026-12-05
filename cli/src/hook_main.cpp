#include <cstdlib>
#include <filesystem>
#include <iostream>
#include <string>

#include <nlohmann/json.hpp>
#include <relay/bridge/registration.hpp>
#include <relay/bridge/socket_client.hpp>
#include <relay/core/types.hpp>

namespace {

std::string env_or_empty(const char* name) {
    const char* val = std::getenv(name);
    return val ? std::string(val) : std::string{};
}

std::string extract_relative_file(const nlohmann::json& input, const std::filesystem::path& project_root) {
    if (project_root.empty()) return {};
    if (!input.contains("toolCall") || !input["toolCall"].is_object()) return {};
    const auto& tc = input["toolCall"];
    if (!tc.contains("args") || !tc["args"].is_object()) return {};
    const auto& args = tc["args"];

    std::string raw_path;
    for (const char* key : {"Path", "path", "TargetFile", "file", "FilePath"}) {
        if (args.contains(key) && args[key].is_string()) {
            raw_path = args[key].get<std::string>();
            break;
        }
    }
    if (raw_path.empty()) return {};

    std::error_code ec;
    std::filesystem::path cand(raw_path);
    std::filesystem::path rel;
    if (cand.is_absolute()) {
        std::filesystem::path canon_root = std::filesystem::weakly_canonical(project_root, ec);
        std::filesystem::path canon_cand = std::filesystem::weakly_canonical(cand, ec);
        if (ec || canon_root.empty()) return {};
        auto it_r = canon_root.begin();
        auto it_c = canon_cand.begin();
        while (it_r != canon_root.end() && it_c != canon_cand.end() && *it_r == *it_c) {
            ++it_r;
            ++it_c;
        }
        if (it_r != canon_root.end()) return {};
        rel = canon_cand.lexically_relative(canon_root);
    } else {
        rel = cand;
    }

    auto resolved = relay::core::resolve_safe_project_path(project_root, rel.string());
    if (!resolved.has_value()) return {};
    return relay::core::sanitize_untrusted_text(rel.lexically_normal().string());
}

void emit_neutral_response(const std::string& hook_event_name) {
    if (hook_event_name == "PreToolUse") {
        // agy 1.5.25 denies tool calls if PreToolUse returns {}; {"decision":"ask"} defers to active policy.
        std::cout << R"({"decision":"ask"})" << "\n";
    } else {
        std::cout << "{}\n";
    }
}

} // namespace

int main() {
    std::ios::sync_with_stdio(false);
    std::cin.tie(nullptr);

    std::string raw;
    raw.reserve(4096);
    char buf[4096];
    while (std::cin.read(buf, sizeof(buf)) || std::cin.gcount() > 0) {
        raw.append(buf, static_cast<size_t>(std::cin.gcount()));
        if (raw.size() >= 262144) break;
    }

    nlohmann::json input;
    try {
        if (!raw.empty()) {
            input = nlohmann::json::parse(raw);
        }
    } catch (...) {
        std::cout << "{}\n";
        return 0;
    }

    if (!input.is_object()) {
        std::cout << "{}\n";
        return 0;
    }

    const std::string hook_event = input.value("hookEventName", std::string{});
    const std::string socket_path = env_or_empty("RELAY_SOCKET_PATH");
    const std::string nonce = env_or_empty("RELAY_NONCE");

    if (!socket_path.empty() && !nonce.empty()) {
        std::string run_id = env_or_empty("RELAY_RUN_ID");
        const std::string conv_id = input.value("conversationId", std::string{});
        const std::string root_conv_id = input.value("rootConversationId", std::string{});
        if (run_id.empty()) run_id = conv_id;

        std::string project_root = env_or_empty("RELAY_PROJECT_ROOT");
        if (input.contains("cwd") && input["cwd"].is_string()) {
            std::string cwd = input["cwd"].get<std::string>();
            if (!cwd.empty()) project_root = cwd;
        } else if (project_root.empty() && input.contains("workspacePaths") &&
                   input["workspacePaths"].is_array() && !input["workspacePaths"].empty() &&
                   input["workspacePaths"][0].is_string()) {
            project_root = input["workspacePaths"][0].get<std::string>();
        }

        relay::core::EventEnvelope env;
        env.v = 1;
        env.run_id = run_id;
        env.observed_at = relay::bridge::current_iso8601_utc();
        env.source = "hook";

        if (!conv_id.empty() && !root_conv_id.empty() && conv_id != root_conv_id) {
            env.actor_id = conv_id;
        } else {
            env.actor_id = "coordinator";
        }

        nlohmann::json payload = nlohmann::json::object();
        if (!conv_id.empty() && !root_conv_id.empty() && conv_id != root_conv_id) {
            payload["parentActorId"] = "coordinator";
            payload["conversationId"] = conv_id;
            payload["rootConversationId"] = root_conv_id;
        }

        if (hook_event == "SessionStart") {
            env.kind = "session.started";
            env.event_id = "hook-start-" + (conv_id.empty() ? relay::bridge::generate_uuid_v4() : conv_id);
            if (!project_root.empty()) {
                payload["projectRoot"] = relay::core::sanitize_untrusted_text(project_root);
            }
            if (input.contains("modelName") && input["modelName"].is_string()) {
                payload["model"] = relay::core::sanitize_untrusted_text(input["modelName"].get<std::string>());
            }
        } else if (hook_event == "PreToolUse" || hook_event == "PostToolUse") {
            std::string call_id;
            std::string tool_name;
            if (input.contains("toolCall") && input["toolCall"].is_object()) {
                const auto& tc = input["toolCall"];
                call_id = tc.value("id", std::string{});
                tool_name = relay::core::sanitize_untrusted_text(tc.value("name", std::string{}));
            }
            if (!tool_name.empty()) payload["tool"] = tool_name;
            if (!call_id.empty()) payload["callId"] = call_id;
            if (input.contains("stepIdx") && input["stepIdx"].is_number_integer()) {
                payload["stepIdx"] = input["stepIdx"].get<int64_t>();
            }
            std::string rel_file = extract_relative_file(input, project_root);
            if (!rel_file.empty()) {
                payload["file"] = rel_file;
            }

            if (hook_event == "PreToolUse") {
                env.kind = "tool.requested";
                env.event_id = !call_id.empty() ? (call_id + ":pre") : relay::bridge::generate_uuid_v4();
            } else {
                std::string err_str = input.value("error", std::string{});
                if (!err_str.empty()) {
                    env.kind = "tool.failed";
                    payload["error"] = relay::core::sanitize_untrusted_text(err_str);
                } else {
                    env.kind = "tool.completed";
                }
                env.event_id = !call_id.empty() ? (call_id + ":post") : relay::bridge::generate_uuid_v4();
            }
        } else if (hook_event == "Stop") {
            env.kind = "agent.update";
            env.event_id = "hook-stop-" + relay::bridge::generate_uuid_v4();
            payload["terminationReason"] = relay::core::sanitize_untrusted_text(
                input.value("terminationReason", std::string{}));
            payload["fullyIdle"] = input.value("fullyIdle", false);
            payload["continuationActive"] = input.value("continuationActive", false);
            payload["executionNum"] = input.value("executionNum", 0);
        } else {
            env.kind = "hook.unknown";
            env.event_id = "hook-ev-" + relay::bridge::generate_uuid_v4();
            payload["hookEventName"] = relay::core::sanitize_untrusted_text(hook_event);
        }

        env.payload = std::move(payload);
        (void)relay::bridge::publish_event_to_socket(socket_path, nonce, env, 150);
    }

    emit_neutral_response(hook_event);
    return 0;
}
