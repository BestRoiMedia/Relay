#include <relay/documents/project_tree.hpp>

#include <algorithm>
#include <cctype>
#include <system_error>

namespace relay::documents {

namespace {

constexpr int kMaxScanDepth = 12;
constexpr size_t kMaxIndexedEntries = 25000;
constexpr size_t kAutoCollapseThreshold = 60;

bool should_skip_entry(std::string_view name) {
    return name == ".git" ||
           name == "build" ||
           name == ".build" ||
           name == "dist" ||
           name == ".next" ||
           name == ".nuxt" ||
           name == ".vercel" ||
           name == ".turbo" ||
           name == ".cache" ||
           name == ".DS_Store" ||
           name == "node_modules" ||
           name == ".swiftpm" ||
           name == ".venv" ||
           name == "venv" ||
           name == "__pycache__" ||
           name == "DerivedData" ||
           name == "target" ||
           name == "Pods" ||
           name == ".gradle" ||
           name == "Intermediate" ||
           name == "Binaries" ||
           name == "Saved" ||
           name == "Library" ||
           name == "Temp";
}

std::string to_lower_ascii(std::string_view sv) {
    std::string out;
    out.reserve(sv.size());
    for (unsigned char c : sv) {
        out.push_back(static_cast<char>(std::tolower(c)));
    }
    return out;
}

} // namespace

FileBadge ProjectTree::badge_for_path(const std::filesystem::path& path) {
    std::string ext = to_lower_ascii(path.extension().string());
    if (ext == ".swift") return FileBadge::Swift;
    if (ext == ".json" || ext == ".ndjson" || ext == ".jsonl") return FileBadge::Json;
    if (ext == ".md" || ext == ".markdown") return FileBadge::Markdown;
    return FileBadge::Other;
}

void ProjectTree::open_folder(const std::filesystem::path& root) {
    std::error_code ec;
    auto canonical = std::filesystem::weakly_canonical(root, ec);
    root_ = ec ? root : canonical;
    collapsed_dirs_.clear();
    refresh();
    // Collapse directories on large projects so the sidebar stays clean and scannable
    if (all_entries_.size() > kAutoCollapseThreshold) {
        for (const auto& entry : all_entries_) {
            if (entry.is_directory) {
                collapsed_dirs_.insert(entry.relative_path);
            }
        }
    }
}

void ProjectTree::clear() {
    root_.clear();
    all_entries_.clear();
    all_files_.clear();
    collapsed_dirs_.clear();
}

void ProjectTree::refresh() {
    all_entries_.clear();
    all_files_.clear();
    if (root_.empty()) return;

    std::error_code ec;
    if (!std::filesystem::is_directory(root_, ec)) return;
    scan_directory(root_, 0);
}

std::string ProjectTree::project_name() const {
    if (root_.empty()) return "";
    auto name = root_.filename().string();
    return name.empty() ? root_.string() : name;
}

void ProjectTree::scan_directory(const std::filesystem::path& dir, int depth) {
    if (depth > kMaxScanDepth || all_entries_.size() >= kMaxIndexedEntries) {
        return;
    }

    std::error_code ec;
    std::vector<std::filesystem::directory_entry> dirs;
    std::vector<std::filesystem::directory_entry> files;

    std::filesystem::directory_iterator it(dir, std::filesystem::directory_options::skip_permission_denied, ec);
    if (ec) return;

    for (const auto& entry : it) {
        if (all_entries_.size() + dirs.size() + files.size() >= kMaxIndexedEntries) {
            break;
        }
        std::string name = entry.path().filename().string();
        if (should_skip_entry(name)) continue;

        std::error_code st_ec;
        auto status = entry.symlink_status(st_ec);
        if (st_ec) continue;
        if (std::filesystem::is_symlink(status)) {
            // Avoid following directory symlinks (prevents infinite cycles)
            continue;
        }
        if (std::filesystem::is_directory(status)) {
            dirs.push_back(entry);
        } else if (std::filesystem::is_regular_file(status)) {
            files.push_back(entry);
        }
    }

    auto by_name = [](const auto& a, const auto& b) {
        return to_lower_ascii(a.path().filename().string()) < to_lower_ascii(b.path().filename().string());
    };
    std::sort(dirs.begin(), dirs.end(), by_name);
    std::sort(files.begin(), files.end(), by_name);

    for (const auto& d : dirs) {
        if (all_entries_.size() >= kMaxIndexedEntries) break;
        auto rel = std::filesystem::relative(d.path(), root_, ec).generic_string();
        ProjectEntry item;
        item.name = d.path().filename().string();
        item.full_path = d.path();
        item.relative_path = rel;
        item.is_directory = true;
        item.depth = depth;
        item.is_expanded = (collapsed_dirs_.find(rel) == collapsed_dirs_.end());
        all_entries_.push_back(item);
        scan_directory(d.path(), depth + 1);
    }

    for (const auto& f : files) {
        if (all_entries_.size() >= kMaxIndexedEntries) break;
        auto rel = std::filesystem::relative(f.path(), root_, ec).generic_string();
        ProjectEntry item;
        item.name = f.path().filename().string();
        item.full_path = f.path();
        item.relative_path = rel;
        item.is_directory = false;
        item.depth = depth;
        item.badge = badge_for_path(f.path());
        all_entries_.push_back(item);
        all_files_.push_back(item);
    }
}

std::vector<ProjectEntry> ProjectTree::visible_entries() const {
    std::vector<ProjectEntry> out;
    out.reserve(std::min<size_t>(all_entries_.size(), 256));

    int hidden_below_depth = -1;
    for (const auto& entry : all_entries_) {
        if (hidden_below_depth >= 0) {
            if (entry.depth > hidden_below_depth) {
                continue;
            }
            hidden_below_depth = -1;
        }

        ProjectEntry copy = entry;
        if (copy.is_directory) {
            copy.is_expanded = (collapsed_dirs_.find(copy.relative_path) == collapsed_dirs_.end());
            if (!copy.is_expanded) {
                hidden_below_depth = copy.depth;
            }
        }
        out.push_back(std::move(copy));
    }
    return out;
}

void ProjectTree::toggle_expanded(const std::string& relative_path) {
    if (is_expanded(relative_path)) {
        collapsed_dirs_.insert(relative_path);
    } else {
        collapsed_dirs_.erase(relative_path);
    }
}

void ProjectTree::set_expanded(const std::string& relative_path, bool expanded) {
    if (expanded) {
        collapsed_dirs_.erase(relative_path);
    } else {
        collapsed_dirs_.insert(relative_path);
    }
}

bool ProjectTree::is_expanded(const std::string& relative_path) const {
    return collapsed_dirs_.find(relative_path) == collapsed_dirs_.end();
}

std::vector<QuickOpenMatch> ProjectTree::quick_open_search(std::string_view query, size_t max_results) const {
    std::vector<QuickOpenMatch> matches;
    if (query.empty()) {
        for (const auto& file : all_files_) {
            matches.push_back({file, 0, {}});
            if (matches.size() >= max_results) break;
        }
        return matches;
    }

    std::string q = to_lower_ascii(query);

    for (const auto& file : all_files_) {
        std::string target = to_lower_ascii(file.relative_path);
        std::vector<size_t> indices;
        indices.reserve(q.size());

        size_t qi = 0;
        int score = 0;
        size_t prev_match = std::string::npos;

        for (size_t ti = 0; ti < target.size() && qi < q.size(); ++ti) {
            if (target[ti] == q[qi]) {
                indices.push_back(ti);
                int bonus = 10;
                if (prev_match != std::string::npos && ti == prev_match + 1) {
                    bonus += 15; // consecutive match
                }
                if (ti == 0 || target[ti - 1] == '/' || target[ti - 1] == '_' || target[ti - 1] == '.' ||
                    (std::isupper(static_cast<unsigned char>(file.relative_path[ti])) != 0)) {
                    bonus += 12; // word/path boundary
                }
                auto slash = file.relative_path.rfind('/');
                if (slash == std::string::npos || ti > slash) {
                    bonus += 8;
                }
                score += bonus;
                prev_match = ti;
                ++qi;
            }
        }

        if (qi == q.size()) {
            score -= static_cast<int>(target.size() / 4);
            matches.push_back({file, score, std::move(indices)});
        }
    }

    std::sort(matches.begin(), matches.end(), [](const auto& a, const auto& b) {
        if (a.score != b.score) return a.score > b.score;
        return a.entry.relative_path < b.entry.relative_path;
    });

    if (matches.size() > max_results) {
        matches.resize(max_results);
    }
    return matches;
}

} // namespace relay::documents
