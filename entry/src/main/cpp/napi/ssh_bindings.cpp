#include "napi/bindings.h"
#include "core/SshSession.h"

#include <atomic>
#include <cstring>
#include <memory>
#include <mutex>
#include <string>
#include <unordered_map>
#include <vector>

namespace aissh::napi {

namespace {

// ============ session registry ============
//
// Sessions are created by sshConnect and removed by sshDisconnect. The session
// owns its worker thread; destruction joins it. The map is mutex-protected
// since NAPI calls from different libuv worker invocations may collide on the
// JS thread? — they don't, NAPI calls always run on JS thread — but listed
// access from worker threads (none currently, but defensive) needs protection.

std::mutex g_sessionMutex;
std::unordered_map<int, std::unique_ptr<core::SshSession>> g_sessions;
std::atomic<int> g_sessionCounter{1};

int CreateSession() {
    int id = g_sessionCounter.fetch_add(1);
    auto s = std::make_unique<core::SshSession>(id);
    std::lock_guard<std::mutex> lk(g_sessionMutex);
    g_sessions[id] = std::move(s);
    return id;
}

core::SshSession* GetSession(int id) {
    std::lock_guard<std::mutex> lk(g_sessionMutex);
    auto it = g_sessions.find(id);
    return it == g_sessions.end() ? nullptr : it->second.get();
}

std::unique_ptr<core::SshSession> RemoveSession(int id) {
    std::lock_guard<std::mutex> lk(g_sessionMutex);
    auto it = g_sessions.find(id);
    if (it == g_sessions.end()) return nullptr;
    auto p = std::move(it->second);
    g_sessions.erase(it);
    return p;
}

// ============ arg helpers ============

std::string ReadString(napi_env env, napi_value v) {
    size_t len = 0;
    napi_get_value_string_utf8(env, v, nullptr, 0, &len);
    std::string out(len, '\0');
    size_t copied = 0;
    napi_get_value_string_utf8(env, v, out.data(), len + 1, &copied);
    return out;
}
int32_t ReadInt32(napi_env env, napi_value v) {
    int32_t out = 0;
    napi_get_value_int32(env, v, &out);
    return out;
}
uint32_t ReadUint32(napi_env env, napi_value v) {
    uint32_t out = 0;
    napi_get_value_uint32(env, v, &out);
    return out;
}

napi_value MakePromise(napi_env env, napi_deferred* out) {
    napi_value promise = nullptr;
    napi_create_promise(env, out, &promise);
    return promise;
}

napi_value RejectImmediate(napi_env env, const std::string& message) {
    napi_deferred d = nullptr;
    napi_value promise = nullptr;
    napi_create_promise(env, &d, &promise);
    napi_value err, msg;
    napi_create_string_utf8(env, message.c_str(), message.size(), &msg);
    napi_create_error(env, nullptr, msg, &err);
    napi_reject_deferred(env, d, err);
    return promise;
}

// ============ sshConnect ============

napi_value SshConnect(napi_env env, napi_callback_info info) {
    core::EnsureGlobalTsfn(env);

    size_t argc = 2;
    napi_value args[2];
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);

    int id = CreateSession();
    core::SshSession* s = GetSession(id);

    auto cmd = std::make_unique<core::Command>();
    cmd->kind = core::CmdKind::Connect;
    cmd->host = ReadString(env, args[0]);
    cmd->port = static_cast<uint16_t>(ReadInt32(env, args[1]));
    napi_value promise = MakePromise(env, &cmd->deferred);
    s->Post(std::move(cmd));
    return promise;
}

// ============ sshAuthPassword ============

napi_value SshAuthPassword(napi_env env, napi_callback_info info) {
    size_t argc = 3;
    napi_value args[3];
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);

    int sid = ReadInt32(env, args[0]);
    core::SshSession* s = GetSession(sid);
    if (!s) return RejectImmediate(env, "session not found");

