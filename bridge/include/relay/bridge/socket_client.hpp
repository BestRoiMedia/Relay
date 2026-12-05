#pragma once

#include <cstdint>
#include <string>

#include <relay/core/types.hpp>

namespace relay::bridge {

struct PublishResult {
    bool ok = false;
    int64_t seq = 0;
    bool deduplicated = false;
    std::string error;
};

PublishResult publish_event_to_socket(const std::string& socket_path,
                                      const std::string& nonce,
                                      const relay::core::EventEnvelope& event,
                                      int timeout_ms = 150);

} // namespace relay::bridge
