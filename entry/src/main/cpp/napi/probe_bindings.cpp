#include "napi/bindings.h"
#include "platform/SocketPosix.h"

#include <cstring>
#include <string>
#include <vector>

namespace aissh::napi {

namespace {

napi_value PingNative(napi_env env, napi_callback_info info) {
    size_t argc = 1;
    napi_value args[1] = {nullptr};
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);

    size_t strSize = 0;
    napi_get_value_string_utf8(env, args[0], nullptr, 0, &strSize);
    std::string input(strSize, '\0');
    size_t copied = 0;
    napi_get_value_string_utf8(env, args[0], input.data(), strSize + 1, &copied);

    const std::string out = "pong:" + input;
    napi_value result = nullptr;
    napi_create_string_utf8(env, out.c_str(), out.size(), &result);
    return result;
}

// ---- tcpEcho ----

struct TcpEchoContext {
    napi_async_work asyncWork = nullptr;
    napi_deferred deferred = nullptr;

    std::string host;
    uint16_t port = 0;
    std::vector<uint8_t> payload;

    std::vector<uint8_t> response;
    bool ok = false;
    std::string errorMessage;
};

void ExecuteTcpEcho(napi_env /*env*/, void* data) {
    auto* ctx = static_cast<TcpEchoContext*>(data);
    ctx->ok = aissh::platform::TcpEcho(
        ctx->host, ctx->port, ctx->payload, ctx->response, ctx->errorMessage);
}

void CompleteTcpEcho(napi_env env, napi_status status, void* data) {
    auto* ctx = static_cast<TcpEchoContext*>(data);
    if (status == napi_ok && ctx->ok) {
        napi_value out = nullptr;
        void* abData = nullptr;
        napi_create_arraybuffer(env, ctx->response.size(), &abData, &out);
        if (!ctx->response.empty()) {
            std::memcpy(abData, ctx->response.data(), ctx->response.size());
        }
        napi_resolve_deferred(env, ctx->deferred, out);
    } else {
        napi_value err = nullptr;
        napi_value msg = nullptr;
        const std::string& m = ctx->ok ? std::string("async work failed") : ctx->errorMessage;
        napi_create_string_utf8(env, m.c_str(), m.size(), &msg);
        napi_create_error(env, nullptr, msg, &err);
        napi_reject_deferred(env, ctx->deferred, err);
    }
    napi_delete_async_work(env, ctx->asyncWork);
    delete ctx;
}

napi_value TcpEcho(napi_env env, napi_callback_info info) {
    size_t argc = 3;
    napi_value args[3] = {nullptr};
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);

    auto* ctx = new TcpEchoContext();

    size_t hostLen = 0;
    napi_get_value_string_utf8(env, args[0], nullptr, 0, &hostLen);
    ctx->host.resize(hostLen);
    size_t copied = 0;
    napi_get_value_string_utf8(env, args[0], ctx->host.data(), hostLen + 1, &copied);

    int32_t portInt = 0;
    napi_get_value_int32(env, args[1], &portInt);
    ctx->port = static_cast<uint16_t>(portInt);

    void* abData = nullptr;
    size_t abLen = 0;
    napi_get_arraybuffer_info(env, args[2], &abData, &abLen);
    ctx->payload.assign(static_cast<uint8_t*>(abData),
                        static_cast<uint8_t*>(abData) + abLen);

    napi_value promise = nullptr;
    napi_create_promise(env, &ctx->deferred, &promise);

    napi_value resourceName = nullptr;
    napi_create_string_utf8(env, "TcpEcho", NAPI_AUTO_LENGTH, &resourceName);
    napi_create_async_work(env, nullptr, resourceName,
                           ExecuteTcpEcho, CompleteTcpEcho, ctx,
                           &ctx->asyncWork);
    napi_queue_async_work(env, ctx->asyncWork);
    return promise;
}

}

void RegisterProbeBindings(napi_env env, napi_value exports) {
    napi_property_descriptor desc[] = {
        {"pingNative", nullptr, PingNative, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"tcpEcho", nullptr, TcpEcho, nullptr, nullptr, nullptr, napi_default, nullptr},
    };
    napi_define_properties(env, exports, sizeof(desc) / sizeof(desc[0]), desc);
}

}
