#ifndef MPV_NAPI_VPE_SUPER_RESOLUTION_H
#define MPV_NAPI_VPE_SUPER_RESOLUTION_H

#include <cstdint>
#include <napi/native_api.h>

// Huawei video super-resolution via the Video Processing Engine
// (dlopen'd libvideo_processing.so, VIDEO_PROCESSING_TYPE_DETAIL_ENHANCER):
// same-size detail enhancement of the frames mpv renders.
//
// Chain topology:
//   mpv wid -> VPE input surface -> detail enhance -> VPE output surface
//          (= OHNativeWindow created from the XComponent surfaceId)
//
// All VPE / OH_AVFormat entry points are resolved with dlsym at runtime, so no
// new link-time dependencies are introduced and unsupported devices (dlopen /
// Create failures) degrade to the direct mpv->XComponent path.

/** Opaque per-player super-resolution chain state (all handles void*). */
struct VpeChain {
    /** OH_VideoProcessing* instance. */
    void* processor = nullptr;
    /** VideoProcessing_Callback* object registered on the instance. */
    void* callback = nullptr;
    /** Internal: heap VpeErrorHook bridging the VPE error callback. */
    void* errorHook = nullptr;
    /** OHNativeWindow* VPE input surface; mpv renders into it. */
    void* inputWindow = nullptr;
    /** OHNativeWindow* created from the XComponent surfaceId; VPE renders into it. */
    void* outputWindow = nullptr;
    /** surfaceId of inputWindow; becomes mpv's wid while the chain is active. */
    uint64_t inputSurfaceId = 0;
    /** True between a successful StartChain and the matching StopChain. */
    bool active = false;
};

namespace vpe_sr {

/** Cached process-wide probe: DETAIL_ENHANCER creatable on this device. */
bool IsSupported();

/**
 * Build and start the chain. outputSurfaceId is the XComponent surfaceId mpv
 * currently renders to; on success chain.inputSurfaceId is the new mpv wid.
 * onError fires from a VPE internal thread on processing failure (the caller
 * must tear the chain down and re-route). Returns false (chain untouched)
 * when VPE is unavailable or unsupported on this device.
 */
bool StartChain(VpeChain& chain, uint64_t outputSurfaceId, void* onErrorContext,
                void (*onError)(void* onErrorContext, int32_t errorCode));

/** Stop and release the chain from any state; resets it to inactive. */
void StopChain(VpeChain& chain, const char* reason);

/**
 * Verify the VPE input surface has a live consumer before mpv's Vulkan
 * swapchain attaches to it: request one buffer and abort it straight back
 * (no frame is rendered). On firmware where the VPE client API calls all
 * succeed but the service-side pipeline never engages, the request fails
 * (GSERROR_INTERNAL) and mpv would otherwise present into a dead queue
 * (black screen). The outcome is cached per process: a failure permanently
 * disables the chain (StartChain/IsSupported return false afterwards), a
 * success skips later verifications. Call on the command loop thread while
 * the chain is active.
 */
bool VerifyInputPipeline(VpeChain& chain);

/** Exposes NAPI: probeVideoSuperResolution() -> boolean (cached probe). */
void RegisterVpeProbeModule(napi_env env, napi_value exports);

} // namespace vpe_sr

#endif
