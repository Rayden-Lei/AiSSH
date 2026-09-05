#include "core/SshSession.h"

#include "libssh2.h"

#include <atomic>
#include <cerrno>
#include <chrono>
#include <cstring>
#include <fcntl.h>
#include <netdb.h>
#include <poll.h>
#include <sys/socket.h>
#include <sys/types.h>
#include <unistd.h>

namespace aissh::core {

namespace {

// ============ libssh2 process init ============

std::atomic<int> g_libssh2InitCount{0};

void EnsureLibssh2Init() {
    if (g_libssh2InitCount.fetch_add(1) == 0) libssh2_init(0);
}
void ReleaseLibssh2Init() {
    if (g_libssh2InitCount.fetch_sub(1) == 1) libssh2_exit();
}

// ============ TSFN singleton ============

std::mutex g_tsfnMutex;
napi_threadsafe_function g_tsfn = nullptr;

void OnTsfnCall(napi_env env, napi_value /*jsCb*/, void* /*ctx*/, void* data);

void SetString(napi_env env, napi_value obj, const char* key, const std::string& v) {
    napi_value val;
    napi_create_string_utf8(env, v.c_str(), v.size(), &val);
    napi_set_named_property(env, obj, key, val);
}
void SetInt32(napi_env env, napi_value obj, const char* key, int32_t v) {
    napi_value val;
    napi_create_int32(env, v, &val);
    napi_set_named_property(env, obj, key, val);
}
void SetArrayBuffer(napi_env env, napi_value obj, const char* key, const std::vector<uint8_t>& bytes) {
    napi_value ab;
    void* d = nullptr;
    napi_create_arraybuffer(env, bytes.size(), &d, &ab);
    if (!bytes.empty()) std::memcpy(d, bytes.data(), bytes.size());
    napi_set_named_property(env, obj, key, ab);
}

// ============ listener registry (used by TSFN dispatch) ============

struct ListenerEntry {
    napi_ref ref;
};
std::mutex g_listenersMutex;
std::unordered_map<int, ListenerEntry> g_listeners;

void DispatchEventToListeners(napi_env env, const char* kind, TsfnEvent* ev) {
    napi_value eventObj;
    napi_create_object(env, &eventObj);
    SetInt32(env, eventObj, "sessionId", ev->sessionId);
    SetString(env, eventObj, "kind", kind);
    if (ev->channelId >= 0) SetInt32(env, eventObj, "channelId", ev->channelId);
    if (std::strcmp(kind, "data") == 0) {
        SetArrayBuffer(env, eventObj, "data", ev->data);
    } else if (std::strcmp(kind, "closed") == 0) {
        SetInt32(env, eventObj, "exitCode", ev->exitCode);
    } else if (std::strcmp(kind, "sign") == 0) {
        SetInt32(env, eventObj, "requestId", ev->requestId);
        SetString(env, eventObj, "algo", ev->algo);
        SetArrayBuffer(env, eventObj, "data", ev->data);
    }

    std::vector<napi_ref> refs;
    {
        std::lock_guard<std::mutex> lk(g_listenersMutex);
        refs.reserve(g_listeners.size());
        for (auto& kv : g_listeners) refs.push_back(kv.second.ref);
    }
    for (auto ref : refs) {
        napi_value fn;
        if (napi_get_reference_value(env, ref, &fn) != napi_ok) continue;
        napi_value undef; napi_get_undefined(env, &undef);
        napi_value args[1] = { eventObj };
        napi_value result;
        napi_call_function(env, undef, fn, 1, args, &result);
        // If listener throws, swallow so other listeners still run.
        bool isPending = false;
        napi_is_exception_pending(env, &isPending);
        if (isPending) {
            napi_value err;
            napi_get_and_clear_last_exception(env, &err);
        }
    }
}

void OnTsfnCall(napi_env env, napi_value /*jsCb*/, void* /*ctx*/, void* data) {
    std::unique_ptr<TsfnEvent> ev(static_cast<TsfnEvent*>(data));
    switch (ev->kind) {
        case TsfnEvent::Kind::ResolvePromise: {
            napi_value result = ev->resultBuilder
                ? ev->resultBuilder(env)
                : [&]() { napi_value u; napi_get_undefined(env, &u); return u; }();
            napi_resolve_deferred(env, ev->deferred, result);
            break;
        }
        case TsfnEvent::Kind::RejectPromise: {
            napi_value err = nullptr;
            napi_value msg = nullptr;
            napi_create_string_utf8(env, ev->errorMessage.c_str(), ev->errorMessage.size(), &msg);
            napi_create_error(env, nullptr, msg, &err);
            napi_reject_deferred(env, ev->deferred, err);
            break;
        }
        case TsfnEvent::Kind::ChannelData:
            DispatchEventToListeners(env, "data", ev.get());
            break;
        case TsfnEvent::Kind::ChannelEof:
            DispatchEventToListeners(env, "eof", ev.get());
            break;
        case TsfnEvent::Kind::ChannelClosed:
            DispatchEventToListeners(env, "closed", ev.get());
            break;
        case TsfnEvent::Kind::SignRequest:
            DispatchEventToListeners(env, "sign", ev.get());
            break;
    }
}

// ============ helpers ============

std::string SessionErr(_LIBSSH2_SESSION* s, const char* op) {
    char* err = nullptr;
    int errLen = 0;
    libssh2_session_last_error(s, &err, &errLen, 0);
    return std::string(op) + ": " +
           (err && errLen > 0 ? std::string(err, errLen) : "(no message)");
}

std::string ErrnoStr(const char* op) {
    return std::string(op) + ": errno=" + std::to_string(errno) +
           " (" + std::strerror(errno) + ")";
}

constexpr char kB64[] = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";

std::string B64(const uint8_t* d, size_t n) {
    std::string out;
    out.reserve(((n + 2) / 3) * 4);
    size_t i = 0;
    for (; i + 3 <= n; i += 3) {
        uint32_t v = (d[i] << 16) | (d[i+1] << 8) | d[i+2];
        out.push_back(kB64[(v >> 18) & 0x3F]);
        out.push_back(kB64[(v >> 12) & 0x3F]);
        out.push_back(kB64[(v >>  6) & 0x3F]);
        out.push_back(kB64[ v        & 0x3F]);
    }
    if (i < n) {
        uint32_t v = uint32_t(d[i]) << 16;
        if (i + 1 < n) v |= uint32_t(d[i+1]) << 8;
        out.push_back(kB64[(v >> 18) & 0x3F]);
        out.push_back(kB64[(v >> 12) & 0x3F]);
        out.push_back(i + 1 < n ? kB64[(v >> 6) & 0x3F] : '=');
        out.push_back('=');
    }
    return out;
}

// ============ publickey auth signature bridge (M6) ============

// How long the worker waits for the JS signer (HUKS) before failing auth.
constexpr int kSignBridgeTimeoutMs = 15000;

int B64Val(char c) {
    if (c >= 'A' && c <= 'Z') return c - 'A';
    if (c >= 'a' && c <= 'z') return c - 'a' + 26;
    if (c >= '0' && c <= '9') return c - '0' + 52;
    if (c == '+') return 62;
    if (c == '/') return 63;
    return -1;
}

// Strict base64 decode (padding required, no embedded whitespace).
bool B64Decode(const std::string& in, std::vector<uint8_t>& out) {
    out.clear();
    if (in.empty() || in.size() % 4 != 0) return false;
    const size_t groups = in.size() / 4;
    out.reserve(groups * 3);
    for (size_t g = 0; g < groups; ++g) {
        const char c0 = in[g * 4 + 0];
        const char c1 = in[g * 4 + 1];
        const char c2 = in[g * 4 + 2];
        const char c3 = in[g * 4 + 3];
        const bool last = (g == groups - 1);
        const int v0 = B64Val(c0);
        const int v1 = B64Val(c1);
        if (v0 < 0 || v1 < 0) return false;
        if (c2 == '=') {
            if (!last || c3 != '=') return false;
            const uint32_t v = (uint32_t(v0) << 18) | (uint32_t(v1) << 12);
            out.push_back(uint8_t(v >> 16));
            return true;
        }
        const int v2 = B64Val(c2);
        if (v2 < 0) return false;
        if (c3 == '=') {
            if (!last) return false;
            const uint32_t v = (uint32_t(v0) << 18) | (uint32_t(v1) << 12) | (uint32_t(v2) << 6);
            out.push_back(uint8_t(v >> 16));
            out.push_back(uint8_t(v >> 8));
            return true;
        }
        const int v3 = B64Val(c3);
        if (v3 < 0) return false;
        const uint32_t v = (uint32_t(v0) << 18) | (uint32_t(v1) << 12) |
                           (uint32_t(v2) << 6) | uint32_t(v3);
        out.push_back(uint8_t(v >> 16));
        out.push_back(uint8_t(v >> 8));
        out.push_back(uint8_t(v));
    }
    return true;
}

// "<key-type> <base64 blob> [comment]" -> SSH wire-format public key blob
// (string key-type + key material). libssh2_userauth_publickey wants the wire
// blob and derives the auth method from its leading string.
bool DecodeOpenSshPublicKey(const std::string& line, std::vector<uint8_t>& out) {
    auto isWs = [](char c) { return c == ' ' || c == '\t' || c == '\r' || c == '\n'; };
    size_t p = 0;
    const size_t n = line.size();
    while (p < n && isWs(line[p])) ++p;
    const size_t typeStart = p;
    while (p < n && !isWs(line[p])) ++p;
    const std::string type = line.substr(typeStart, p - typeStart);
    while (p < n && isWs(line[p])) ++p;
    const size_t b64Start = p;
    while (p < n && !isWs(line[p])) ++p;
    const std::string b64 = line.substr(b64Start, p - b64Start);
    if (type.empty() || b64.empty()) return false;
    if (!B64Decode(b64, out)) return false;
    if (out.size() < 4) return false;
    // The blob must start with a string holding the key type; cross-check it
    // against the leading token so a mangled line fails fast with a clear error.
    const uint32_t nameLen = (uint32_t(out[0]) << 24) | (uint32_t(out[1]) << 16) |
                             (uint32_t(out[2]) << 8) | uint32_t(out[3]);
    if (nameLen == 0 || nameLen > 64 || 4 + nameLen > out.size()) return false;
    if (type.size() != nameLen ||
        std::memcmp(out.data() + 4, type.data(), nameLen) != 0) {
        return false;
    }
    return true;
}

// The payload libssh2 hands to the sign callback is
//   string session_id || byte SSH_MSG_USERAUTH_REQUEST(50) || string user ||
//   string "ssh-connection" || string "publickey" || byte 1 ||
//   string algo || string pubkey
// (RFC 4252 §7; fixed by the protocol, so this parse is version-stable). The
// embedded `algo` is the negotiated signature algorithm — libssh2 may have
// upgraded "ssh-rsa" to "rsa-sha2-512"/"rsa-sha2-256" based on the server's
// server-sig-algs — and is exactly what the JS signer needs to pick the digest.
bool ParseSignRequestAlgo(const uint8_t* d, size_t n, std::string& algo) {
    size_t p = 0;
    auto readU32 = [&](uint32_t& v) -> bool {
        if (p + 4 > n) return false;
        v = (uint32_t(d[p]) << 24) | (uint32_t(d[p + 1]) << 16) |
            (uint32_t(d[p + 2]) << 8) | uint32_t(d[p + 3]);
        p += 4;
        return true;
    };
    auto readStr = [&](std::string& s, size_t maxLen) -> bool {
        uint32_t len = 0;
        if (!readU32(len) || len > maxLen || p + len > n) return false;
        s.assign(reinterpret_cast<const char*>(d + p), len);
        p += len;
        return true;
    };
    std::string sessionId, user, service, method;
    if (!readStr(sessionId, 128)) return false;
    if (p >= n || d[p] != 50) return false;  // SSH_MSG_USERAUTH_REQUEST
    ++p;
    if (!readStr(user, 320)) return false;
    if (!readStr(service, 32) || service != "ssh-connection") return false;
    if (!readStr(method, 32) || method != "publickey") return false;
    if (p >= n || d[p] != 1) return false;  // signature flag
    ++p;
    if (!readStr(algo, 64)) return false;
    return !algo.empty();
}

// Probe phase: capture (algo, payload) and refuse to sign. libssh2 then
// returns LIBSSH2_ERROR_PUBLICKEY_UNVERIFIED with its per-call auth state
// reset, which lets us retry later with the real signature.
struct AuthProbeCtx {
    bool captured = false;
    std::string algo;
    std::vector<uint8_t> blob;
};

int AuthProbeSignCb(_LIBSSH2_SESSION* s, unsigned char** sig, size_t* sig_len,
                    const unsigned char* data, size_t data_len, void** abstract) {
    (void)s; (void)sig; (void)sig_len;
    auto* ctx = static_cast<AuthProbeCtx*>(*abstract);
    if (!ctx->captured && ParseSignRequestAlgo(data, data_len, ctx->algo)) {
        ctx->blob.assign(data, data + data_len);
        ctx->captured = true;
    }
    return -1;  // never sign during the probe
}

// Submit phase: return the signature JS produced. The buffer is malloc'd
// because libssh2 releases it with its default allocator (free).
struct AuthSubmitCtx {
    const std::vector<uint8_t>* signature = nullptr;
    const std::vector<uint8_t>* probed = nullptr;
    bool mismatch = false;
    bool allocFailed = false;
};

int AuthSubmitSignCb(_LIBSSH2_SESSION* s, unsigned char** sig, size_t* sig_len,
                     const unsigned char* data, size_t data_len, void** abstract) {
    auto* ctx = static_cast<AuthSubmitCtx*>(*abstract);
    if (data_len != ctx->probed->size() ||
        std::memcmp(data, ctx->probed->data(), data_len) != 0) {
        // The packet libssh2 rebuilt differs from what we signed: the signature
        // would not verify. Should never happen (same session id / user / method
        // / key); fail with a distinct reason instead of sending garbage.
        ctx->mismatch = true;
        return -1;
    }
    *sig = static_cast<unsigned char*>(std::malloc(ctx->signature->size()));
    if (!*sig) {
        ctx->allocFailed = true;
        return -1;
    }
    if (!ctx->signature->empty()) {
        std::memcpy(*sig, ctx->signature->data(), ctx->signature->size());
    }
    *sig_len = ctx->signature->size();
    return 0;
}

bool SetNonblocking(int fd) {
    int flags = fcntl(fd, F_GETFL, 0);
    if (flags < 0) return false;
    return fcntl(fd, F_SETFL, flags | O_NONBLOCK) >= 0;
}

}  // namespace

// ============ TSFN public bridge ============

void EnsureGlobalTsfn(napi_env env) {
    std::lock_guard<std::mutex> lk(g_tsfnMutex);
    if (g_tsfn != nullptr) return;
    napi_value name;
    napi_create_string_utf8(env, "AiSshBus", NAPI_AUTO_LENGTH, &name);
    napi_create_threadsafe_function(env,
        nullptr, nullptr, name,
        1024,    // max queue (backpressure boundary)
        1,       // initial thread count
        nullptr, nullptr, nullptr,
        OnTsfnCall, &g_tsfn);
}

void PostTsfnEvent(std::unique_ptr<TsfnEvent> ev) {
    if (!g_tsfn) { return; }
    TsfnEvent* raw = ev.release();
    napi_status s = napi_call_threadsafe_function(g_tsfn, raw, napi_tsfn_blocking);
    if (s != napi_ok) {
        delete raw;
    }
}

// Listener registry — exposed for ssh_bindings.cpp to call into.
extern "C" {
int aissh_add_listener(napi_env env, napi_value fn) {
    napi_ref ref;
    napi_create_reference(env, fn, 1, &ref);
    static std::atomic<int> counter{1};
    int id = counter.fetch_add(1);
    std::lock_guard<std::mutex> lk(g_listenersMutex);
    g_listeners[id] = ListenerEntry{ref};
    return id;
}
void aissh_remove_listener(napi_env env, int id) {
    napi_ref ref = nullptr;
    {
        std::lock_guard<std::mutex> lk(g_listenersMutex);
        auto it = g_listeners.find(id);
        if (it != g_listeners.end()) { ref = it->second.ref; g_listeners.erase(it); }
    }
    if (ref) napi_delete_reference(env, ref);
}
}

// ============ SshSession ============

SshSession::SshSession(int sessionId) : sessionId_(sessionId) {
    EnsureLibssh2Init();
    int pipefd[2];
    if (pipe(pipefd) == 0) {
        wakeRead_ = pipefd[0];
        wakeWrite_ = pipefd[1];
        int f = fcntl(wakeRead_, F_GETFL, 0);
        fcntl(wakeRead_, F_SETFL, f | O_NONBLOCK);
    }
    worker_ = std::thread([this] { WorkerLoop(); });
}

SshSession::~SshSession() {
    shutdown_.store(true);
    // Wake the signature-bridge wait BEFORE joining: otherwise a worker blocked
    // in HandleAuthPublicKey would hold the join for the full 15s timeout.
    CancelPendingSign();
    Wake();
    if (worker_.joinable()) worker_.join();
    if (wakeRead_  >= 0) close(wakeRead_);
    if (wakeWrite_ >= 0) close(wakeWrite_);
    ReleaseLibssh2Init();
}

void SshSession::Post(std::unique_ptr<Command> cmd) {
    {
        std::lock_guard<std::mutex> lk(cmdMutex_);
        cmdQueue_.push(std::move(cmd));
    }
    Wake();
}

void SshSession::Wake() {
    if (wakeWrite_ < 0) return;
    char b = 1;
    (void)::write(wakeWrite_, &b, 1);
}

void SshSession::DrainWake() {
    if (wakeRead_ < 0) return;
    char buf[64];
    while (::read(wakeRead_, buf, sizeof(buf)) > 0) {}
}

int SshSession::WaitOnSocket(int timeoutMs) {
    if (!session_ || fd_ < 0) return -1;
    int dir = libssh2_session_block_directions(session_);
    pollfd pfd{fd_, 0, 0};
    if (dir & LIBSSH2_SESSION_BLOCK_INBOUND)  pfd.events |= POLLIN;
    if (dir & LIBSSH2_SESSION_BLOCK_OUTBOUND) pfd.events |= POLLOUT;
    if (pfd.events == 0) pfd.events = POLLIN;
    return poll(&pfd, 1, timeoutMs);
}

void SshSession::ResolveDeferred(napi_deferred d, std::function<napi_value(napi_env)> builder) {
    auto ev = std::make_unique<TsfnEvent>();
    ev->kind = TsfnEvent::Kind::ResolvePromise;
    ev->deferred = d;
    ev->resultBuilder = std::move(builder);
    PostTsfnEvent(std::move(ev));
}

void SshSession::RejectDeferred(napi_deferred d, const std::string& message) {
    auto ev = std::make_unique<TsfnEvent>();
    ev->kind = TsfnEvent::Kind::RejectPromise;
    ev->deferred = d;
    ev->errorMessage = message;
    PostTsfnEvent(std::move(ev));
}

void SshSession::WorkerLoop() {
    while (!shutdown_.load()) {
        // Drain commands
        for (;;) {
            std::unique_ptr<Command> cmd;
            {
                std::lock_guard<std::mutex> lk(cmdMutex_);
                if (cmdQueue_.empty()) break;
                cmd = std::move(cmdQueue_.front());
                cmdQueue_.pop();
            }
            HandleCommand(*cmd);
            if (shutdown_.load()) break;
        }
        if (shutdown_.load()) break;

        // Pump channels (read any pending data) when connected.
        if (session_ && fd_ >= 0) {
            PumpChannels();
        }

        // Block until socket I/O ready or wake pipe is poked.
        pollfd fds[2];
        int n = 0;
        if (session_ && fd_ >= 0) {
            int dir = libssh2_session_block_directions(session_);
            fds[n].fd = fd_;
            fds[n].events = POLLIN;  // always watch for inbound shell data
            if (dir & LIBSSH2_SESSION_BLOCK_OUTBOUND) fds[n].events |= POLLOUT;
            fds[n].revents = 0;
            n++;
        }
        if (wakeRead_ >= 0) {
            fds[n].fd = wakeRead_;
            fds[n].events = POLLIN;
            fds[n].revents = 0;
            n++;
        }
        const int timeout = (session_ && fd_ >= 0) ? 200 : 5000;
        poll(fds, n, timeout);
        DrainWake();
    }

    // Shutdown: reject any outstanding deferreds and tear down.
    RejectOutstanding("session shutting down");
    for (auto& [id, info] : channels_) {
        if (info.pendingDeferred) {
            RejectDeferred(info.pendingDeferred, "session shutting down");
        }
        if (info.ch) {
            libssh2_channel_close(info.ch);
            libssh2_channel_free(info.ch);
        }
    }
    channels_.clear();
    if (session_) {
        libssh2_session_disconnect(session_, "bye");
        libssh2_session_free(session_);
        session_ = nullptr;
    }
    if (fd_ >= 0) { close(fd_); fd_ = -1; }
}

void SshSession::RejectOutstanding(const std::string& reason) {
    std::queue<std::unique_ptr<Command>> remaining;
    {
        std::lock_guard<std::mutex> lk(cmdMutex_);
        remaining.swap(cmdQueue_);
    }
    while (!remaining.empty()) {
        auto& cmd = remaining.front();
        if (cmd->deferred) RejectDeferred(cmd->deferred, reason);
        remaining.pop();
    }
}

void SshSession::HandleCommand(Command& cmd) {
    switch (cmd.kind) {
        case CmdKind::Connect:       HandleConnect(cmd);       break;
        case CmdKind::AuthPassword:  HandleAuthPassword(cmd);  break;
        case CmdKind::AuthPublicKey: HandleAuthPublicKey(cmd); break;
        case CmdKind::OpenShell:     HandleOpenShell(cmd);     break;
        case CmdKind::Exec:          HandleExec(cmd);          break;
        case CmdKind::ChannelWrite:  HandleChannelWrite(cmd);  break;
        case CmdKind::ResizePty:     HandleResizePty(cmd);     break;
        case CmdKind::ChannelClose:  HandleChannelClose(cmd);  break;
        case CmdKind::Shutdown:
            // Invalidate any pending signature wait so the worker can exit
            // promptly instead of sitting out the bridge timeout.
            CancelPendingSign();
            shutdown_.store(true);
            break;
    }
}

void SshSession::HandleConnect(Command& cmd) {
    addrinfo hints{};
    hints.ai_family = AF_UNSPEC;
    hints.ai_socktype = SOCK_STREAM;

    addrinfo* result = nullptr;
    const std::string portStr = std::to_string(cmd.port);
    const int rc = getaddrinfo(cmd.host.c_str(), portStr.c_str(), &hints, &result);
    if (rc != 0) {
        RejectDeferred(cmd.deferred, std::string("getaddrinfo: ") + gai_strerror(rc));
        return;
    }

    int fd = -1;
    for (addrinfo* p = result; p != nullptr; p = p->ai_next) {
        fd = socket(p->ai_family, p->ai_socktype, p->ai_protocol);
        if (fd < 0) continue;
        timeval tv{cmd.timeoutMs / 1000, (cmd.timeoutMs % 1000) * 1000};
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, sizeof(tv));
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, sizeof(tv));
        if (connect(fd, p->ai_addr, p->ai_addrlen) == 0) break;
        close(fd); fd = -1;
    }
    freeaddrinfo(result);
    if (fd < 0) { RejectDeferred(cmd.deferred, ErrnoStr("connect")); return; }

    if (!SetNonblocking(fd)) {
        close(fd);
        RejectDeferred(cmd.deferred, ErrnoStr("fcntl O_NONBLOCK"));
        return;
    }
    fd_ = fd;

    session_ = libssh2_session_init();
    if (!session_) {
        close(fd_); fd_ = -1;
        RejectDeferred(cmd.deferred, "libssh2_session_init returned null");
        return;
    }
    libssh2_session_set_blocking(session_, 0);

    int hsRc;
    while ((hsRc = libssh2_session_handshake(session_, fd_)) == LIBSSH2_ERROR_EAGAIN) {
        if (WaitOnSocket(cmd.timeoutMs) <= 0) {
            RejectDeferred(cmd.deferred, "handshake timeout");
            libssh2_session_free(session_); session_ = nullptr;
            close(fd_); fd_ = -1;
            return;
        }
    }
    if (hsRc != 0) {
        RejectDeferred(cmd.deferred, SessionErr(session_, "handshake"));
        libssh2_session_free(session_); session_ = nullptr;
        close(fd_); fd_ = -1;
        return;
    }

    // Host key
    size_t keyLen = 0;
    int keyType = 0;
    const char* keyBytes = libssh2_session_hostkey(session_, &keyLen, &keyType);
    std::string hkType = "unknown";
    switch (keyType) {
        case LIBSSH2_HOSTKEY_TYPE_RSA:       hkType = "ssh-rsa"; break;
        case LIBSSH2_HOSTKEY_TYPE_DSS:       hkType = "ssh-dss"; break;
        case LIBSSH2_HOSTKEY_TYPE_ECDSA_256: hkType = "ecdsa-sha2-nistp256"; break;
        case LIBSSH2_HOSTKEY_TYPE_ECDSA_384: hkType = "ecdsa-sha2-nistp384"; break;
        case LIBSSH2_HOSTKEY_TYPE_ECDSA_521: hkType = "ecdsa-sha2-nistp521"; break;
        case LIBSSH2_HOSTKEY_TYPE_ED25519:   hkType = "ssh-ed25519"; break;
    }
    std::vector<uint8_t> hkRaw;
    if (keyBytes && keyLen > 0) {
        hkRaw.assign(reinterpret_cast<const uint8_t*>(keyBytes),
                     reinterpret_cast<const uint8_t*>(keyBytes) + keyLen);
    }
    std::string hkSha;
    const char* sha256 = libssh2_hostkey_hash(session_, LIBSSH2_HOSTKEY_HASH_SHA256);
    if (sha256) hkSha = B64(reinterpret_cast<const uint8_t*>(sha256), 32);

    int sid = sessionId_;
    ResolveDeferred(cmd.deferred, [sid, hkType, hkSha, hkRaw](napi_env env) {
        napi_value hostKey, result;
        napi_create_object(env, &hostKey);
        SetString(env, hostKey, "type", hkType);
        SetString(env, hostKey, "sha256Base64", hkSha);
        SetArrayBuffer(env, hostKey, "raw", hkRaw);
        napi_create_object(env, &result);
        SetInt32(env, result, "session", sid);
        napi_set_named_property(env, result, "hostKey", hostKey);
        return result;
    });
}