    auto cmd = std::make_unique<core::Command>();
    cmd->kind = core::CmdKind::AuthPassword;
    cmd->user = ReadString(env, args[1]);
    cmd->password = ReadString(env, args[2]);
    napi_value promise = MakePromise(env, &cmd->deferred);
    s->Post(std::move(cmd));
    return promise;
}

// ============ sshAuthPublicKey (M6) ============
//
// Raw bridge API: the JS wrapper (core/napi/NativeSsh.ets) mints `requestId`, 
// holds the signer callback, and answers the 'sign' event via sshSubmitSignature.
// The private key never leaves HUKS (architecture §2). The 4th argument must 
// be the numeric requestId — passing the signer function here is a misuse we 
// reject with guidance instead of hanging for the bridge timeout.

napi_value SshAuthPublicKey(napi_env env, napi_callback_info info) {
    core::EnsureGlobalTsfn(env);
    size_t argc = 4;
    napi_value args[4];
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
    if (argc < 4) {
        return RejectImmediate(env,
            "sshAuthPublicKey expects (session, user, publicKeyOpenSsh, requestId)");
    }
    napi_valuetype t = napi_undefined;
    if (napi_typeof(env, args[3], &t) != napi_ok || t != napi_number) {
        return RejectImmediate(env,
            "sshAuthPublicKey: 4th argument must be the requestId number; "
            "use the signer-shaped wrapper in core/napi/NativeSsh.ets");
    }

    int sid = ReadInt32(env, args[0]);
    core::SshSession* s = GetSession(sid);
    if (!s) return RejectImmediate(env, "session not found");

    auto cmd = std::make_unique<core::Command>();
    cmd->kind = core::CmdKind::AuthPublicKey;
    cmd->user = ReadString(env, args[1]);
    cmd->publicKeyOpenSsh = ReadString(env, args[2]);
    cmd->requestId = ReadInt32(env, args[3]);
    napi_value promise = MakePromise(env, &cmd->deferred);
    s->Post(std::move(cmd));
    return promise;
}

// ============ sshSubmitSignature (M6) ============
//
// JS answers a 'sign' event: `signature` is the raw HUKS signature, or null 
// when the signer failed. Unknown/stale requestIds are safely rejected.

napi_value SshSubmitSignature(napi_env env, napi_callback_info info) {
    size_t argc = 3;
    napi_value args[3];
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
    if (argc < 3) {
        return RejectImmediate(env,
            "sshSubmitSignature expects (session, requestId, signature|null)");
    }

    int sid = ReadInt32(env, args[0]);
    core::SshSession* s = GetSession(sid);
    if (!s) return RejectImmediate(env, "session not found");

    int requestId = ReadInt32(env, args[1]);

    std::vector<uint8_t> sig;
    std::string failReason;
    bool haveSig = false;
    napi_valuetype t = napi_undefined;
    if (napi_typeof(env, args[2], &t) != napi_ok) {
        return RejectImmediate(env, "sshSubmitSignature: cannot inspect signature argument");
    }
    if (t == napi_null || t == napi_undefined) {
        failReason = "signer returned no signature";
    } else {
        void* abData = nullptr;
        size_t abLen = 0;
        if (napi_get_arraybuffer_info(env, args[2], &abData, &abLen) != napi_ok) {
            return RejectImmediate(env,
                "sshSubmitSignature: signature must be an ArrayBuffer or null");
        }
        if (abLen == 0) {
            failReason = "signer returned an empty signature";
        } else {
            sig.assign(static_cast<uint8_t*>(abData),
                       static_cast<uint8_t*>(abData) + abLen);
            haveSig = true;
        }
    }

    int rc = s->SubmitSignature(requestId, haveSig ? sig.data() : nullptr,
                                haveSig ? sig.size() : 0, failReason);
    if (rc != 0) {
        return RejectImmediate(env,
            "no pending signature request " + std::to_string(requestId) +
            " on session " + std::to_string(sid));
    }

    napi_deferred d = nullptr;
    napi_value promise = nullptr;
    napi_create_promise(env, &d, &promise);
    napi_value undef;
    napi_get_undefined(env, &undef);
    napi_resolve_deferred(env, d, undef);
    return promise;
}

