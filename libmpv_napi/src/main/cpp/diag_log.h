#ifndef MPV_NAPI_DIAG_LOG_H
#define MPV_NAPI_DIAG_LOG_H

#include <napi/native_api.h>

// Native -> ArkTS diagnostics log bridge.
//
// The in-app log exporter (entry AppHilog) only captures ArkTS-side hilog
// output; native OH_LOG_Print lines never reach it. For black-screen
// diagnosis we need the native playback pipeline's key events (wid routing,
// VPE super-resolution chain transitions, mpv core warnings, mpv API
// failures) inside the exported app log. mpv_diag::Log() mirrors a
// printf-style line into a threadsafe JS callback installed once via
// setDiagLogListener().
//
// Call-site rules:
// - Low-frequency, high-signal events only: lifecycle transitions, failures,
//   render-path decisions. Never per-frame/per-poll output.
// - Without an installed listener Log() is a cheap no-op.

namespace mpv_diag {

/** printf-style log line delivered to the JS listener (no-op without one). */
void Log(const char* format, ...) __attribute__((format(printf, 1, 2)));

/**
 * NAPI export: setDiagLogListener((line: string) => void). Install or
 * replace the process-wide listener; pass undefined/null to detach.
 * Callable from any thread; the callback always runs on the JS thread.
 */
napi_value SetDiagLogListener(napi_env env, napi_callback_info info);

} // namespace mpv_diag

#endif
