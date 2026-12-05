#pragma once

#include <cstdint>
#include <filesystem>
#include <optional>
#include <string>
#include <string_view>

namespace relay::documents {

enum class LineEnding {
    LF,
    CRLF,
    CR
};

struct EditorViewState {
    size_t caret_utf16 = 0;
    size_t selection_length_utf16 = 0;
    double scroll_x = 0.0;
    double scroll_y = 0.0;
    std::optional<std::string> language_override;
};

struct DiskMetadata {
    bool exists = false;
    uint64_t size_bytes = 0;
    int64_t mtime_ns = 0;
    uint64_t content_hash = 0;

    bool operator==(const DiskMetadata&) const = default;
};

enum class ExternalChangeStatus {
    None,
    CleanReloaded,
    DirtyConflict,
    MissingOnDisk
};

enum class LoadError {
    None,
    NotFound,
    IoError,
    BinaryOrInvalidUtf8,
    TooLarge
};

struct LoadResult {
    bool ok = false;
    LoadError error = LoadError::None;
    std::string message;
};

struct SaveResult {
    bool ok = false;
    bool conflict_detected = false;
    std::string message;
};

struct LineCol {
    size_t line = 1; // 1-based
    size_t col = 1;  // 1-based (UTF-16 code units on the line)
};

class DocumentModel {
public:
    explicit DocumentModel(uint64_t id);

    uint64_t id() const { return id_; }
    const std::optional<std::filesystem::path>& file_path() const { return file_path_; }
    void set_display_name(std::string name) { display_name_ = std::move(name); }
    const std::string& display_name() const { return display_name_; }

    // Normalized UTF-8 text (always uses '\n' internally for TextKit 2 & Tree-sitter).
    const std::string& utf8_text() const { return utf8_text_; }
    bool has_utf8_bom() const { return has_utf8_bom_; }
    LineEnding line_ending() const { return line_ending_; }
    std::string line_ending_label() const;

    uint64_t edit_revision() const { return edit_revision_; }
    bool is_dirty() const { return is_dirty_; }
    bool has_external_conflict() const { return has_external_conflict_; }
    const std::string& conflict_disk_preview() const { return conflict_disk_preview_; }
    const DiskMetadata& disk_metadata() const { return disk_meta_; }

    EditorViewState& view_state() { return view_state_; }
    const EditorViewState& view_state() const { return view_state_; }

    // Validation and encoding helpers
    static bool is_valid_utf8_and_non_binary(std::string_view raw_bytes, std::string& error_out);
    static std::string normalize_line_endings(std::string_view utf8_no_bom, LineEnding& detected_ending);
    static std::string serialize_for_disk(std::string_view normalized_utf8, bool include_bom, LineEnding ending);
    static uint64_t fnv1a_hash(std::string_view bytes);
    static std::optional<DiskMetadata> stat_file(const std::filesystem::path& path);

    // File lifecycle
    LoadResult load_from_disk(const std::filesystem::path& path);
    void set_text_from_editor(std::string new_utf8_text, bool mark_dirty = true);
    void set_line_ending(LineEnding ending);
    void set_has_utf8_bom(bool has_bom);

    SaveResult save(bool force_overwrite = false);
    SaveResult save_as(const std::filesystem::path& dest_path, bool force_overwrite = false);

    ExternalChangeStatus check_external_changes();
    LoadResult reload_from_disk();
    void resolve_conflict_keep_mine();

    // Line / UTF-16 helpers
    size_t line_count() const;
    LineCol line_col_for_utf16_offset(size_t utf16_offset) const;
    size_t utf16_offset_for_line_col(size_t line_1based, size_t col_1based) const;
    size_t utf16_length() const;

private:
    uint64_t id_ = 0;
    std::optional<std::filesystem::path> file_path_;
    std::string display_name_ = "Untitled";
    std::string utf8_text_;
    bool has_utf8_bom_ = false;
    LineEnding line_ending_ = LineEnding::LF;
    uint64_t edit_revision_ = 0;
    bool is_dirty_ = false;
    bool has_external_conflict_ = false;
    std::string conflict_disk_preview_;
    DiskMetadata disk_meta_;
    EditorViewState view_state_;
};

} // namespace relay::documents