// ============ sshExec (M3-compatible) ============

napi_value SshExec(napi_env env, napi_callback_info info) {
    size_t argc = 2;
    napi_value args[2];
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);

    int sid = ReadInt32(env, args[0]);
    core::SshSession* s = GetSession(sid);
    if (!s) return RejectImmediate(env, "session not found");

    auto cmd = std::make_unique<core::Command>();
    cmd->kind = core::CmdKind::Exec;
    cmd->execCmd = ReadString(env, args[1]);
    napi_value promise = MakePromise(env, &cmd->deferred);
    s->Post(std::move(cmd));
    return promise;
}

// ============ sshOpenShell ============

napi_value SshOpenShell(napi_env env, napi_callback_info info) {
    size_t argc = 4;
    napi_value args[4];
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);

    int sid = ReadInt32(env, args[0]);
    core::SshSession* s = GetSession(sid);
    if (!s) return RejectImmediate(env, "session not found");

    auto cmd = std::make_unique<core::Command>();
    cmd->kind = core::CmdKind::OpenShell;
    cmd->term = ReadString(env, args[1]);
    cmd->cols = ReadUint32(env, args[2]);
    cmd->rows = ReadUint32(env, args[3]);
    napi_value promise = MakePromise(env, &cmd->deferred);
    s->Post(std::move(cmd));
    return promise;
}

// ============ sshChannelWrite ============

napi_value SshChannelWrite(napi_env env, napi_callback_info info) {
    size_t argc = 3;
    napi_value args[3];
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);

    int sid = ReadInt32(env, args[0]);
    core::SshSession* s = GetSession(sid);
    if (!s) return RejectImmediate(env, "session not found");

    auto cmd = std::make_unique<core::Command>();
    cmd->kind = core::CmdKind::ChannelWrite;
    cmd->channelId = ReadInt32(env, args[1]);

    void* abData = nullptr;
    size_t abLen = 0;
    napi_get_arraybuffer_info(env, args[2], &abData, &abLen);
    cmd->writeData.assign(static_cast<uint8_t*>(abData),
                          static_cast<uint8_t*>(abData) + abLen);
    napi_value promise = MakePromise(env, &cmd->deferred);
    s->Post(std::move(cmd));
    return promise;
}

// ============ sshResizePty ============

napi_value SshResizePty(napi_env env, napi_callback_info info) {
    size_t argc = 4;
    napi_value args[4];
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);

    int sid = ReadInt32(env, args[0]);
    core::SshSession* s = GetSession(sid);
    if (!s) return RejectImmediate(env, "session not found");

    auto cmd = std::make_unique<core::Command>();
    cmd->kind = core::CmdKind::ResizePty;
    cmd->channelId = ReadInt32(env, args[1]);
    cmd->cols = ReadUint32(env, args[2]);
    cmd->rows = ReadUint32(env, args[3]);
    napi_value promise = MakePromise(env, &cmd->deferred);
    s->Post(std::move(cmd));
    return promise;
}

// ============ sshChannelClose ============

napi_value SshChannelClose(napi_env env, napi_callback_info info) {
    size_t argc = 2;
    napi_value args[2];
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);

    int sid = ReadInt32(env, args[0]);
    core::SshSession* s = GetSession(sid);
    if (!s) return RejectImmediate(env, "session not found");

    auto cmd = std::make_unique<core::Command>();
    cmd->kind = core::CmdKind::ChannelClose;
    cmd->channelId = ReadInt32(env, args[1]);
    napi_value promise = MakePromise(env, &cmd->deferred);
    s->Post(std::move(cmd));
    return promise;
}

// ============ sshDisconnect ============
//
// Synchronously removes the session from the registry; unique_ptr destruction
// signals the worker thread to shutdown and joins it. JS gets a resolved
// undefined promise once the worker has exited. We use a small async-work
// shim so we don't block the JS thread on thread.join().

