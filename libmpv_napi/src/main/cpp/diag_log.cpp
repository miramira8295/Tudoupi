#include "diag_log.h"

#include <cstdarg>
#include <cstdio>
#include <new>
#include <mutex>
#include <string>

namespace mpv_diag {

namespace {

std::mutex gDiagMutex;
napi_threadsafe_function gDiagTsfn = nullptr;

struct DiagPayload {
    std::string line;
};

void CallJsDiag(napi_env env, napi_value jsCallback, void* /*context*/, void* data)
{
    // JS thread: marshal one pre-formatted line. Ownership of data is always
    // ours to release, even when the call cannot be made.
    auto* payload = static_cast<DiagPayload*>(data);
    if (payload != nullptr) {
        if (env != nullptr && jsCallback != nullptr) {
            napi_value lineValue = nullptr;
            if (napi_create_string_utf8(env, payload->line.c_str(), payload->line.size(), &lineValue) == napi_ok
                && lineValue != nullptr) {
                napi_value undefined = nullptr;
                napi_get_undefined(env, &undefined);
                napi_call_function(env, undefined, jsCallback, 1, &lineValue, nullptr);
            }
        }
        delete payload;
    }
}

} // namespace

void Log(const char* format, ...)
{
    char buffer[1024];
    va_list args;
    va_start(args, format);
    const int written = std::vsnprintf(buffer, sizeof(buffer), format, args);
    va_end(args);
    if (written <= 0) {
        return;
    }
    const size_t length = static_cast<size_t>(written) < sizeof(buffer)
        ? static_cast<size_t>(written)
        : sizeof(buffer) - 1;
    std::lock_guard<std::mutex> lock(gDiagMutex);
    if (gDiagTsfn == nullptr) {
        return;
    }
    auto* payload = new (std::nothrow) DiagPayload{std::string(buffer, length)};
    if (payload == nullptr) {
        return;
    }
    // Nonblocking: a full queue (64) drops the line instead of stalling a
    // playback thread; teardown never blocks on a busy producer either.
    if (napi_call_threadsafe_function(gDiagTsfn, payload, napi_tsfn_nonblocking) != napi_ok) {
        delete payload;
    }
}

napi_value SetDiagLogListener(napi_env env, napi_callback_info info)
{
    size_t argc = 1;
    napi_value args[1];
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
    napi_value callback = argc > 0 ? args[0] : nullptr;
    napi_valuetype type = napi_undefined;
    if (callback == nullptr || napi_typeof(env, callback, &type) != napi_ok
        || (type != napi_function && type != napi_undefined && type != napi_null)) {
        napi_throw_type_error(env, nullptr, "setDiagLogListener requires a function or undefined");
        napi_value undefined = nullptr;
        napi_get_undefined(env, &undefined);
        return undefined;
    }

    napi_threadsafe_function next = nullptr;
    if (type == napi_function) {
        napi_value resourceName = nullptr;
        napi_create_string_utf8(env, "mpvDiagLog", NAPI_AUTO_LENGTH, &resourceName);
        if (napi_create_threadsafe_function(env, callback, nullptr, resourceName, 64, 1, nullptr,
                                            nullptr, nullptr, CallJsDiag, &next) != napi_ok
            || next == nullptr) {
            napi_throw_error(env, nullptr, "create diag log threadsafe function failed");
            napi_value undefined = nullptr;
            napi_get_undefined(env, &undefined);
            return undefined;
        }
    }
    napi_threadsafe_function previous = nullptr;
    {
        // Swap under the lock: Log() from any thread never sees a stale tsfn.
        std::lock_guard<std::mutex> lock(gDiagMutex);
        previous = gDiagTsfn;
        gDiagTsfn = next;
    }
    if (previous != nullptr) {
        // Graceful release: queued lines still drain to the old callback.
        napi_release_threadsafe_function(previous, napi_tsfn_release);
    }
    napi_value undefined = nullptr;
    napi_get_undefined(env, &undefined);
    return undefined;
}

} // namespace mpv_diag
