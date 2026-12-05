#pragma once

#include <cstdint>
#include <string_view>
#include <vector>

namespace relay::syntax {

// Maps UTF-8 byte offsets in a string to exact UTF-16 code unit offsets.
// Handles 4-byte emoji (surrogate pairs = 2 UTF-16 units) and combining characters accurately.
class Utf16Mapper {
public:
    explicit Utf16Mapper(std::string_view utf8);

    uint32_t utf16_offset_for_byte(uint32_t byte_offset) const;
    uint32_t total_utf16_length() const { return total_utf16_; }

private:
    static constexpr uint32_t kCheckpointStride = 256;
    std::string_view utf8_;
    std::vector<uint32_t> checkpoint_utf16_;
    uint32_t total_utf16_ = 0;
};

} // namespace relay::syntax