struct DisconnectShim {
    napi_async_work asyncWork = nullptr;
    napi_deferred deferred = nullptr;
    int sessionId = -1;
};

void ExecuteDisconnect(napi_env, void* data) {
    auto* s = static_cast<DisconnectShim*>(data);
    (void)RemoveSession(s->sessionId);  // unique_ptr dtor joins worker
}

void CompleteDisconnect(napi_env env, napi_status, void* data) {
    auto* s = static_cast<DisconnectShim*>(data);
    napi_value undef; napi_get_undefined(env, &undef);
    napi_resolve_deferred(env, s->deferred, undef);
    napi_delete_async_work(env, s->asyncWork);
    delete s;
}

napi_value SshDisconnect(napi_env env, napi_callback_info info) {
    size_t argc = 1;
    napi_value args[1];
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);

    auto* shim = new DisconnectShim();
    shim->sessionId = ReadInt32(env, args[0]);
    napi_value promise = MakePromise(env, &shim->deferred);

    napi_value name;
    napi_create_string_utf8(env, "SshDisconnect", NAPI_AUTO_LENGTH, &name);
    napi_create_async_work(env, nullptr, name, ExecuteDisconnect, CompleteDisconnect,
                           shim, &shim->asyncWork);
    napi_queue_async_work(env, shim->asyncWork);
    return promise;
}

// ============ addEventListener / removeEventListener ============

extern "C" int  aissh_add_listener(napi_env env, napi_value fn);
extern "C" void aissh_remove_listener(napi_env env, int id);

napi_value AddEventListener(napi_env env, napi_callback_info info) {
    core::EnsureGlobalTsfn(env);
    size_t argc = 1;
    napi_value args[1];
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
    int id = aissh_add_listener(env, args[0]);
    napi_value out;
    napi_create_int32(env, id, &out);
    return out;
}

napi_value RemoveEventListener(napi_env env, napi_callback_info info) {
    size_t argc = 1;
    napi_value args[1];
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
    int32_t id = ReadInt32(env, args[0]);
    aissh_remove_listener(env, id);
    napi_value undef; napi_get_undefined(env, &undef);
    return undef;
}

}

void RegisterSshBindings(napi_env env, napi_value exports) {
    napi_property_descriptor desc[] = {
        {"sshConnect",         nullptr, SshConnect,         nullptr, nullptr, nullptr, napi_default, nullptr},
        {"sshAuthPassword",    nullptr, SshAuthPassword,    nullptr, nullptr, nullptr, napi_default, nullptr},
        {"sshAuthPublicKey",   nullptr, SshAuthPublicKey,   nullptr, nullptr, nullptr, napi_default, nullptr},
        {"sshSubmitSignature", nullptr, SshSubmitSignature, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"sshExec",            nullptr, SshExec,            nullptr, nullptr, nullptr, napi_default, nullptr},
        {"sshOpenShell",       nullptr, SshOpenShell,       nullptr, nullptr, nullptr, napi_default, nullptr},
        {"sshChannelWrite",    nullptr, SshChannelWrite,    nullptr, nullptr, nullptr, napi_default, nullptr},
        {"sshResizePty",       nullptr, SshResizePty,       nullptr, nullptr, nullptr, napi_default, nullptr},
        {"sshChannelClose",    nullptr, SshChannelClose,    nullptr, nullptr, nullptr, napi_default, nullptr},
        {"sshDisconnect",      nullptr, SshDisconnect,      nullptr, nullptr, nullptr, napi_default, nullptr},
        {"addEventListener",   nullptr, AddEventListener,   nullptr, nullptr, nullptr, napi_default, nullptr},
        {"removeEventListener",nullptr, RemoveEventListener,nullptr, nullptr, nullptr, napi_default, nullptr},
    };
    napi_define_properties(env, exports, sizeof(desc) / sizeof(desc[0]), desc);
}

}