void SshSession::HandleAuthPassword(Command& cmd) {
    if (!session_) { RejectDeferred(cmd.deferred, "session not connected"); return; }
    int rc;
    while ((rc = libssh2_userauth_password(session_, cmd.user.c_str(), cmd.password.c_str()))
           == LIBSSH2_ERROR_EAGAIN) {
        if (WaitOnSocket(15000) <= 0) { RejectDeferred(cmd.deferred, "auth timeout"); return; }
    }
    if (rc != 0) {
        RejectDeferred(cmd.deferred, SessionErr(session_, "userauth_password"));
        return;
    }
    ResolveDeferred(cmd.deferred, {});
}

void SshSession::HandleAuthPublicKey(Command& cmd) {
    if (!session_) { RejectDeferred(cmd.deferred, "session not connected"); return; }

    // OpenSSH text line -> SSH wire-format public key blob.
    std::vector<uint8_t> pubkey;
    if (!DecodeOpenSshPublicKey(cmd.publicKeyOpenSsh, pubkey)) {
        RejectDeferred(cmd.deferred,
                       "invalid public key: expected OpenSSH format '<type> <base64> [comment]'");
        return;
    }

    // ---- Phase 1 (probe): refuse to sign once, capturing the payload libssh2
    // wants signed (session_id || USERAUTH_REQUEST packet, which embeds the
    // negotiated signature algorithm). libssh2 resets its per-call state and
    // returns LIBSSH2_ERROR_PUBLICKEY_UNVERIFIED, ready for a clean retry.
    AuthProbeCtx probe;
    void* probeAbstract = static_cast<void*>(&probe);
    int rc;
    while ((rc = libssh2_userauth_publickey(session_, cmd.user.c_str(),
                                            pubkey.data(), pubkey.size(),
                                            AuthProbeSignCb, &probeAbstract))
           == LIBSSH2_ERROR_EAGAIN) {
        if (WaitOnSocket(kSignBridgeTimeoutMs) <= 0) {
            RejectDeferred(cmd.deferred, "publickey auth timeout (probe)");
            return;
        }
    }
    if (rc == 0) {
        // Server accepted the key without any signature (misconfigured).
        ResolveDeferred(cmd.deferred, {});
        return;
    }
    if (!probe.captured) {
        // Server refused this key (AUTHENTICATION_FAILED) or a transport error
        // occurred — surface libssh2's message, do not enter the bridge.
        RejectDeferred(cmd.deferred, SessionErr(session_, "userauth_publickey"));
        return;
    }

    // ---- Phase 2: hand (requestId, algo, payload) to JS and wait for the
    // HUKS signature. The slot is armed BEFORE posting the event, so by the
    // time JS can see the requestId the worker is already waiting for it.
    {
        std::lock_guard<std::mutex> lk(pendingSign_.mu);
        pendingSign_.requestId = cmd.requestId;
        pendingSign_.completed = false;
        pendingSign_.cancelled = false;
        pendingSign_.signerFailed = false;
        pendingSign_.signature.clear();
        pendingSign_.error.clear();
    }
    {
        auto ev = std::make_unique<TsfnEvent>();
        ev->kind = TsfnEvent::Kind::SignRequest;
        ev->sessionId = sessionId_;
        ev->requestId = cmd.requestId;
        ev->algo = probe.algo;
        ev->data = probe.blob;  // copy: probe.blob is re-checked in phase 3
        PostTsfnEvent(std::move(ev));
    }

    bool haveSignature = false;
    bool signerFailed = false;
    bool timedOut = false;
    bool cancelled = false;
    std::string failReason;
    std::vector<uint8_t> signature;
    {
        std::unique_lock<std::mutex> lk(pendingSign_.mu);
        if (!pendingSign_.completed && !pendingSign_.cancelled) {
            timedOut = !pendingSign_.cv.wait_for(
                lk, std::chrono::milliseconds(kSignBridgeTimeoutMs), [this] {
                    return pendingSign_.completed || pendingSign_.cancelled;
                });
        }
        cancelled = pendingSign_.cancelled;
        if (!cancelled && !timedOut && pendingSign_.completed &&
            pendingSign_.requestId == cmd.requestId) {
            if (pendingSign_.signerFailed) {
                signerFailed = true;
                failReason = pendingSign_.error;
            } else {
                haveSignature = true;
                signature = std::move(pendingSign_.signature);
            }
        }
        // Invalidate the slot under the same lock: any submit that did not
        // land before now sees requestId -1 and is safely rejected.
        pendingSign_.requestId = -1;
        pendingSign_.completed = false;
    }
    if (cancelled) {
        RejectDeferred(cmd.deferred, "publickey auth cancelled: session shutting down");
        return;
    }
    if (timedOut) {
        RejectDeferred(cmd.deferred,
                       "publickey auth timeout: no signature within 15s");
        return;
    }
    if (signerFailed) {
        RejectDeferred(cmd.deferred, "signer failed: " + failReason);
        return;
    }
    if (!haveSignature) {
        // Defensive: unreachable unless the slot state machine is corrupted.
        RejectDeferred(cmd.deferred, "publickey auth: signature bridge lost the result");
        return;
    }

    // ---- Phase 3: retry with the real signature. libssh2 rebuilds the exact
    // same USERAUTH_REQUEST packet (same session id, user, method, key), so a
    // signature over the probed payload remains valid; verify defensively.
    AuthSubmitCtx submit;
    submit.signature = &signature;
    submit.probed = &probe.blob;
    void* submitAbstract = static_cast<void*>(&submit);
    while ((rc = libssh2_userauth_publickey(session_, cmd.user.c_str(),
                                            pubkey.data(), pubkey.size(),
                                            AuthSubmitSignCb, &submitAbstract))
           == LIBSSH2_ERROR_EAGAIN) {
        if (WaitOnSocket(kSignBridgeTimeoutMs) <= 0) {
            RejectDeferred(cmd.deferred, "publickey auth timeout (submit)");
            return;
        }
    }
    if (submit.mismatch) {
        RejectDeferred(cmd.deferred,
                       "publickey auth: signature payload changed between probe and submit");
        return;
    }
    if (submit.allocFailed) {
        RejectDeferred(cmd.deferred, "publickey auth: out of memory for signature");
        return;
    }
    if (rc != 0) {
        RejectDeferred(cmd.deferred, SessionErr(session_, "userauth_publickey"));
        return;
    }
    ResolveDeferred(cmd.deferred, {});
}

