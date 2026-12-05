#include <relay/documents/find_engine.hpp>

#include <algorithm>
#include <cctype>
#include <string>

namespace relay::documents {

namespace {

size_t utf8_seq_length(unsigned char c) {
    if (c < 0x80) return 1;
    if ((c & 0xE0) == 0xC0) return 2;
    if ((c & 0xF0) == 0xE0) return 3;
    if ((c & 0xF8) == 0xF0) return 4;
    return 1;
}

size_t count_utf16_units(std::string_view utf8) {
    size_t u16 = 0;
    size_t i = 0;
    while (i < utf8.size()) {
        size_t len = utf8_seq_length(static_cast<unsigned char>(utf8[i]));
        u16 += (len == 4 ? 2 : 1);
        i += std::min(len, utf8.size() - i);
    }
    return u16;
}

char fold_ascii(char c, bool case_sensitive) {
    if (case_sensitive) return c;
    return static_cast<char>(std::tolower(static_cast<unsigned char>(c)));
}

} // namespace

std::vector<FindMatch> FindEngine::find_all(std::string_view utf8_text,
                                            std::string_view query,
                                            bool case_sensitive) {
    std::vector<FindMatch> results;
    if (query.empty() || query.size() > utf8_text.size()) {
        return results;
    }

    const size_t query_u16_len = count_utf16_units(query);
    size_t line = 1;
    size_t u16_offset = 0;
    size_t i = 0;

    while (i + query.size() <= utf8_text.size()) {
        bool matched = true;
        for (size_t j = 0; j < query.size(); ++j) {
            if (fold_ascii(utf8_text[i + j], case_sensitive) != fold_ascii(query[j], case_sensitive)) {
                matched = false;
                break;
            }
        }

        if (matched) {
            results.push_back({u16_offset, query_u16_len, line});
        }

        unsigned char c = static_cast<unsigned char>(utf8_text[i]);
        if (c == '\n') {
            ++line;
        }
        size_t len = utf8_seq_length(c);
        u16_offset += (len == 4 ? 2 : 1);
        i += std::min(len, utf8_text.size() - i);
    }

    return results;
}

std::optional<size_t> FindEngine::next_match_index(const std::vector<FindMatch>& matches,
                                                   size_t current_utf16_offset,
                                                   bool forward) {
    if (matches.empty()) return std::nullopt;

    if (forward) {
        for (size_t i = 0; i < matches.size(); ++i) {
            if (matches[i].utf16_start >= current_utf16_offset) {
                return i;
            }
        }
        return 0; // wrap around
    } else {
        for (size_t i = matches.size(); i > 0; --i) {
            if (matches[i - 1].utf16_start < current_utf16_offset) {
                return i - 1;
            }
        }
        return matches.size() - 1; // wrap around
    }
}

} // namespace relay::documents
