#pragma once

#include "napi/native_api.h"

#include <atomic>
#include <condition_variable>
#include <cstdint>
#include <functional>
#include <memory>
#include <mutex>
#include <queue>
#include <string>
#include <thread>
#include <unordered_map>
#include <vector>

struct _LIBSSH2_SESSION;
struct _LIBSSH2_CHANNEL;

namespace aissh::core {

// ---- TSFN event envelope: posted from worker thread, consumed on JS thread.
struct TsfnEvent {
    enum class Kind {
        ResolvePromise,
        RejectPromise,
        ChannelData,
        ChannelEof,
        ChannelClosed,
        SignRequest,
    };
    Kind kind;

    // For ResolvePromise / RejectPromise:
    napi_deferred deferred = nullptr;
    std::function<napi_value(napi_env)> resultBuilder;  // resolve
    std::string errorMessage;                            // reject

    // For ChannelData / ChannelEof / ChannelClosed:
    int sessionId = -1;
    int channelId = -1;
    std::vector<uint8_t> data;
    int exitCode = -1;

    // For SignRequest (publickey auth signature bridge, M6):
    int requestId = -1;   // JS-minted id, echoed back via sshSubmitSignature
    std::string algo;     // negotiated signature algorithm, e.g. "ssh-ed25519"
    // `data` (above) carries the payload libssh2 wants signed.
};

// Submit an event to the global TSFN. Blocks if the TSFN queue is at high water,
// providing natural backpressure: when JS is slow, the worker stalls on enqueue,
// which stalls libssh2 reads, which shrinks the TCP window. (Architecture §11 #7.)
void PostTsfnEvent(std::unique_ptr<TsfnEvent> ev);

// Lazily create the singleton TSFN. Called once on first NAPI entry that needs it.
void EnsureGlobalTsfn(napi_env env);

// ---- Commands sent from JS-side NAPI to a session's worker thread.
enum class CmdKind {
    Connect, AuthPassword, AuthPublicKey, OpenShell, Exec,
    ChannelWrite, ResizePty, ChannelClose,
    Shutdown,
};

struct Command {
    CmdKind kind;
    napi_deferred deferred = nullptr;

    // Connect
    std::string host;
    uint16_t port = 22;
    int timeoutMs = 15000;

    // AuthPassword / AuthPublicKey
    std::string user;
    std::string password;

    // AuthPublicKey: OpenSSH-format public key line ("<type> <base64> [comment]")
    // and the JS-minted signature bridge id.
    std::string publicKeyOpenSsh;
    int requestId = -1;

    // OpenShell
    std::string term;
    uint32_t cols = 80;
    uint32_t rows = 24;

    // Exec
    std::string execCmd;

    // ChannelWrite / ResizePty / ChannelClose
    int channelId = -1;

    // ChannelWrite
    std::vector<uint8_t> writeData;
};

// One session owns one worker thread that drives libssh2 non-blocking.
class SshSession {
public:
    explicit SshSession(int sessionId);
    ~SshSession();

    SshSession(const SshSession&) = delete;
    SshSession& operator=(const SshSession&) = delete;

    int Id() const { return sessionId_; }

    // Thread-safe: callers may post from JS thread.
    void Post(std::unique_ptr<Command> cmd);

    // Thread-safe (JS thread): deliver the signature produced by the JS signer
    // for the pending AuthPublicKey request `requestId`. Passing data == nullptr
    // (or len == 0) with a non-empty `error` marks the signer as failed.
    // Returns 0 when delivered, -1 when no matching request is pending
    // (unknown id, already answered, or cancelled) — the safe-reject path.
    int SubmitSignature(int requestId, const uint8_t* data, size_t len,
                        const std::string& error);

private:
    void WorkerLoop();
    void Wake();
    void DrainWake();
    int  WaitOnSocket(int timeoutMs);

    void HandleCommand(Command& cmd);
    void HandleConnect(Command& cmd);
    void HandleAuthPassword(Command& cmd);
    void HandleAuthPublicKey(Command& cmd);
    void HandleOpenShell(Command& cmd);
    void HandleExec(Command& cmd);
    void HandleChannelWrite(Command& cmd);
    void HandleResizePty(Command& cmd);
    void HandleChannelClose(Command& cmd);

    void PumpChannels();
    void TeardownChannel(int channelId, int exitCode, bool emitClosed);
    void RejectOutstanding(const std::string& reason);

    // Invalidate and wake any pending signature wait (disconnect / shutdown).
    void CancelPendingSign();

    void ResolveDeferred(napi_deferred d, std::function<napi_value(napi_env)> builder);
    void RejectDeferred(napi_deferred d, const std::string& message);

    int sessionId_;
    int fd_ = -1;
    _LIBSSH2_SESSION* session_ = nullptr;

    struct ChannelInfo {
        _LIBSSH2_CHANNEL* ch = nullptr;
        bool isShell = false;             // true: stream events; false (exec): buffer + resolve on EOF
        std::vector<uint8_t> buffer;       // for exec
        napi_deferred pendingDeferred = nullptr;  // for exec
        bool sawEof = false;
    };
    int nextChannelId_ = 1;
    std::unordered_map<int, ChannelInfo> channels_;

    int wakeRead_ = -1;
    int wakeWrite_ = -1;

    std::mutex cmdMutex_;
    std::queue<std::unique_ptr<Command>> cmdQueue_;

    // Publickey auth signature bridge (M6): the worker thread waits here while
    // the JS thread delivers via SubmitSignature. All fields are guarded by mu.
    // requestId == -1 means "no request pending": any submit then mismatches
    // and is safely rejected. requestId is invalidated on every terminal
    // transition (answered / timed out / cancelled), so late submits fail fast.
    struct PendingSign {
        std::mutex mu;
        std::condition_variable cv;
        int requestId = -1;
        bool completed = false;              // a result has been delivered
        bool cancelled = false;              // session is going away
        bool signerFailed = false;           // delivered result is an error
        std::string error;                   // signer failure detail
        std::vector<uint8_t> signature;      // delivered signature (when !signerFailed)
    };
    PendingSign pendingSign_;

    std::atomic<bool> shutdown_{false};
    std::thread worker_;
};

}
