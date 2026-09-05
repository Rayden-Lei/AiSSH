#pragma once

#include <cstdint>
#include <string>
#include <vector>

namespace aissh::platform {

bool TcpEcho(const std::string& host,
             uint16_t port,
             const std::vector<uint8_t>& payload,
             std::vector<uint8_t>& response,
             std::string& errorMessage);

}