int SshSession::SubmitSignature(int requestId, const uint8_t* data, size_t len,
                                const std::string& error) {
    std::lock_guard<std::mutex> lk(pendingSign_.mu);
    if (pendingSign_.requestId != requestId || pendingSign_.completed ||
        pendingSign_.cancelled) {
        return -1;  // unknown / stale / already answered — safe reject
    }
    if (data == nullptr || len == 0) {
        pendingSign_.signerFailed = true;
        pendingSign_.error = error.empty() ? "signer produced no signature" : error;
        pendingSign_.signature.clear();
    } else {
        pendingSign_.signature.assign(data, data + len);
        pendingSign_.signerFailed = false;
    }
    pendingSign_.completed = true;
    pendingSign_.cv.notify_all();
    return 0;
}

void SshSession::CancelPendingSign() {
    {
        std::lock_guard<std::mutex> lk(pendingSign_.mu);
        pendingSign_.cancelled = true;
        pendingSign_.requestId = -1;
        pendingSign_.completed = false;
    }
    pendingSign_.cv.notify_all();
}

void SshSession::HandleOpenShell(Command& cmd) {
    if (!session_) { RejectDeferred(cmd.deferred, "session not connected"); return; }
    LIBSSH2_CHANNEL* ch = nullptr;
    while ((ch = libssh2_channel_open_session(session_)) == nullptr) {
        if (libssh2_session_last_errno(session_) != LIBSSH2_ERROR_EAGAIN) {
            RejectDeferred(cmd.deferred, SessionErr(session_, "channel_open"));
            return;
        }
        if (WaitOnSocket(15000) <= 0) { RejectDeferred(cmd.deferred, "open_session timeout"); return; }
    }
    int rc;
    while ((rc = libssh2_channel_request_pty_ex(
        ch, cmd.term.c_str(), cmd.term.size(),
        nullptr, 0, cmd.cols, cmd.rows, 0, 0)) == LIBSSH2_ERROR_EAGAIN) {
        if (WaitOnSocket(15000) <= 0) {
            libssh2_channel_free(ch);
            RejectDeferred(cmd.deferred, "request_pty timeout"); return;
        }
    }
    if (rc != 0) {
        RejectDeferred(cmd.deferred, SessionErr(session_, "request_pty"));
        libssh2_channel_free(ch);
        return;
    }
    while ((rc = libssh2_channel_shell(ch)) == LIBSSH2_ERROR_EAGAIN) {
        if (WaitOnSocket(15000) <= 0) {
            libssh2_channel_free(ch);
            RejectDeferred(cmd.deferred, "shell timeout"); return;
        }
    }
    if (rc != 0) {
        RejectDeferred(cmd.deferred, SessionErr(session_, "shell"));
        libssh2_channel_free(ch);
        return;
    }

    int channelId = nextChannelId_++;
    ChannelInfo info;
    info.ch = ch;
    info.isShell = true;
    channels_[channelId] = std::move(info);

    int cid = channelId;
    ResolveDeferred(cmd.deferred, [cid](napi_env env) {
        napi_value obj;
        napi_create_object(env, &obj);
        SetInt32(env, obj, "channelId", cid);
        return obj;
    });
}

