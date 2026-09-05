#pragma once

#include "napi/native_api.h"

namespace aissh::napi {

void RegisterProbeBindings(napi_env env, napi_value exports);
void RegisterSshBindings(napi_env env, napi_value exports);

}
