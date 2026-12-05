#include <relay/documents/document_model.hpp>

#include <algorithm>
#include <chrono>
#include <fstream>
#include <random>
#include <sstream>
#include <system_error>
#include <unistd.h>

namespace relay::documents {

namespace {

constexpr size_t kMaxDocumentBytes = 64 * 1024 * 1024; // 64 MiB safety cap

bool read_raw_file(const std::filesystem::path& path, std::string& out, std::string& err) {
    std::error_code ec;
    auto size = std::filesystem::file_size(path, ec);
    if (ec) {
        err = "Failed to stat file: " + ec.message();
        return false;
    }
    if (size > kMaxDocumentBytes) {
        err = "File exceeds 64 MiB size limit.";
        return false;
    }

    std::ifstream in(path, std::ios::binary);
    if (!in) {
        err = "Unable to open file for reading.";
        return false;
    }

    out.resize(size);
    if (size > 0) {
        in.read(out.data(), static_cast<std::streamsize>(size));
        if (!in) {
            err = "Failed while reading file contents.";
            return false;
        }
    }
    return true;
}

std::string make_temp_filename(const std::filesystem::path& target) {
    auto now = std::chrono::steady_clock::now().time_since_epoch().count();
    std::random_device rd;
    uint32_t rnd = rd();
    std::ostringstream oss;
    oss << "." << target.filename().string() << ".relay_tmp_" << ::getpid() << "_" << now << "_" << rnd;
    return oss.str();
}

size_t utf8_codepoint_utf16_units(unsigned char lead, size_t seq_len) {
    (void)lead;
    return seq_len == 4 ? 2 : 1;
}

size_t utf8_seq_length(unsigned char c) {
    if (c < 0x80) return 1;
    if ((c & 0xE0) == 0xC0) return 2;
    if ((c & 0xF0) == 0xE0) return 3;
    if ((c & 0xF8) == 0xF0) return 4;
    return 1;
}

} // namespace

DocumentModel::DocumentModel(uint64_t id) : id_(id) {}

std::string DocumentModel::line_ending_label() const {
    switch (line_ending_) {
        case LineEnding::LF: return "LF";
        case LineEnding::CRLF: return "CRLF";
        case LineEnding::CR: return "CR";
    }
    return "LF";
}

bool DocumentModel::is_valid_utf8_and_non_binary(std::string_view raw_bytes, std::string& error_out) {
    size_t i = 0;
    const size_t n = raw_bytes.size();
    size_t control_count = 0;

    while (i < n) {
        const unsigned char b = static_cast<unsigned char>(raw_bytes[i]);
        if (b == 0) {
            error_out = "Binary file detected (contains NUL byte).";
            return false;
        }
        if (b < 0x80) {
            if (b < 0x20 && b != '\t' && b != '\n' && b != '\r' && b != '\f' && b != '\v') {
                ++control_count;
            }
            ++i;
            continue;
        }

        size_t len = 0;
        uint32_t cp = 0;
        if ((b & 0xE0) == 0xC0) {
            len = 2;
            cp = b & 0x1F;
            if (cp < 0x02) { // overlong
                error_out = "Invalid UTF-8 sequence (overlong 2-byte).";
                return false;
            }
        } else if ((b & 0xF0) == 0xE0) {
            len = 3;
            cp = b & 0x0F;
        } else if ((b & 0xF8) == 0xF0) {
            len = 4;
            cp = b & 0x07;
        } else {
            error_out = "Invalid UTF-8 lead byte.";
            return false;
        }

        if (i + len > n) {
            error_out = "Truncated UTF-8 sequence at end of file.";
            return false;
        }

        for (size_t j = 1; j < len; ++j) {
            unsigned char cont = static_cast<unsigned char>(raw_bytes[i + j]);
            if ((cont & 0xC0) != 0x80) {
                error_out = "Invalid UTF-8 continuation byte.";
                return false;
            }
            cp = (cp << 6) | (cont & 0x3F);
        }

        if ((len == 3 && cp < 0x800) || (len == 4 && cp < 0x10000) ||
            (cp >= 0xD800 && cp <= 0xDFFF) || cp > 0x10FFFF) {
            error_out = "Invalid UTF-8 code point.";
            return false;
        }
        i += len;
    }

    if (n > 0 && control_count * 20 > n) { // >5% control bytes -> likely binary
        error_out = "Binary or unsupported control-byte file detected.";
        return false;
    }
    return true;
}

std::string DocumentModel::normalize_line_endings(std::string_view utf8_no_bom, LineEnding& detected_ending) {
    size_t crlf_count = 0;
    size_t lf_count = 0;
    size_t cr_count = 0;

    std::string out;
    out.reserve(utf8_no_bom.size());

    for (size_t i = 0; i < utf8_no_bom.size(); ++i) {
        char c = utf8_no_bom[i];
        if (c == '\r') {
            if (i + 1 < utf8_no_bom.size() && utf8_no_bom[i + 1] == '\n') {
                ++crlf_count;
                ++i;
            } else {
                ++cr_count;
            }
            out.push_back('\n');
        } else if (c == '\n') {
            ++lf_count;
            out.push_back('\n');
        } else {
            out.push_back(c);
        }
    }

    if (crlf_count >= lf_count && crlf_count >= cr_count && crlf_count > 0) {
        detected_ending = LineEnding::CRLF;
    } else if (cr_count > lf_count && cr_count > crlf_count) {
        detected_ending = LineEnding::CR;
    } else {
        detected_ending = LineEnding::LF;
    }
    return out;
}

std::string DocumentModel::serialize_for_disk(std::string_view normalized_utf8, bool include_bom, LineEnding ending) {
    std::string out;
    out.reserve(normalized_utf8.size() + (include_bom ? 3 : 0) + 64);
    if (include_bom) {
        out.append("\xEF\xBB\xBF", 3);
    }
    if (ending == LineEnding::LF) {
        out.append(normalized_utf8);
        return out;
    }
    for (char c : normalized_utf8) {
        if (c == '\n') {
            if (ending == LineEnding::CRLF) {
                out.append("\r\n", 2);
            } else {
                out.push_back('\r');
            }
        } else {
            out.push_back(c);
        }
    }
    return out;
}

uint64_t DocumentModel::fnv1a_hash(std::string_view bytes) {
    uint64_t hash = 14695981039346656037ULL;
    for (unsigned char c : bytes) {
        hash ^= c;
        hash *= 1099511628211ULL;
    }
    return hash;
}

std::optional<DiskMetadata> DocumentModel::stat_file(const std::filesystem::path& path) {
    std::error_code ec;
    if (!std::filesystem::exists(path, ec) || ec) {
        return std::nullopt;
    }
    auto fsize = std::filesystem::file_size(path, ec);
    if (ec) return std::nullopt;

    auto ftime = std::filesystem::last_write_time(path, ec);
    if (ec) return std::nullopt;

    DiskMetadata meta;
    meta.exists = true;
    meta.size_bytes = fsize;
    meta.mtime_ns = std::chrono::duration_cast<std::chrono::nanoseconds>(ftime.time_since_epoch()).count();

    if (fsize <= kMaxDocumentBytes) {
        std::string raw;
        std::string err;
        if (read_raw_file(path, raw, err)) {
            meta.content_hash = fnv1a_hash(raw);
        }
    }
    return meta;
}

LoadResult DocumentModel::load_from_disk(const std::filesystem::path& path) {
    std::error_code ec;
    if (!std::filesystem::exists(path, ec)) {
        return {false, LoadError::NotFound, "File does not exist: " + path.string()};
    }
    if (std::filesystem::is_directory(path, ec)) {
        return {false, LoadError::IoError, "Path is a directory: " + path.string()};
    }

    auto fsize = std::filesystem::file_size(path, ec);
    if (!ec && fsize > kMaxDocumentBytes) {
        return {false, LoadError::TooLarge, "File exceeds 64 MiB limit."};
    }

    std::string raw;
    std::string io_err;
    if (!read_raw_file(path, raw, io_err)) {
        return {false, LoadError::IoError, io_err};
    }

    std::string utf8_err;
    if (!is_valid_utf8_and_non_binary(raw, utf8_err)) {
        return {false, LoadError::BinaryOrInvalidUtf8, utf8_err};
    }

    bool bom = false;
    std::string_view view(raw);
    if (view.size() >= 3 &&
        static_cast<unsigned char>(view[0]) == 0xEF &&
        static_cast<unsigned char>(view[1]) == 0xBB &&
        static_cast<unsigned char>(view[2]) == 0xBF) {
        bom = true;
        view.remove_prefix(3);
    }

    LineEnding ending = LineEnding::LF;
    std::string normalized = normalize_line_endings(view, ending);

    auto canonical = std::filesystem::weakly_canonical(path, ec);
    file_path_ = ec ? path : canonical;
    display_name_ = file_path_->filename().string();
    utf8_text_ = std::move(normalized);
    has_utf8_bom_ = bom;
    line_ending_ = ending;
    is_dirty_ = false;
    has_external_conflict_ = false;
    conflict_disk_preview_.clear();
    ++edit_revision_;

    if (auto meta = stat_file(*file_path_)) {
        disk_meta_ = *meta;
    } else {
        disk_meta_ = DiskMetadata{true, raw.size(), 0, fnv1a_hash(raw)};
    }

    // Clamp caret safely
    size_t max_u16 = utf16_length();
    if (view_state_.caret_utf16 > max_u16) {
        view_state_.caret_utf16 = max_u16;
        view_state_.selection_length_utf16 = 0;
    } else if (view_state_.caret_utf16 + view_state_.selection_length_utf16 > max_u16) {
        view_state_.selection_length_utf16 = max_u16 - view_state_.caret_utf16;
    }

    return {true, LoadError::None, ""};
}

void DocumentModel::set_text_from_editor(std::string new_utf8_text, bool mark_dirty) {
    if (utf8_text_ != new_utf8_text) {
        utf8_text_ = std::move(new_utf8_text);
        ++edit_revision_;
        if (mark_dirty) {
            is_dirty_ = true;
        }
    }
}

void DocumentModel::set_line_ending(LineEnding ending) {
    if (line_ending_ != ending) {
        line_ending_ = ending;
        is_dirty_ = true;
    }
}

void DocumentModel::set_has_utf8_bom(bool has_bom) {
    if (has_utf8_bom_ != has_bom) {
        has_utf8_bom_ = has_bom;
        is_dirty_ = true;
    }
}

SaveResult DocumentModel::save(bool force_overwrite) {
    if (!file_path_.has_value()) {
        return {false, false, "Untitled document has no destination path; use Save As."};
    }
    return save_as(*file_path_, force_overwrite);
}

SaveResult DocumentModel::save_as(const std::filesystem::path& dest_path, bool force_overwrite) {
    std::error_code ec;
    auto parent = dest_path.parent_path();
    if (!parent.empty() && !std::filesystem::exists(parent, ec)) {
        return {false, false, "Destination directory does not exist: " + parent.string()};
    }

    // Coordinated pre-check when saving back to an existing tracked path
    bool saving_same_file = file_path_.has_value() &&
                            std::filesystem::weakly_canonical(dest_path, ec) == *file_path_;

    if (saving_same_file && !force_overwrite && disk_meta_.exists) {
        auto current_meta = stat_file(*file_path_);
        if (current_meta.has_value() && current_meta->content_hash != disk_meta_.content_hash) {
            has_external_conflict_ = true;
            return {false, true, "File was modified externally on disk since it was loaded."};
        }
    }

    const std::string serialized = serialize_for_disk(utf8_text_, has_utf8_bom_, line_ending_);
    const std::filesystem::path tmp_path = parent / make_temp_filename(dest_path);

    {
        std::ofstream out(tmp_path, std::ios::binary | std::ios::trunc);
        if (!out) {
            return {false, false, "Cannot write to destination (permission denied or read-only)."};
        }
        if (!serialized.empty()) {
            out.write(serialized.data(), static_cast<std::streamsize>(serialized.size()));
            if (!out) {
                out.close();
                std::filesystem::remove(tmp_path, ec);
                return {false, false, "Write failed while writing temporary file; buffer preserved."};
            }
        }
        out.flush();
        if (!out) {
            out.close();
            std::filesystem::remove(tmp_path, ec);
            return {false, false, "Flush failed while writing temporary file; buffer preserved."};
        }
    }

    // Re-check disk metadata immediately before atomic rename to catch external edit races
    if (saving_same_file && !force_overwrite && disk_meta_.exists) {
        auto race_meta = stat_file(*file_path_);
        if (race_meta.has_value() && race_meta->content_hash != disk_meta_.content_hash) {
            std::filesystem::remove(tmp_path, ec);
            has_external_conflict_ = true;
            return {false, true, "External modification detected right before overwrite; buffer preserved."};
        }
    }

    std::filesystem::rename(tmp_path, dest_path, ec);
    if (ec) {
        std::filesystem::remove(tmp_path, ec);
        return {false, false, "Failed to replace destination file: " + ec.message()};
    }

    auto canonical = std::filesystem::weakly_canonical(dest_path, ec);
    file_path_ = ec ? dest_path : canonical;
    display_name_ = file_path_->filename().string();
    is_dirty_ = false;
    has_external_conflict_ = false;
    conflict_disk_preview_.clear();

    if (auto new_meta = stat_file(*file_path_)) {
        disk_meta_ = *new_meta;
    } else {
        disk_meta_.exists = true;
        disk_meta_.size_bytes = serialized.size();
        disk_meta_.content_hash = fnv1a_hash(serialized);
    }

    return {true, false, ""};
}

ExternalChangeStatus DocumentModel::check_external_changes() {
    if (!file_path_.has_value()) {
        return ExternalChangeStatus::None;
    }
    auto current = stat_file(*file_path_);
    if (!current.has_value()) {
        if (disk_meta_.exists) {
            has_external_conflict_ = true;
            return ExternalChangeStatus::MissingOnDisk;
        }
        return ExternalChangeStatus::None;
    }

    if (current->size_bytes == disk_meta_.size_bytes &&
        current->mtime_ns == disk_meta_.mtime_ns &&
        current->content_hash == disk_meta_.content_hash) {
        return ExternalChangeStatus::None;
    }

    if (current->content_hash == disk_meta_.content_hash) {
        // Touched without content change
        disk_meta_ = *current;
        return ExternalChangeStatus::None;
    }

    if (!is_dirty_) {
        auto saved_view = view_state_;
        auto res = load_from_disk(*file_path_);
        if (res.ok) {
            view_state_.scroll_x = saved_view.scroll_x;
            view_state_.scroll_y = saved_view.scroll_y;
            view_state_.language_override = saved_view.language_override;
            size_t max_u16 = utf16_length();
            view_state_.caret_utf16 = std::min(saved_view.caret_utf16, max_u16);
            view_state_.selection_length_utf16 = 0;
            return ExternalChangeStatus::CleanReloaded;
        }
        return ExternalChangeStatus::None;
    }

    has_external_conflict_ = true;
    std::string raw;
    std::string err;
    if (read_raw_file(*file_path_, raw, err)) {
        conflict_disk_preview_ = std::move(raw);
    }
    return ExternalChangeStatus::DirtyConflict;
}

LoadResult DocumentModel::reload_from_disk() {
    if (!file_path_.has_value()) {
        return {false, LoadError::NotFound, "Untitled document cannot be reloaded from disk."};
    }
    return load_from_disk(*file_path_);
}

void DocumentModel::resolve_conflict_keep_mine() {
    has_external_conflict_ = false;
    conflict_disk_preview_.clear();
    if (file_path_.has_value()) {
        if (auto meta = stat_file(*file_path_)) {
            disk_meta_ = *meta;
        }
    }
    is_dirty_ = true;
}

size_t DocumentModel::line_count() const {
    return static_cast<size_t>(std::count(utf8_text_.begin(), utf8_text_.end(), '\n')) + 1;
}

size_t DocumentModel::utf16_length() const {
    size_t u16 = 0;
    size_t i = 0;
    while (i < utf8_text_.size()) {
        size_t len = utf8_seq_length(static_cast<unsigned char>(utf8_text_[i]));
        u16 += utf8_codepoint_utf16_units(static_cast<unsigned char>(utf8_text_[i]), len);
        i += std::min(len, utf8_text_.size() - i);
    }
    return u16;
}

LineCol DocumentModel::line_col_for_utf16_offset(size_t utf16_offset) const {
    size_t line = 1;
    size_t col = 1;
    size_t u16 = 0;
    size_t i = 0;
    while (i < utf8_text_.size() && u16 < utf16_offset) {
        unsigned char c = static_cast<unsigned char>(utf8_text_[i]);
        if (c == '\n') {
            ++line;
            col = 1;
            ++u16;
            ++i;
            continue;
        }
        size_t len = utf8_seq_length(c);
        size_t units = utf8_codepoint_utf16_units(c, len);
        u16 += units;
        col += units;
        i += std::min(len, utf8_text_.size() - i);
    }
    return {line, col};
}

size_t DocumentModel::utf16_offset_for_line_col(size_t line_1based, size_t col_1based) const {
    size_t cur_line = 1;
    size_t cur_col = 1;
    size_t u16 = 0;
    size_t i = 0;

    while (i < utf8_text_.size()) {
        if (cur_line > line_1based) break;
        if (cur_line == line_1based && cur_col >= col_1based) break;

        unsigned char c = static_cast<unsigned char>(utf8_text_[i]);
        if (c == '\n') {
            if (cur_line == line_1based) {
                break; // end of target line
            }
            ++cur_line;
            cur_col = 1;
            ++u16;
            ++i;
            continue;
        }
        size_t len = utf8_seq_length(c);
        size_t units = utf8_codepoint_utf16_units(c, len);
        u16 += units;
        cur_col += units;
        i += std::min(len, utf8_text_.size() - i);
    }
    return u16;
}

} // namespace relay::documents
