#pragma once

#include "napi/native_api.h"
#include <cstdint>

using OwnerLookup = int (*)(uint64_t, int, const char *, int, const char *, int, char *, int);
using SetOwnerFinder = void (*)(OwnerLookup, uint64_t);

napi_value RegisterOwnerFinder(napi_env env, napi_callback_info info, SetOwnerFinder setter);
napi_value UnregisterOwnerFinder(napi_env env, napi_callback_info info);
