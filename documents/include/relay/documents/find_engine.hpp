#pragma once

#include <cstddef>
#include <optional>
#include <string_view>
#include <vector>

namespace relay::documents {

struct FindMatch {
    size_t utf16_start = 0;
    size_t utf16_length = 0;
    size_t line_1based = 1;
};

class FindEngine {
public:
    static std::vector<FindMatch> find_all(std::string_view utf8_text,
                                           std::string_view query,
                                           bool case_sensitive);

    static std::optional<size_t> next_match_index(const std::vector<FindMatch>& matches,
                                                  size_t current_utf16_offset,
                                                  bool forward);
};

} // namespace relay::documents
