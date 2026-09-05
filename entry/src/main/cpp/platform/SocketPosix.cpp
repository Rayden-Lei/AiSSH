#include "platform/SocketPosix.h"

#include <cerrno>
#include <cstring>
#include <fcntl.h>
#include <netdb.h>
#include <poll.h>
#include <sys/socket.h>
#include <sys/types.h>
#include <unistd.h>

namespace aissh::platform {

namespace {

std::string ErrnoMsg(const char* op) {
    return std::string(op) + " failed: errno=" + std::to_string(errno) +
           " (" + std::strerror(errno) + ")";
}

constexpr int kReadTimeoutMs = 10000;

}

bool TcpEcho(const std::string& host,
             uint16_t port,
             const std::vector<uint8_t>& payload,
             std::vector<uint8_t>& response,
             std::string& errorMessage) {
    response.clear();

    addrinfo hints{};
    hints.ai_family = AF_UNSPEC;
    hints.ai_socktype = SOCK_STREAM;

    addrinfo* result = nullptr;
    const std::string portStr = std::to_string(port);
    const int rc = getaddrinfo(host.c_str(), portStr.c_str(), &hints, &result);
    if (rc != 0) {
        errorMessage = std::string("getaddrinfo failed: ") + gai_strerror(rc);
        return false;
    }

    int fd = -1;
    for (addrinfo* p = result; p != nullptr; p = p->ai_next) {
        fd = socket(p->ai_family, p->ai_socktype, p->ai_protocol);
        if (fd < 0) {
            continue;
        }
        if (connect(fd, p->ai_addr, p->ai_addrlen) == 0) {
            break;
        }
        close(fd);
        fd = -1;
    }
    freeaddrinfo(result);
    if (fd < 0) {
        errorMessage = ErrnoMsg("connect");
        return false;
    }

    const uint8_t* sendPtr = payload.data();
    size_t remaining = payload.size();
    while (remaining > 0) {
        const ssize_t n = send(fd, sendPtr, remaining, 0);
        if (n <= 0) {
            if (n < 0 && errno == EINTR) {
                continue;
            }
            errorMessage = ErrnoMsg("send");
            close(fd);
            return false;
        }
        sendPtr += n;
        remaining -= static_cast<size_t>(n);
    }

    // tcpbin.com echo flow: server keeps reading until peer half-closes write.
    shutdown(fd, SHUT_WR);

    uint8_t buf[4096];
    while (true) {
        pollfd pfd{fd, POLLIN, 0};
        const int pr = poll(&pfd, 1, kReadTimeoutMs);
        if (pr == 0) {
            errorMessage = "recv timeout after " + std::to_string(kReadTimeoutMs) + "ms";
            close(fd);
            return false;
        }
        if (pr < 0) {
            if (errno == EINTR) {
                continue;
            }
            errorMessage = ErrnoMsg("poll");
            close(fd);
            return false;
        }
        const ssize_t n = recv(fd, buf, sizeof(buf), 0);
        if (n == 0) {
            break;
        }
        if (n < 0) {
            if (errno == EINTR) {
                continue;
            }
            errorMessage = ErrnoMsg("recv");
            close(fd);
            return false;
        }
        response.insert(response.end(), buf, buf + n);
    }

    close(fd);
    return true;
}

}
