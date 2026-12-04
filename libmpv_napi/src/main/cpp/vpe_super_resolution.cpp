#include "vpe_super_resolution.h"

#include "diag_log.h"

#include <atomic>
#include <dlfcn.h>
#include <hilog/log.h>
#include <native_window/external_window.h>
#include <mutex>
#include <new>
#include <unistd.h>

namespace vpe_sr {

namespace {

// VideoProcessing_ErrorCode values used here (video_processing_types.h).
constexpr int32_t kVideoProcessingSuccess = 0;
// VIDEO_DETAIL_ENHANCER_QUALITY_LEVEL_HIGH.
constexpr int32_t kDetailEnhancerQualityHigh = 3;

// dlsym'd entry points. Kept as plain function-pointer types so this
// translation unit never includes the VPE headers (and never links
// libvideo_processing.so at build time).
using VpeInitializeEnvironmentFn = int32_t (*)();
using VpeCreateFn = int32_t (*)(void** videoProcessor, int32_t type);
using VpeDestroyFn = int32_t (*)(void* videoProcessor);
using VpeRegisterCallbackFn = int32_t (*)(void* videoProcessor, const void* callback, void* userData);
using VpeSetSurfaceFn = int32_t (*)(void* videoProcessor, const void* window);
using VpeGetSurfaceFn = int32_t (*)(void* videoProcessor, void** window);
using VpeSetParameterFn = int32_t (*)(void* videoProcessor, const void* parameter);
using VpeStartFn = int32_t (*)(void* videoProcessor);
using VpeStopFn = int32_t (*)(void* videoProcessor);
using VpeCallbackCreateFn = int32_t (*)(void** callback);
using VpeCallbackDestroyFn = int32_t (*)(void* callback);
using VpeCallbackBindOnErrorFn = int32_t (*)(void* callback, void (*onError)(void*, int32_t, void*));
// libnative_media_core.so OH_AVFormat helpers.
using AvFormatCreateFn = void* (*)();
using AvFormatSetIntValueFn = bool (*)(void* format, const char* key, int32_t value);
using AvFormatDestroyFn = void* (*)(void* format);

struct VpeApi {
    VpeInitializeEnvironmentFn initializeEnvironment = nullptr;
    VpeCreateFn create = nullptr;
    VpeDestroyFn destroy = nullptr;
    VpeRegisterCallbackFn registerCallback = nullptr;
    VpeSetSurfaceFn setSurface = nullptr;
    VpeGetSurfaceFn getSurface = nullptr;
    VpeSetParameterFn setParameter = nullptr;
    VpeStartFn start = nullptr;
    VpeStopFn stop = nullptr;
    VpeCallbackCreateFn callbackCreate = nullptr;
    VpeCallbackDestroyFn callbackDestroy = nullptr;
    VpeCallbackBindOnErrorFn callbackBindOnError = nullptr;
    AvFormatCreateFn avFormatCreate = nullptr;
    AvFormatSetIntValueFn avFormatSetIntValue = nullptr;
    AvFormatDestroyFn avFormatDestroy = nullptr;
    /** Value of the extern const int32_t VIDEO_PROCESSING_TYPE_DETAIL_ENHANCER. */
    int32_t detailEnhancerType = 0;
    /** Value of the extern const char* VIDEO_DETAIL_ENHANCER_PARAMETER_KEY_QUALITY_LEVEL. */
    const char* qualityLevelKey = nullptr;
    bool ready = false;
};

// Bridge between the VPE error callback (userData carries the hook) and the
// caller's plain void(*)(context, code) handler.
struct VpeErrorHook {
    void* context = nullptr;
    void (*onError)(void* context, int32_t errorCode) = nullptr;
};

void OnVpeErrorTrampoline(void* /*videoProcessor*/, int32_t errorCode, void* userData)
{
    auto* hook = static_cast<VpeErrorHook*>(userData);
    if (hook != nullptr && hook->onError != nullptr) {
        hook->onError(hook->context, errorCode);
    }
}

template <typename T>
T Symbol(void* library, const char* name)
{
    return reinterpret_cast<T>(dlsym(library, name));
}

// Resolve every VPE/AVFormat entry point once. The extern-const data symbols
// (processing type, parameter key) are read through dlsym as well — their
// values live in libvideo_processing.so's data segment.
const VpeApi* GetVpeApi()
{
    static VpeApi api;
    static std::once_flag loaded;
    std::call_once(loaded, []() {
        void* library = dlopen("libvideo_processing.so", RTLD_NOW | RTLD_LOCAL);
        if (library == nullptr) {
            OH_LOG_Print(LOG_APP, LOG_INFO, 0xFF00, "mpv",
                         "VPE: libvideo_processing.so unavailable, super-resolution off");
            return;
        }
        api.initializeEnvironment = Symbol<VpeInitializeEnvironmentFn>(library, "OH_VideoProcessing_InitializeEnvironment");
        api.create = Symbol<VpeCreateFn>(library, "OH_VideoProcessing_Create");
        api.destroy = Symbol<VpeDestroyFn>(library, "OH_VideoProcessing_Destroy");
        api.registerCallback = Symbol<VpeRegisterCallbackFn>(library, "OH_VideoProcessing_RegisterCallback");
        api.setSurface = Symbol<VpeSetSurfaceFn>(library, "OH_VideoProcessing_SetSurface");
        api.getSurface = Symbol<VpeGetSurfaceFn>(library, "OH_VideoProcessing_GetSurface");
        api.setParameter = Symbol<VpeSetParameterFn>(library, "OH_VideoProcessing_SetParameter");
        api.start = Symbol<VpeStartFn>(library, "OH_VideoProcessing_Start");
        api.stop = Symbol<VpeStopFn>(library, "OH_VideoProcessing_Stop");
        api.callbackCreate = Symbol<VpeCallbackCreateFn>(library, "OH_VideoProcessingCallback_Create");
        api.callbackDestroy = Symbol<VpeCallbackDestroyFn>(library, "OH_VideoProcessingCallback_Destroy");
        api.callbackBindOnError =
            Symbol<VpeCallbackBindOnErrorFn>(library, "OH_VideoProcessingCallback_BindOnError");

        void* typeSymbol = dlsym(library, "VIDEO_PROCESSING_TYPE_DETAIL_ENHANCER");
        void* keySymbol = dlsym(library, "VIDEO_DETAIL_ENHANCER_PARAMETER_KEY_QUALITY_LEVEL");
        if (typeSymbol == nullptr || keySymbol == nullptr) {
            OH_LOG_Print(LOG_APP, LOG_WARN, 0xFF00, "mpv",
                         "VPE: detail enhancer symbols missing, super-resolution off");
            return;
        }
        api.detailEnhancerType = *static_cast<int32_t*>(typeSymbol);
        api.qualityLevelKey = *static_cast<const char* const*>(keySymbol);

        void* core = dlopen("libnative_media_core.so", RTLD_NOW | RTLD_LOCAL);
        if (core == nullptr) {
            OH_LOG_Print(LOG_APP, LOG_WARN, 0xFF00, "mpv",
                         "VPE: libnative_media_core.so unavailable, super-resolution off");
            return;
        }
        api.avFormatCreate = Symbol<AvFormatCreateFn>(core, "OH_AVFormat_Create");
        api.avFormatSetIntValue = Symbol<AvFormatSetIntValueFn>(core, "OH_AVFormat_SetIntValue");
        api.avFormatDestroy = Symbol<AvFormatDestroyFn>(core, "OH_AVFormat_Destroy");

        api.ready = api.create != nullptr && api.destroy != nullptr && api.registerCallback != nullptr
            && api.setSurface != nullptr && api.getSurface != nullptr && api.setParameter != nullptr
            && api.start != nullptr && api.stop != nullptr && api.callbackCreate != nullptr
            && api.callbackDestroy != nullptr && api.callbackBindOnError != nullptr
            && api.avFormatCreate != nullptr && api.avFormatSetIntValue != nullptr
            && api.avFormatDestroy != nullptr && api.qualityLevelKey != nullptr;
        if (!api.ready) {
            OH_LOG_Print(LOG_APP, LOG_WARN, 0xFF00, "mpv",
                         "VPE: incomplete symbol set, super-resolution off");
            return;
        }
        // Optional global env warm-up (ignore failure: Create can still work).
        if (api.initializeEnvironment != nullptr) {
            api.initializeEnvironment();
        }
    });
    return api.ready ? &api : nullptr;
}

// Release a fully or partially built chain (never touches the caller's copy).
void ReleaseChain(const VpeApi& api, VpeChain& chain)
{
    if (chain.processor != nullptr) {
        if (chain.active && api.stop != nullptr) {
            api.stop(chain.processor);
        }
        api.destroy(chain.processor);
        chain.processor = nullptr;
    }
    if (chain.callback != nullptr) {
        api.callbackDestroy(chain.callback);
        chain.callback = nullptr;
    }
    if (chain.errorHook != nullptr) {
        delete static_cast<VpeErrorHook*>(chain.errorHook);
        chain.errorHook = nullptr;
    }
    if (chain.inputWindow != nullptr) {
        OH_NativeWindow_DestroyNativeWindow(static_cast<OHNativeWindow*>(chain.inputWindow));
        chain.inputWindow = nullptr;
    }
    if (chain.outputWindow != nullptr) {
        OH_NativeWindow_DestroyNativeWindow(static_cast<OHNativeWindow*>(chain.outputWindow));
        chain.outputWindow = nullptr;
    }
    chain.inputSurfaceId = 0;
    chain.active = false;
}

napi_value ProbeVideoSuperResolution(napi_env env, napi_callback_info /*info*/)
{
    napi_value result = nullptr;
    napi_get_boolean(env, IsSupported(), &result);
    return result;
}

// Process-wide input-pipeline state, decided once by VerifyInputPipeline and
// consulted by StartChain / IsSupported afterwards.
std::atomic<bool> gPipelineVerified{false};
std::atomic<bool> gPipelineDead{false};

} // namespace

bool IsSupported()
{
    static std::once_flag probed;
    static bool supported = false;
    std::call_once(probed, []() {
        const VpeApi* api = GetVpeApi();
        if (api == nullptr) {
            return;
        }
        void* processor = nullptr;
        const int32_t error = api->create(&processor, api->detailEnhancerType);
        if (error == kVideoProcessingSuccess && processor != nullptr) {
            api->destroy(processor);
            supported = true;
        }
        OH_LOG_Print(LOG_APP, LOG_INFO, 0xFF00, "mpv",
                     "VPE: detail enhancer probe -> %{public}s (create=%{public}d)",
                     supported ? "supported" : "unsupported", error);
        mpv_diag::Log("VPE probe: %s (create=%d)", supported ? "supported" : "unsupported", error);
    });
    // Create succeeding only proves the client API surface: once the input
    // pipeline was proven dead, report unsupported from here on.
    return supported && !gPipelineDead.load();
}

bool StartChain(VpeChain& chain, uint64_t outputSurfaceId, void* onErrorContext,
                void (*onError)(void* onErrorContext, int32_t errorCode))
{
    if (chain.active) {
        return true;
    }
    if (gPipelineDead.load()) {
        // Logged when the flag was set; the caller falls back to the direct path.
        return false;
    }
    const VpeApi* api = GetVpeApi();
    if (api == nullptr || outputSurfaceId == 0 || onError == nullptr) {
        mpv_diag::Log("VPE start rejected: api=%s outputSurfaceId=%llu",
                      api == nullptr ? "unavailable" : "ok",
                      static_cast<unsigned long long>(outputSurfaceId));
        return false;
    }

    VpeChain next;
    auto* hook = new (std::nothrow) VpeErrorHook{onErrorContext, onError};
    if (hook == nullptr) {
        return false;
    }
    next.errorHook = hook;

    int32_t error = api->create(&next.processor, api->detailEnhancerType);
    if (error != kVideoProcessingSuccess || next.processor == nullptr) {
        OH_LOG_Print(LOG_APP, LOG_WARN, 0xFF00, "mpv",
                     "VPE: create detail enhancer failed (%{public}d)", error);
        mpv_diag::Log("VPE create detail enhancer failed (%d)", error);
        ReleaseChain(*api, next);
        return false;
    }
    error = api->callbackCreate(&next.callback);
    if (error != kVideoProcessingSuccess || next.callback == nullptr) {
        OH_LOG_Print(LOG_APP, LOG_WARN, 0xFF00, "mpv",
                     "VPE: callback create failed (%{public}d)", error);
        mpv_diag::Log("VPE callback create failed (%d)", error);
        ReleaseChain(*api, next);
        return false;
    }
    error = api->callbackBindOnError(next.callback, &OnVpeErrorTrampoline);
    if (error != kVideoProcessingSuccess) {
        OH_LOG_Print(LOG_APP, LOG_WARN, 0xFF00, "mpv",
                     "VPE: bind onError failed (%{public}d)", error);
        mpv_diag::Log("VPE bind onError failed (%d)", error);
        ReleaseChain(*api, next);
        return false;
    }
    // userData = the heap hook; freed in StopChain after the instance is gone.
    error = api->registerCallback(next.processor, next.callback, hook);
    if (error != kVideoProcessingSuccess) {
        OH_LOG_Print(LOG_APP, LOG_WARN, 0xFF00, "mpv",
                     "VPE: register callback failed (%{public}d)", error);
        mpv_diag::Log("VPE register callback failed (%d)", error);
        ReleaseChain(*api, next);
        return false;
    }
    error = OH_NativeWindow_CreateNativeWindowFromSurfaceId(
        outputSurfaceId, reinterpret_cast<OHNativeWindow**>(&next.outputWindow));
    if (error != 0 || next.outputWindow == nullptr) {
        OH_LOG_Print(LOG_APP, LOG_WARN, 0xFF00, "mpv",
                     "VPE: create output window from surfaceId %{public}llu failed (%{public}d)",
                     static_cast<unsigned long long>(outputSurfaceId), error);
        mpv_diag::Log("VPE create output window from surfaceId %llu failed (%d)",
                      static_cast<unsigned long long>(outputSurfaceId), error);
        ReleaseChain(*api, next);
        return false;
    }
    error = api->setSurface(next.processor, next.outputWindow);
    if (error != kVideoProcessingSuccess) {
        OH_LOG_Print(LOG_APP, LOG_WARN, 0xFF00, "mpv",
                     "VPE: set output surface failed (%{public}d)", error);
        mpv_diag::Log("VPE set output surface failed (%d)", error);
        ReleaseChain(*api, next);
        return false;
    }
    // Quality level HIGH (same-size detail enhancement, best sharpness).
    void* format = api->avFormatCreate();
    if (format != nullptr) {
        api->avFormatSetIntValue(format, api->qualityLevelKey, kDetailEnhancerQualityHigh);
        const int32_t paramError = api->setParameter(next.processor, format);
        api->avFormatDestroy(format);
        if (paramError != kVideoProcessingSuccess) {
            // Non-fatal: keep the default (LOW) quality rather than the direct path.
            OH_LOG_Print(LOG_APP, LOG_WARN, 0xFF00, "mpv",
                         "VPE: set quality level failed (%{public}d), keeping default", paramError);
        }
    }
    error = api->getSurface(next.processor, &next.inputWindow);
    if (error != kVideoProcessingSuccess || next.inputWindow == nullptr) {
        OH_LOG_Print(LOG_APP, LOG_WARN, 0xFF00, "mpv",
                     "VPE: get input surface failed (%{public}d)", error);
        mpv_diag::Log("VPE get input surface failed (%d)", error);
        ReleaseChain(*api, next);
        return false;
    }
    error = OH_NativeWindow_GetSurfaceId(static_cast<OHNativeWindow*>(next.inputWindow), &next.inputSurfaceId);
    if (error != 0 || next.inputSurfaceId == 0) {
        OH_LOG_Print(LOG_APP, LOG_WARN, 0xFF00, "mpv",
                     "VPE: input surfaceId query failed (%{public}d)", error);
        mpv_diag::Log("VPE input surfaceId query failed (%d)", error);
        ReleaseChain(*api, next);
        return false;
    }
    error = api->start(next.processor);
    if (error != kVideoProcessingSuccess) {
        OH_LOG_Print(LOG_APP, LOG_WARN, 0xFF00, "mpv",
                     "VPE: start failed (%{public}d)", error);
        mpv_diag::Log("VPE start failed (%d)", error);
        ReleaseChain(*api, next);
        return false;
    }
    next.active = true;
    chain = next;
    OH_LOG_Print(LOG_APP, LOG_INFO, 0xFF00, "mpv",
                 "VPE: super-resolution chain active, input surfaceId %{public}llu",
                 static_cast<unsigned long long>(chain.inputSurfaceId));
    mpv_diag::Log("VPE super-resolution chain active, input surfaceId %llu",
                  static_cast<unsigned long long>(chain.inputSurfaceId));
    return true;
}

void StopChain(VpeChain& chain, const char* reason)
{
    if (chain.processor == nullptr && chain.errorHook == nullptr && chain.inputWindow == nullptr
        && chain.outputWindow == nullptr) {
        chain.active = false;
        return;
    }
    const VpeApi* api = GetVpeApi();
    if (api != nullptr) {
        ReleaseChain(*api, chain);
    } else {
        // No API (should not happen for a started chain): at least drop the hook.
        delete static_cast<VpeErrorHook*>(chain.errorHook);
        chain.errorHook = nullptr;
        chain.active = false;
    }
    OH_LOG_Print(LOG_APP, LOG_INFO, 0xFF00, "mpv",
                 "VPE: super-resolution chain stopped (%{public}s)", reason);
    mpv_diag::Log("VPE super-resolution chain stopped (%s)", reason);
}

bool VerifyInputPipeline(VpeChain& chain)
{
    OHNativeWindow* window = static_cast<OHNativeWindow*>(chain.inputWindow);
    if (!chain.active || window == nullptr) {
        return false;
    }
    if (gPipelineDead.load()) {
        return false;
    }
    if (gPipelineVerified.load()) {
        return true;
    }
    OHNativeWindowBuffer* buffer = nullptr;
    int fenceFd = -1;
    const int32_t error = OH_NativeWindow_NativeWindowRequestBuffer(window, &buffer, &fenceFd);
    if (error != 0 || buffer == nullptr) {
        // The input queue has no live consumer: the VPE service never engaged
        // (all client API calls still succeed). mpv would present into this
        // dead queue and the user would see a black screen, so permanently
        // disable the chain for this process and stay on the direct path.
        gPipelineDead.store(true);
        OH_LOG_Print(LOG_APP, LOG_WARN, 0xFF00, "mpv",
                     "VPE: input pipeline verification failed (request %{public}d), "
                     "VPE disabled for this process", error);
        mpv_diag::Log("VPE input pipeline verification failed (request %d), VPE disabled for this process",
                      error);
        return false;
    }
    // Queue is alive: close the acquire fence and hand the buffer straight
    // back without rendering anything.
    if (fenceFd >= 0) {
        close(fenceFd);
    }
    OH_NativeWindow_NativeWindowAbortBuffer(window, buffer);
    gPipelineVerified.store(true);
    OH_LOG_Print(LOG_APP, LOG_INFO, 0xFF00, "mpv", "VPE: input pipeline verified live");
    mpv_diag::Log("VPE input pipeline verified live");
    return true;
}

void RegisterVpeProbeModule(napi_env env, napi_value exports)
{
    napi_property_descriptor descriptors[] = {
        {"probeVideoSuperResolution", nullptr, ProbeVideoSuperResolution, nullptr, nullptr, nullptr,
         napi_default, nullptr},
    };
    napi_define_properties(env, exports, std::size(descriptors), descriptors);
}

} // namespace vpe_sr
