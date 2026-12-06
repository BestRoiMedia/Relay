#include <relay/documents/document_model.hpp>
#include <relay/documents/document_store.hpp>
#include <relay/documents/find_engine.hpp>
#include <relay/documents/project_tree.hpp>

#undef NDEBUG
#include <cassert>
#include <chrono>
#include <filesystem>
#include <fstream>
#include <iostream>
#include <thread>

namespace fs = std::filesystem;
using namespace relay::documents;

namespace {

struct TempDir {
    fs::path path;
    TempDir(const std::string& name) {
        path = fs::temp_directory_path() / ("relay_doc_test_" + name + "_" +
            std::to_string(std::chrono::steady_clock::now().time_since_epoch().count()));
        fs::create_directories(path);
    }
    ~TempDir() {
        std::error_code ec;
        fs::permissions(path, fs::perms::owner_all, ec);
        fs::remove_all(path, ec);
    }
};

void write_bytes(const fs::path& p, const std::string& bytes) {
    std::ofstream out(p, std::ios::binary | std::ios::trunc);
    assert(out.good());
    out.write(bytes.data(), static_cast<std::streamsize>(bytes.size()));
    out.flush();
    assert(out.good());
}

std::string read_bytes(const fs::path& p) {
    std::ifstream in(p, std::ios::binary);
    assert(in.good());
    return std::string((std::istreambuf_iterator<char>(in)), std::istreambuf_iterator<char>());
}

void test_utf8_bom_crlf_emoji_roundtrip() {
    TempDir tmp("roundtrip");
    fs::path f = tmp.path / "emoji.swift";
    // UTF-8 BOM + CRLF + 4-byte emoji + combining acute accent
    std::string raw = "\xEF\xBB\xBF" "let s = \"🚀 café\u0301\"\r\nlet x = 1\r\n";
    write_bytes(f, raw);

    DocumentModel doc(1);
    auto res = doc.load_from_disk(f);
    assert(res.ok);
    assert(doc.has_utf8_bom());
    assert(doc.line_ending() == LineEnding::CRLF);
    assert(doc.utf8_text() == "let s = \"🚀 café\u0301\"\nlet x = 1\n");
    assert(!doc.is_dirty());

    doc.set_text_from_editor("let s = \"🚀 café\u0301\"\nlet x = 2\n");
    assert(doc.is_dirty());
    auto save_res = doc.save();
    assert(save_res.ok);
    assert(!doc.is_dirty());

    std::string disk = read_bytes(f);
    std::string expected = "\xEF\xBB\xBF" "let s = \"🚀 café\u0301\"\r\nlet x = 2\r\n";
    assert(disk == expected);
}

void test_binary_and_invalid_utf8_guard() {
    TempDir tmp("binary");
    fs::path bin = tmp.path / "data.bin";
    write_bytes(bin, std::string("PNG\x00\x01\x02\xff\xfe", 8));

    DocumentModel doc(2);
    auto res = doc.load_from_disk(bin);
    assert(!res.ok);
    assert(res.error == LoadError::BinaryOrInvalidUtf8);
    assert(doc.utf8_text().empty());

    fs::path bad_utf8 = tmp.path / "bad.txt";
    write_bytes(bad_utf8, "hello \xFF\xFE world");
    auto res2 = doc.load_from_disk(bad_utf8);
    assert(!res2.ok);
    assert(res2.error == LoadError::BinaryOrInvalidUtf8);
}

void test_unwritable_save_preserves_buffer() {
    TempDir tmp("unwritable");
    fs::path ro_dir = tmp.path / "readonly";
    fs::create_directories(ro_dir);
    fs::path target = ro_dir / "file.txt";
    write_bytes(target, "initial\n");

    DocumentModel doc(3);
    assert(doc.load_from_disk(target).ok);
    doc.set_text_from_editor("edited unsaved content\n");
    assert(doc.is_dirty());

    // Make directory read-only so atomic temp file creation fails
    std::error_code ec;
    fs::permissions(ro_dir, fs::perms::owner_read | fs::perms::owner_exec, ec);

    auto save_res = doc.save();
    assert(!save_res.ok);
    assert(doc.is_dirty());
    assert(doc.utf8_text() == "edited unsaved content\n");
    assert(read_bytes(target) == "initial\n");

    fs::permissions(ro_dir, fs::perms::owner_all, ec);
}

void test_external_changes_clean_and_dirty_conflict() {
    TempDir tmp("ext");
    fs::path f = tmp.path / "Timeline.swift";
    write_bytes(f, "line1\nline2\nline3\n");

    DocumentModel doc(4);
    assert(doc.load_from_disk(f).ok);
    doc.view_state().caret_utf16 = 6;
    doc.view_state().scroll_y = 42.5;

    // Clean tab reloads safely and preserves scroll/caret
    std::this_thread::sleep_for(std::chrono::milliseconds(20));
    write_bytes(f, "line1\nline2_updated\nline3\n");
    auto status = doc.check_external_changes();
    assert(status == ExternalChangeStatus::CleanReloaded);
    assert(doc.utf8_text() == "line1\nline2_updated\nline3\n");
    assert(doc.view_state().caret_utf16 == 6);
    assert(doc.view_state().scroll_y == 42.5);
    assert(!doc.is_dirty());

    // Dirty tab triggers conflict state and blocks non-forced save
    doc.set_text_from_editor("local dirty edit\n");
    std::this_thread::sleep_for(std::chrono::milliseconds(20));
    write_bytes(f, "external concurrent edit\n");

    auto status2 = doc.check_external_changes();
    assert(status2 == ExternalChangeStatus::DirtyConflict);
    assert(doc.has_external_conflict());
    assert(doc.conflict_disk_preview() == "external concurrent edit\n");

    auto blocked_save = doc.save(false);
    assert(!blocked_save.ok);
    assert(blocked_save.conflict_detected);
    assert(doc.utf8_text() == "local dirty edit\n");

    // Force overwrite succeeds
    auto forced = doc.save(true);
    assert(forced.ok);
    assert(!doc.has_external_conflict());
    assert(read_bytes(f) == "local dirty edit\n");
}

void test_document_store_and_workspace_restore() {
    TempDir tmp("store");
    fs::path a = tmp.path / "a.swift";
    fs::path b = tmp.path / "b.json";
    write_bytes(a, "let a = \"🚀\"\n");
    write_bytes(b, "{\"ok\":true}\n");

    DocumentStore store;
    auto r1 = store.open_file(a);
    assert(r1.load_result.ok && !r1.already_open);
    auto r1_dup = store.open_file(a);
    assert(r1_dup.already_open && r1_dup.document == r1.document);

    auto r2 = store.open_file(b);
    assert(r2.load_result.ok);
    r1.document->view_state().caret_utf16 = 10;
    r1.document->view_state().scroll_y = 120.0;
    r1.document->view_state().language_override = "Plain Text";
    store.set_active_document(r1.document->id());

    fs::path state_file = tmp.path / "state.json";
    assert(store.save_workspace_state(state_file, tmp.path));

    DocumentStore restored;
    std::optional<fs::path> out_root;
    assert(restored.load_workspace_state(state_file, out_root));
    assert(out_root.has_value());
    assert(restored.documents().size() == 2);
    assert(restored.active_document() != nullptr);
    assert(restored.active_document()->display_name() == "a.swift");
    assert(restored.active_document()->view_state().caret_utf16 == 10);
    assert(restored.active_document()->view_state().scroll_y == 120.0);
    assert(restored.active_document()->view_state().language_override == "Plain Text");
}

void test_project_tree_and_quick_open() {
    TempDir tmp("tree");
    fs::create_directories(tmp.path / "Sources");
    fs::create_directories(tmp.path / "Fixtures");
    fs::create_directories(tmp.path / ".git");
    write_bytes(tmp.path / ".git" / "HEAD", "ref: refs/heads/main\n");
    write_bytes(tmp.path / "Sources" / "Timeline.swift", "struct Timeline {}\n");
    write_bytes(tmp.path / "Fixtures" / "events.json", "{}\n");
    write_bytes(tmp.path / "README.md", "# Tidepool\n");

    ProjectTree tree;
    tree.open_folder(tmp.path);
    auto vis = tree.visible_entries();
    // Should skip .git, include Fixtures, Sources, events.json, Timeline.swift, README.md
    assert(vis.size() == 5);
    assert(tree.badge_for_path("Sources/Timeline.swift") == FileBadge::Swift);
    assert(tree.badge_for_path("Fixtures/events.json") == FileBadge::Json);
    assert(tree.badge_for_path("README.md") == FileBadge::Markdown);

    tree.toggle_expanded("Sources");
    auto collapsed_vis = tree.visible_entries();
    assert(collapsed_vis.size() == 4); // Timeline.swift hidden

    auto matches = tree.quick_open_search("tml");
    assert(!matches.empty());
    assert(matches[0].entry.name == "Timeline.swift");
}

void test_find_engine() {
    std::string text = "let 🚀 = 1\nLet x = 2\nlet y = 🚀\n";
    auto ci = FindEngine::find_all(text, "let", false);
    assert(ci.size() == 3);
    assert(ci[0].line_1based == 1 && ci[0].utf16_start == 0);
    assert(ci[1].line_1based == 2);
    assert(ci[2].line_1based == 3);

    auto cs = FindEngine::find_all(text, "let", true);
    assert(cs.size() == 2);

    auto emoji_matches = FindEngine::find_all(text, "🚀", true);
    assert(emoji_matches.size() == 2);
    assert(emoji_matches[0].utf16_start == 4);
    assert(emoji_matches[0].utf16_length == 2);

    auto next_idx = FindEngine::next_match_index(ci, 1, true);
    assert(next_idx.has_value() && *next_idx == 1);
    auto prev_idx = FindEngine::next_match_index(ci, 1, false);
    assert(prev_idx.has_value() && *prev_idx == 0);
}

void test_large_project_tree_skips_heavy_dirs_and_symlink_cycles() {
    TempDir tmp("large_tree");
    auto root = tmp.path;
    std::filesystem::create_directories(root / ".next" / "cache");
    std::filesystem::create_directories(root / "node_modules" / "pkg");
    std::filesystem::create_directories(root / "src" / "components");
    write_bytes(root / ".next" / "cache" / "bundle.js", "skip");
    write_bytes(root / "node_modules" / "pkg" / "index.js", "skip");

    // Create a symlink cycle pointing back to root
    std::error_code ec;
    std::filesystem::create_directory_symlink(root, root / "src" / "loop", ec);

    // Create 120 real files to trigger large-project auto-collapse
    for (int i = 0; i < 120; ++i) {
        write_bytes(root / "src" / "components" / ("Comp" + std::to_string(i) + ".tsx"), "export const x = 1;\n");
    }

    ProjectTree tree;
    tree.open_folder(root);

    // Heavy dirs & symlink loop must be skipped
    for (const auto& f : tree.all_files()) {
        assert(f.relative_path.find(".next") == std::string::npos);
        assert(f.relative_path.find("node_modules") == std::string::npos);
        assert(f.relative_path.find("loop") == std::string::npos);
    }
    assert(tree.all_files().size() == 120);

    // Auto-collapsed initially so only top-level "src" is visible until expanded
    auto vis = tree.visible_entries();
    assert(vis.size() == 1 && vis[0].relative_path == "src" && !vis[0].is_expanded);

    // Expanding "src" then "src/components" reveals all 120 files
    tree.toggle_expanded("src");
    tree.toggle_expanded("src/components");
    assert(tree.visible_entries().size() == 122);
}

} // namespace

int main() {
    test_utf8_bom_crlf_emoji_roundtrip();
    test_binary_and_invalid_utf8_guard();
    test_unwritable_save_preserves_buffer();
    test_external_changes_clean_and_dirty_conflict();
    test_document_store_and_workspace_restore();
    test_project_tree_and_quick_open();
    test_find_engine();
    test_large_project_tree_skips_heavy_dirs_and_symlink_cycles();
    std::cout << "relay_documents_tests: all tests passed.\n";
    return 0;
}
