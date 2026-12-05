#include <relay/syntax/syntax_types.hpp>

#include <algorithm>
#include <cctype>
#include <string>

namespace relay::syntax {

namespace {

std::string to_lower_ascii(std::string_view sv) {
    std::string out;
    out.reserve(sv.size());
    for (unsigned char c : sv) {
        out.push_back(static_cast<char>(std::tolower(c)));
    }
    return out;
}

} // namespace

LanguageId detect_language_for_path(const std::filesystem::path& path) {
    std::string ext = to_lower_ascii(path.extension().string());
    if (ext == ".swift") return LanguageId::Swift;
    if (ext == ".json" || ext == ".ndjson" || ext == ".jsonl") return LanguageId::Json;
    if (ext == ".md" || ext == ".markdown") return LanguageId::Markdown;
    if (ext == ".py" || ext == ".pyi") return LanguageId::Python;
    if (ext == ".ts" || ext == ".tsx") return LanguageId::TypeScript;
    if (ext == ".js" || ext == ".jsx" || ext == ".mjs" || ext == ".cjs") return LanguageId::JavaScript;
    if (ext == ".sh" || ext == ".zsh" || ext == ".bash") return LanguageId::Shell;
    if (ext == ".c" || ext == ".cc" || ext == ".cpp" || ext == ".cxx" ||
        ext == ".h" || ext == ".hpp" || ext == ".hh" || ext == ".mm" || ext == ".m") {
        return LanguageId::Cpp;
    }
    std::string fname = to_lower_ascii(path.filename().string());
    if (fname == "cmakelists.txt" || fname == ".zshrc" || fname == ".bashrc") {
        return LanguageId::Shell;
    }
    return LanguageId::PlainText;
}

LanguageId language_from_name(std::string_view name) {
    std::string lower = to_lower_ascii(name);
    if (lower == "swift") return LanguageId::Swift;
    if (lower == "json") return LanguageId::Json;
    if (lower == "markdown" || lower == "md") return LanguageId::Markdown;
    if (lower == "python" || lower == "py") return LanguageId::Python;
    if (lower == "typescript" || lower == "ts") return LanguageId::TypeScript;
    if (lower == "javascript" || lower == "js") return LanguageId::JavaScript;
    if (lower == "shell" || lower == "sh" || lower == "bash" || lower == "zsh") return LanguageId::Shell;
    if (lower == "c/c++" || lower == "c++" || lower == "cpp" || lower == "c") return LanguageId::Cpp;
    return LanguageId::PlainText;
}

std::string_view language_display_name(LanguageId lang) {
    switch (lang) {
        case LanguageId::PlainText: return "Plain Text";
        case LanguageId::Swift: return "Swift";
        case LanguageId::Json: return "JSON";
        case LanguageId::Markdown: return "Markdown";
        case LanguageId::Python: return "Python";
        case LanguageId::TypeScript: return "TypeScript";
        case LanguageId::JavaScript: return "JavaScript";
        case LanguageId::Shell: return "Shell";
        case LanguageId::Cpp: return "C/C++";
    }
    return "Plain Text";
}

const std::vector<LanguageId>& supported_languages() {
    static const std::vector<LanguageId> kLangs = {
        LanguageId::Swift,
        LanguageId::Json,
        LanguageId::Markdown,
        LanguageId::Python,
        LanguageId::TypeScript,
        LanguageId::JavaScript,
        LanguageId::Shell,
        LanguageId::Cpp,
        LanguageId::PlainText,
    };
    return kLangs;
}

} // namespace relay::syntax
