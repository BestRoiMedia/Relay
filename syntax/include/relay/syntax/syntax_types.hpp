#pragma once

#include <cstdint>
#include <filesystem>
#include <string_view>
#include <vector>

namespace relay::syntax {

enum class LanguageId {
    PlainText,
    Swift,
    Json,
    Markdown,
    Python,
    TypeScript,
    JavaScript,
    Shell,
    Cpp
};

enum class TokenKind {
    Default,
    Keyword,
    Type,
    Function,
    String,
    Number,
    Comment,
    Property,
    Punctuation,
    Constant,
    Operator
};

struct HighlightSpan {
    uint32_t utf16_start = 0;
    uint32_t utf16_length = 0;
    TokenKind kind = TokenKind::Default;

    bool operator==(const HighlightSpan&) const = default;
};

struct HighlightResult {
    uint64_t document_id = 0;
    uint64_t revision = 0;
    LanguageId language = LanguageId::PlainText;
    std::vector<HighlightSpan> spans;
};

LanguageId detect_language_for_path(const std::filesystem::path& path);
LanguageId language_from_name(std::string_view name);
std::string_view language_display_name(LanguageId lang);
const std::vector<LanguageId>& supported_languages();

} // namespace relay::syntax