void SshSession::HandleExec(Command& cmd) {
    if (!session_) { RejectDeferred(cmd.deferred, "session not connected"); return; }
    LIBSSH2_CHANNEL* ch = nullptr;
    while ((ch = libssh2_channel_open_session(session_)) == nullptr) {
        if (libssh2_session_last_errno(session_) != LIBSSH2_ERROR_EAGAIN) {
            RejectDeferred(cmd.deferred, SessionErr(session_, "channel_open"));
            return;
        }
        if (WaitOnSocket(15000) <= 0) { RejectDeferred(cmd.deferred, "open_session timeout"); return; }
    }
    int rc;
    while ((rc = libssh2_channel_exec(ch, cmd.execCmd.c_str())) == LIBSSH2_ERROR_EAGAIN) {
        if (WaitOnSocket(15000) <= 0) {
            libssh2_channel_free(ch);
            RejectDeferred(cmd.deferred, "exec timeout"); return;
        }
    }
    if (rc != 0) {
        RejectDeferred(cmd.deferred, SessionErr(session_, "channel_exec"));
        libssh2_channel_free(ch);
        return;
    }

    int channelId = nextChannelId_++;
    ChannelInfo info;
    info.ch = ch;
    info.isShell = false;
    info.pendingDeferred = cmd.deferred;
    channels_[channelId] = std::move(info);
    // Will be resolved by PumpChannels when EOF is reached.
}

