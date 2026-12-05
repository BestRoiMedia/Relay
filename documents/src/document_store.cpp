#include <relay/documents/document_store.hpp>

#include <nlohmann/json.hpp>

#include <algorithm>
#include <fstream>
#include <system_error>

namespace relay::documents {

std::filesystem::path DocumentStore::canonicalize_path(const std::filesystem::path& path) {
    std::error_code ec;
    auto c = std::filesystem::weakly_canonical(path, ec);
    return ec ? path.lexically_normal() : c;
}

std::shared_ptr<DocumentModel> DocumentStore::create_untitled() {
    auto doc = std::make_shared<DocumentModel>(next_id_++);
    if (untitled_counter_ == 1) {
        doc->set_display_name("Untitled");
    } else {
        doc->set_display_name("Untitled " + std::to_string(untitled_counter_));
    }
    ++untitled_counter_;
    documents_.push_back(doc);
    active_document_id_ = doc->id();
    return doc;
}

OpenDocumentResult DocumentStore::open_file(const std::filesystem::path& path) {
    auto canonical = canonicalize_path(path);
    if (auto existing = find_by_path(canonical)) {
        active_document_id_ = existing->id();
        return {existing, true, {true, LoadError::None, ""}};
    }

    auto doc = std::make_shared<DocumentModel>(next_id_);
    LoadResult res = doc->load_from_disk(canonical);
    if (!res.ok) {
        return {nullptr, false, res};
    }

    ++next_id_;
    documents_.push_back(doc);
    active_document_id_ = doc->id();
    return {doc, false, res};
}

bool DocumentStore::close_document(uint64_t id) {
    auto it = std::find_if(documents_.begin(), documents_.end(),
                           [id](const auto& d) { return d->id() == id; });
    if (it == documents_.end()) {
        return false;
    }

    size_t idx = static_cast<size_t>(std::distance(documents_.begin(), it));
    documents_.erase(it);

    if (active_document_id_ == id) {
        if (documents_.empty()) {
            active_document_id_ = 0;
        } else if (idx < documents_.size()) {
            active_document_id_ = documents_[idx]->id();
        } else {
            active_document_id_ = documents_.back()->id();
        }
    }
    return true;
}

std::shared_ptr<DocumentModel> DocumentStore::find_by_id(uint64_t id) const {
    for (const auto& d : documents_) {
        if (d->id() == id) return d;
    }
    return nullptr;
}

std::shared_ptr<DocumentModel> DocumentStore::find_by_path(const std::filesystem::path& path) const {
    auto canonical = canonicalize_path(path);
    for (const auto& d : documents_) {
        if (d->file_path().has_value() && *d->file_path() == canonical) {
            return d;
        }
    }
    return nullptr;
}

std::shared_ptr<DocumentModel> DocumentStore::active_document() const {
    return find_by_id(active_document_id_);
}

void DocumentStore::set_active_document(uint64_t id) {
    if (find_by_id(id) != nullptr) {
        active_document_id_ = id;
    }
}

bool DocumentStore::has_dirty_documents() const {
    for (const auto& d : documents_) {
        if (d->is_dirty()) return true;
    }
    return false;
}

std::vector<ExternalChangeEvent> DocumentStore::check_all_external_changes() {
    std::vector<ExternalChangeEvent> events;
    for (const auto& d : documents_) {
        auto status = d->check_external_changes();
        if (status != ExternalChangeStatus::None) {
            events.push_back({d->id(), status});
        }
    }
    return events;
}

bool DocumentStore::save_workspace_state(const std::filesystem::path& state_file,
                                          const std::optional<std::filesystem::path>& project_root) const {
    std::error_code ec;
    if (!state_file.parent_path().empty()) {
        std::filesystem::create_directories(state_file.parent_path(), ec);
    }

    nlohmann::json j;
    j["version"] = 1;
    if (project_root.has_value()) {
        j["project_root"] = project_root->string();
    }

    nlohmann::json tabs = nlohmann::json::array();
    std::string active_path;
    for (const auto& doc : documents_) {
        if (!doc->file_path().has_value()) {
            continue;
        }
        nlohmann::json t;
        t["path"] = doc->file_path()->string();
        t["caret_utf16"] = doc->view_state().caret_utf16;
        t["selection_length_utf16"] = doc->view_state().selection_length_utf16;
        t["scroll_x"] = doc->view_state().scroll_x;
        t["scroll_y"] = doc->view_state().scroll_y;
        if (doc->view_state().language_override.has_value()) {
            t["language_override"] = *doc->view_state().language_override;
        }
        tabs.push_back(std::move(t));

        if (doc->id() == active_document_id_) {
            active_path = doc->file_path()->string();
        }
    }
    j["tabs"] = std::move(tabs);
    j["active_path"] = active_path;

    std::ofstream out(state_file, std::ios::trunc);
    if (!out) return false;
    out << j.dump(2);
    return static_cast<bool>(out);
}

bool DocumentStore::load_workspace_state(const std::filesystem::path& state_file,
                                          std::optional<std::filesystem::path>& out_project_root) {
    std::ifstream in(state_file);
    if (!in) return false;

    nlohmann::json j;
    try {
        in >> j;
    } catch (...) {
        return false;
    }

    if (!j.is_object()) return false;
    if (j.contains("project_root") && j["project_root"].is_string()) {
        std::filesystem::path p = j["project_root"].get<std::string>();
        std::error_code ec;
        if (std::filesystem::is_directory(p, ec)) {
            out_project_root = canonicalize_path(p);
        }
    }

    std::string active_path;
    if (j.contains("active_path") && j["active_path"].is_string()) {
        active_path = j["active_path"].get<std::string>();
    }

    if (j.contains("tabs") && j["tabs"].is_array()) {
        for (const auto& t : j["tabs"]) {
            if (!t.is_object() || !t.contains("path") || !t["path"].is_string()) continue;
            auto res = open_file(t["path"].get<std::string>());
            if (res.document) {
                auto& vs = res.document->view_state();
                size_t max_u16 = res.document->utf16_length();
                if (t.contains("caret_utf16") && t["caret_utf16"].is_number_unsigned()) {
                    vs.caret_utf16 = std::min(t["caret_utf16"].get<size_t>(), max_u16);
                }
                if (t.contains("selection_length_utf16") && t["selection_length_utf16"].is_number_unsigned()) {
                    vs.selection_length_utf16 = std::min(t["selection_length_utf16"].get<size_t>(), max_u16 - vs.caret_utf16);
                }
                if (t.contains("scroll_x") && t["scroll_x"].is_number()) {
                    vs.scroll_x = t["scroll_x"].get<double>();
                }
                if (t.contains("scroll_y") && t["scroll_y"].is_number()) {
                    vs.scroll_y = t["scroll_y"].get<double>();
                }
                if (t.contains("language_override") && t["language_override"].is_string()) {
                    vs.language_override = t["language_override"].get<std::string>();
                }
            }
        }
    }

    if (!active_path.empty()) {
        if (auto doc = find_by_path(active_path)) {
            active_document_id_ = doc->id();
        }
    }
    return true;
}

} // namespace relay::documents
