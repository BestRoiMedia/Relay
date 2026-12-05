#include <relay/core/types.hpp>

#include <algorithm>
#include <cctype>
#include <system_error>

namespace relay::core {

namespace {

std::string safe_string(const nlohmann::json& j, const char* key) {
    auto it = j.find(key);
    if (it != j.end() && it->is_string()) {
        return it->get<std::string>();
    }
    return {};
}

int safe_int(const nlohmann::json& j, const char* key, int fallback) {
    auto it = j.find(key);
    if (it != j.end() && it->is_number_integer()) {
        return it->get<int>();
    }
    return fallback;
}

int64_t safe_int64(const nlohmann::json& j, const char* key, int64_t fallback) {
    auto it = j.find(key);
    if (it != j.end() && it->is_number_integer()) {
        return it->get<int64_t>();
    }
    return fallback;
}

bool safe_bool(const nlohmann::json& j, const char* key, bool fallback) {
    auto it = j.find(key);
    if (it != j.end() && it->is_boolean()) {
        return it->get<bool>();
    }
    return fallback;
}

nlohmann::json sanitize_json_strings(const nlohmann::json& value) {
    if (value.is_string()) {
        return sanitize_untrusted_text(value.get_ref<const std::string&>());
    }
    if (value.is_array()) {
        nlohmann::json arr = nlohmann::json::array();
        for (const auto& item : value) {
            arr.push_back(sanitize_json_strings(item));
        }
        return arr;
    }
    if (value.is_object()) {
        nlohmann::json obj = nlohmann::json::object();
        for (auto it = value.begin(); it != value.end(); ++it) {
            obj[sanitize_untrusted_text(it.key())] = sanitize_json_strings(it.value());
        }
        return obj;
    }
    return value;
}

bool is_path_within_root(const std::filesystem::path& root,
                         const std::filesystem::path& candidate) {
    auto it_root = root.begin();
    auto it_cand = candidate.begin();
    for (; it_root != root.end(); ++it_root, ++it_cand) {
        if (it_cand == candidate.end() || *it_root != *it_cand) {
            return false;
        }
    }
    return true;
}

} // namespace

void to_json(nlohmann::json& j, const ProviderCapabilities& c) {
    j = nlohmann::json{
        {"sourceReferences", c.source_references},
        {"testCounts", c.test_counts},
        {"workerIdentity", c.worker_identity},
        {"parentage", c.parentage},
        {"terminalActivation", c.terminal_activation},
        {"terminalTabAddressing", c.terminal_tab_addressing},
        {"providerName", c.provider_name},
        {"providerVersion", c.provider_version}
    };
}

void from_json(const nlohmann::json& j, ProviderCapabilities& c) {
    if (!j.is_object()) {
        c = ProviderCapabilities{};
        return;
    }
    c.source_references = safe_bool(j, "sourceReferences", false);
    c.test_counts = safe_bool(j, "testCounts", false);
    c.worker_identity = safe_bool(j, "workerIdentity", false);
    c.parentage = safe_bool(j, "parentage", false);
    c.terminal_activation = safe_bool(j, "terminalActivation", false);
    c.terminal_tab_addressing = safe_bool(j, "terminalTabAddressing", false);
    c.provider_name = sanitize_untrusted_text(safe_string(j, "providerName"));
    c.provider_version = sanitize_untrusted_text(safe_string(j, "providerVersion"));
}

void to_json(nlohmann::json& j, const EventEnvelope& e) {
    j = nlohmann::json{
        {"v", e.v},
        {"runId", e.run_id},
        {"eventId", e.event_id},
        {"seq", e.seq},
        {"observedAt", e.observed_at},
        {"source", e.source},
        {"kind", e.kind},
        {"actorId", e.actor_id},
        {"payload", e.payload}
    };
}

void from_json(const nlohmann::json& j, EventEnvelope& e) {
    if (!j.is_object()) {
        e = EventEnvelope{};
        return;
    }
    e.v = safe_int(j, "v", 1);
    e.run_id = sanitize_untrusted_text(safe_string(j, "runId"));
    e.event_id = sanitize_untrusted_text(safe_string(j, "eventId"));
    e.seq = safe_int64(j, "seq", 0);
    e.observed_at = sanitize_untrusted_text(safe_string(j, "observedAt"));
    e.source = sanitize_untrusted_text(safe_string(j, "source"));
    e.kind = sanitize_untrusted_text(safe_string(j, "kind"));
    e.actor_id = sanitize_untrusted_text(safe_string(j, "actorId"));
    auto it = j.find("payload");
    e.payload = (it != j.end() && it->is_object())
        ? sanitize_json_strings(*it)
        : nlohmann::json::object();
}

std::string view_mode_to_string(ViewMode mode) {
    switch (mode) {
        case ViewMode::Editor: return "Editor";
        case ViewMode::Workspace: return "Workspace";
        case ViewMode::Observatory: return "Observatory";
    }
    return "Workspace";
}

std::string session_origin_to_string(SessionOrigin origin) {
    switch (origin) {
        case SessionOrigin::Simulated: return "simulated";
        case SessionOrigin::Live: return "live";
        case SessionOrigin::Instrumented: return "instrumented";
    }
    return "simulated";
}

std::string actor_status_to_string(ActorStatus status) {
    switch (status) {
        case ActorStatus::Idle: return "idle";
        case ActorStatus::Active: return "active";
        case ActorStatus::Queued: return "queued";
        case ActorStatus::Waiting: return "waiting";
        case ActorStatus::Completed: return "completed";
        case ActorStatus::Failed: return "failed";
        case ActorStatus::Disconnected: return "disconnected";
        case ActorStatus::Unknown: return "unknown";
    }
    return "unknown";
}

std::string sanitize_untrusted_text(std::string_view input) {
    std::string out;
    out.reserve(input.size());

    for (size_t i = 0; i < input.size(); ++i) {
        const unsigned char c = static_cast<unsigned char>(input[i]);

        // Strip ESC-based ANSI / OSC / Fe / Fp sequences
        if (c == 0x1B) {
            if (i + 1 >= input.size()) {
                break;
            }
            const unsigned char next = static_cast<unsigned char>(input[i + 1]);
            if (next == '[') {
                // CSI sequence: ESC [ [0x30-0x3F]* [0x20-0x2F]* [0x40-0x7E]
                size_t j = i + 2;
                while (j < input.size()) {
                    const unsigned char b = static_cast<unsigned char>(input[j]);
                    if (b >= 0x40 && b <= 0x7E) {
                        break;
                    }
                    if (b < 0x20 || b > 0x3F) {
                        break;
                    }
                    ++j;
                }
                i = std::min(j, input.size() - 1);
                continue;
            }
            if (next == ']') {
                // OSC sequence: ESC ] ... (BEL or ST = ESC \)
                size_t j = i + 2;
                while (j < input.size()) {
                    const unsigned char b = static_cast<unsigned char>(input[j]);
                    if (b == 0x07) {
                        break;
                    }
                    if (b == 0x1B && j + 1 < input.size() && input[j + 1] == '\\') {
                        ++j;
                        break;
                    }
                    ++j;
                }
                i = std::min(j, input.size() - 1);
                continue;
            }
            // Other 2-byte ESC sequence
            if (next >= 0x40 && next <= 0x7E) {
                ++i;
            }
            continue;
        }

        // Strip C0 control bytes except '\n' and '\t', and strip DEL (0x7F)
        if ((c < 0x20 && c != '\n' && c != '\t') || c == 0x7F) {
            continue;
        }

        out.push_back(static_cast<char>(c));
    }

    return out;
}

std::optional<std::filesystem::path> resolve_safe_project_path(
    const std::filesystem::path& project_root,
    std::string_view relative_path) {
    if (project_root.empty() || relative_path.empty()) {
        return std::nullopt;
    }

    // Reject control characters and backslashes
    for (unsigned char c : relative_path) {
        if (c < 0x20 || c == 0x7F || c == '\\') {
            return std::nullopt;
        }
    }

    std::filesystem::path rel(relative_path);
    if (rel.is_absolute() || rel.has_root_path() || rel.has_root_name() || rel.has_root_directory()) {
        return std::nullopt;
    }

    // Reject any ".." traversal component up front
    for (const auto& part : rel) {
        if (part == "..") {
            return std::nullopt;
        }
    }

    std::error_code ec;
    std::filesystem::path canonical_root = std::filesystem::canonical(project_root, ec);
    if (ec || canonical_root.empty()) {
        return std::nullopt;
    }

    // Walk each component to detect symlinks (including dangling symlinks) escaping root
    std::filesystem::path current = canonical_root;
    for (const auto& part : rel) {
        if (part.empty() || part == ".") {
            continue;
        }
        current /= part;
        std::error_code sym_ec;
        if (std::filesystem::is_symlink(current, sym_ec)) {
            std::filesystem::path target = std::filesystem::read_symlink(current, sym_ec);
            if (sym_ec) {
                return std::nullopt;
            }
            std::filesystem::path resolved_target = target.is_absolute()
                ? target
                : (current.parent_path() / target);
            std::filesystem::path canon_target = std::filesystem::weakly_canonical(resolved_target, sym_ec);
            if (sym_ec || !is_path_within_root(canonical_root, canon_target)) {
                return std::nullopt;
            }
            current = canon_target;
        }
    }

    std::filesystem::path resolved = std::filesystem::weakly_canonical(current, ec);
    if (ec || !is_path_within_root(canonical_root, resolved) || resolved == canonical_root) {
        return std::nullopt;
    }

    return resolved;
}

std::optional<EventEnvelope> parse_ndjson_line(std::string_view line) {
    // Trim leading/trailing ASCII whitespace
    while (!line.empty() && (line.front() == ' ' || line.front() == '\t' ||
                             line.front() == '\r' || line.front() == '\n')) {
        line.remove_prefix(1);
    }
    while (!line.empty() && (line.back() == ' ' || line.back() == '\t' ||
                             line.back() == '\r' || line.back() == '\n')) {
        line.remove_suffix(1);
    }

    if (line.empty() || line.size() > kMaxMessageBytes) {
        return std::nullopt;
    }

    nlohmann::json j = nlohmann::json::parse(line.begin(), line.end(), nullptr, false);
    if (j.is_discarded() || !j.is_object()) {
        return std::nullopt;
    }

    EventEnvelope env;
    from_json(j, env);

    if (env.run_id.empty() || env.event_id.empty() || env.kind.empty()) {
        return std::nullopt;
    }

    return env;
}

} // namespace relay::core