void SshSession::HandleChannelWrite(Command& cmd) {
    auto it = channels_.find(cmd.channelId);
    if (it == channels_.end()) { RejectDeferred(cmd.deferred, "channel not found"); return; }
    LIBSSH2_CHANNEL* ch = it->second.ch;
    const uint8_t* p = cmd.writeData.data();
    size_t remaining = cmd.writeData.size();
    size_t written = 0;
    while (remaining > 0) {
        ssize_t n = libssh2_channel_write(ch, reinterpret_cast<const char*>(p), remaining);
        if (n == LIBSSH2_ERROR_EAGAIN) {
            if (WaitOnSocket(5000) <= 0) {
                RejectDeferred(cmd.deferred, "channel_write timeout");
                return;
            }
            continue;
        }
        if (n < 0) {
            RejectDeferred(cmd.deferred, SessionErr(session_, "channel_write"));
            return;
        }
        p += n; written += static_cast<size_t>(n); remaining -= static_cast<size_t>(n);
    }
    int w = static_cast<int>(written);
    ResolveDeferred(cmd.deferred, [w](napi_env env) {
        napi_value v; napi_create_int32(env, w, &v); return v;
    });
}

void SshSession::HandleResizePty(Command& cmd) {
    auto it = channels_.find(cmd.channelId);
    if (it == channels_.end()) { RejectDeferred(cmd.deferred, "channel not found"); return; }
    int rc;
    while ((rc = libssh2_channel_request_pty_size(it->second.ch, cmd.cols, cmd.rows))
           == LIBSSH2_ERROR_EAGAIN) {
        if (WaitOnSocket(5000) <= 0) { RejectDeferred(cmd.deferred, "resize timeout"); return; }
    }
    if (rc != 0) {
        RejectDeferred(cmd.deferred, SessionErr(session_, "request_pty_size"));
        return;
    }
    ResolveDeferred(cmd.deferred, {});
}

