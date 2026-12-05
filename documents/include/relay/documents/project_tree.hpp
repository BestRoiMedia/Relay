#pragma once

#include <filesystem>
#include <set>
#include <string>
#include <string_view>
#include <vector>

namespace relay::documents {

enum class FileBadge {
    Swift,
    Json,
    Markdown,
    Other
};

struct ProjectEntry {
    std::string name;
    std::filesystem::path full_path;
    std::string relative_path;
    bool is_directory = false;
    int depth = 0;
    bool is_expanded = true;
    FileBadge badge = FileBadge::Other;
};

struct QuickOpenMatch {
    ProjectEntry entry;
    int score = 0;
    std::vector<size_t> match_indices;
};

class ProjectTree {
public:
    ProjectTree() = default;

    void open_folder(const std::filesystem::path& root);
    void refresh();
    void clear();

    bool is_open() const { return !root_.empty(); }
    const std::filesystem::path& root() const { return root_; }
    std::string project_name() const;

    std::vector<ProjectEntry> visible_entries() const;
    const std::vector<ProjectEntry>& all_files() const { return all_files_; }

    void toggle_expanded(const std::string& relative_path);
    void set_expanded(const std::string& relative_path, bool expanded);
    bool is_expanded(const std::string& relative_path) const;

    std::vector<QuickOpenMatch> quick_open_search(std::string_view query, size_t max_results = 50) const;

    static FileBadge badge_for_path(const std::filesystem::path& path);

private:
    void scan_directory(const std::filesystem::path& dir, int depth);

    std::filesystem::path root_;
    std::vector<ProjectEntry> all_entries_;
    std::vector<ProjectEntry> all_files_;
    std::set<std::string> collapsed_dirs_;
};

} // namespace relay::documents
