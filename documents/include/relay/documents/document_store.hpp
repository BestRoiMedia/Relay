#pragma once

#include <relay/documents/document_model.hpp>

#include <filesystem>
#include <memory>
#include <optional>
#include <string>
#include <utility>
#include <vector>

namespace relay::documents {

struct OpenDocumentResult {
    std::shared_ptr<DocumentModel> document;
    bool already_open = false;
    LoadResult load_result;
};

struct ExternalChangeEvent {
    uint64_t document_id = 0;
    ExternalChangeStatus status = ExternalChangeStatus::None;
};

class DocumentStore {
public:
    DocumentStore() = default;

    std::shared_ptr<DocumentModel> create_untitled();
    OpenDocumentResult open_file(const std::filesystem::path& path);
    bool close_document(uint64_t id);

    std::shared_ptr<DocumentModel> find_by_id(uint64_t id) const;
    std::shared_ptr<DocumentModel> find_by_path(const std::filesystem::path& path) const;
    std::shared_ptr<DocumentModel> active_document() const;

    void set_active_document(uint64_t id);
    uint64_t active_document_id() const { return active_document_id_; }

    const std::vector<std::shared_ptr<DocumentModel>>& documents() const { return documents_; }
    bool has_dirty_documents() const;

    std::vector<ExternalChangeEvent> check_all_external_changes();

    // Persistence of working context across app relaunches
    bool save_workspace_state(const std::filesystem::path& state_file,
                              const std::optional<std::filesystem::path>& project_root) const;
    bool load_workspace_state(const std::filesystem::path& state_file,
                              std::optional<std::filesystem::path>& out_project_root);

    static std::filesystem::path canonicalize_path(const std::filesystem::path& path);

private:
    uint64_t next_id_ = 1;
    uint64_t untitled_counter_ = 1;
    uint64_t active_document_id_ = 0;
    std::vector<std::shared_ptr<DocumentModel>> documents_;
};

} // namespace relay::documents