void SshSession::HandleChannelClose(Command& cmd) {
    auto it = channels_.find(cmd.channelId);
    if (it == channels_.end()) { RejectDeferred(cmd.deferred, "channel not found"); return; }
    libssh2_channel_close(it->second.ch);
    int exitCode = libssh2_channel_get_exit_status(it->second.ch);
    libssh2_channel_free(it->second.ch);
    channels_.erase(it);
    int ec = exitCode;
    int cid = cmd.channelId;
    int sid = sessionId_;
    auto closedEv = std::make_unique<TsfnEvent>();
    closedEv->kind = TsfnEvent::Kind::ChannelClosed;
    closedEv->sessionId = sid;
    closedEv->channelId = cid;
    closedEv->exitCode = ec;
    PostTsfnEvent(std::move(closedEv));
    ResolveDeferred(cmd.deferred, {});
}

void SshSession::TeardownChannel(int channelId, int exitCode, bool emitClosed) {
    auto it = channels_.find(channelId);
    if (it == channels_.end()) return;
    if (it->second.ch) {
        libssh2_channel_close(it->second.ch);
        libssh2_channel_free(it->second.ch);
    }
    if (emitClosed) {
        auto ev = std::make_unique<TsfnEvent>();
        ev->kind = TsfnEvent::Kind::ChannelClosed;
        ev->sessionId = sessionId_;
        ev->channelId = channelId;
        ev->exitCode = exitCode;
        PostTsfnEvent(std::move(ev));
    }
    channels_.erase(it);
}

