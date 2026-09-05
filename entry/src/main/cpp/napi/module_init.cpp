#include "napi/native_api.h"
#include "napi/bindings.h"

EXTERN_C_START
static napi_value Init(napi_env env, napi_value exports) {
    aissh::napi::RegisterProbeBindings(env, exports);
    aissh::napi::RegisterSshBindings(env, exports);
    return exports;
}
EXTERN_C_END

static napi_module sshNapiModule = {
    .nm_version = 1,
    .nm_flags = 0,
    .nm_filename = nullptr,
    .nm_register_func = Init,
    .nm_modname = "sshnapi",
    .nm_priv = nullptr,
    .reserved = {0},
};

extern "C" __attribute__((constructor)) void RegisterSshNapiModule(void) {
    napi_module_register(&sshNapiModule);
}
