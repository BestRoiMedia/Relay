#include <relay/syntax/utf16_mapper.hpp>

#include <algorithm>

namespace relay::syntax {

namespace {

size_t utf8_char_bytes(unsigned char b) {
    if (b < 0x80) return 1;
    if ((b & 0xE0) == 0xC0) return 2;
    if ((b & 0xF0) == 0xE0) return 3;
    if ((b & 0xF8) == 0xF0) return 4;
    return 1;
}

} // namespace

Utf16Mapper::Utf16Mapper(std::string_view utf8) : utf8_(utf8) {
    const size_t n = utf8_.size();
    checkpoint_utf16_.reserve(n / kCheckpointStride + 2);
    checkpoint_utf16_.push_back(0);

    uint32_t u16 = 0;
    size_t i = 0;
    size_t next_checkpoint = kCheckpointStride;

    while (i < n) {
        while (i >= next_checkpoint) {
            checkpoint_utf16_.push_back(u16);
            next_checkpoint += kCheckpointStride;
        }
        unsigned char c = static_cast<unsigned char>(utf8_[i]);
        size_t len = utf8_char_bytes(c);
        uint32_t units = (len == 4) ? 2u : 1u;
        u16 += units;
        i += std::min(len, n - i);
    }
    total_utf16_ = u16;
}

uint32_t Utf16Mapper::utf16_offset_for_byte(uint32_t byte_offset) const {
    const size_t n = utf8_.size();
    if (byte_offset >= n) {
        return total_utf16_;
    }

    size_t cp_idx = byte_offset / kCheckpointStride;
    if (cp_idx >= checkpoint_utf16_.size()) {
        cp_idx = checkpoint_utf16_.size() - 1;
    }

    size_t i = cp_idx * kCheckpointStride;
    uint32_t u16 = checkpoint_utf16_[cp_idx];

    // If checkpoint landed on a UTF-8 continuation byte, step back to lead byte
    while (i > 0 && i < n && (static_cast<unsigned char>(utf8_[i]) & 0xC0) == 0x80) {
        --i;
        // Adjust u16: we don't know if the lead was 4-byte without checking
        unsigned char lead = static_cast<unsigned char>(utf8_[i]);
        if ((lead & 0xC0) != 0x80) {
            size_t len = utf8_char_bytes(lead);
            uint32_t units = (len == 4) ? 2u : 1u;
            if (u16 >= units) u16 -= units;
            break;
        }
    }

    while (i < byte_offset && i < n) {
        unsigned char c = static_cast<unsigned char>(utf8_[i]);
        size_t len = utf8_char_bytes(c);
        if (i + len > byte_offset) {
            break;
        }
        u16 += (len == 4) ? 2u : 1u;
        i += len;
    }
    return u16;
}

} // namespace relay::syntax