void SshSession::PumpChannels() {
    char buf[4096];
    std::vector<int> toRemove;
    for (auto& [cid, info] : channels_) {
        // stdout
        for (;;) {
            ssize_t n = libssh2_channel_read(info.ch, buf, sizeof(buf));
            if (n == LIBSSH2_ERROR_EAGAIN) break;
            if (n <= 0) break;
            if (info.isShell) {
                auto ev = std::make_unique<TsfnEvent>();
                ev->kind = TsfnEvent::Kind::ChannelData;
                ev->sessionId = sessionId_;
                ev->channelId = cid;
                ev->data.assign(buf, buf + n);
                PostTsfnEvent(std::move(ev));
            } else {
                info.buffer.insert(info.buffer.end(), buf, buf + n);
            }
        }
        // stderr (merge for shell, append to exec buffer)
        for (;;) {
            ssize_t n = libssh2_channel_read_stderr(info.ch, buf, sizeof(buf));
            if (n == LIBSSH2_ERROR_EAGAIN) break;
            if (n <= 0) break;
            if (info.isShell) {
                auto ev = std::make_unique<TsfnEvent>();
                ev->kind = TsfnEvent::Kind::ChannelData;
                ev->sessionId = sessionId_;
                ev->channelId = cid;
                ev->data.assign(buf, buf + n);
                PostTsfnEvent(std::move(ev));
            } else {
                info.buffer.insert(info.buffer.end(), buf, buf + n);
            }
        }
        if (!info.sawEof && libssh2_channel_eof(info.ch)) {
            info.sawEof = true;
            if (info.isShell) {
                auto ev = std::make_unique<TsfnEvent>();
                ev->kind = TsfnEvent::Kind::ChannelEof;
                ev->sessionId = sessionId_;
                ev->channelId = cid;
                PostTsfnEvent(std::move(ev));
            } else {
                int exitCode = libssh2_channel_get_exit_status(info.ch);
                std::vector<uint8_t> output = std::move(info.buffer);
                ResolveDeferred(info.pendingDeferred, [output, exitCode](napi_env env) {
                    napi_value obj;
                    napi_create_object(env, &obj);
                    SetArrayBuffer(env, obj, "output", output);
                    SetInt32(env, obj, "exitCode", exitCode);
                    return obj;
                });
                info.pendingDeferred = nullptr;
                toRemove.push_back(cid);
            }
        }
    }
    for (int cid : toRemove) TeardownChannel(cid, 0, /*emitClosed=*/false);
}

}
