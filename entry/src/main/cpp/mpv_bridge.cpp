#include "third_party/mpv/client.h"

#include <dlfcn.h>
#include <hilog/log.h>
#include <napi/native_api.h>

#include <algorithm>
#include <cmath>
#include <initializer_list>
#include <map>
#include <memory>
#include <string>
#include <thread>
#include <vector>

namespace {
constexpr unsigned int kLogDomain = 0;
constexpr const char* kLogTag = "QtubeMpv";

struct MpvApi {
    decltype(&mpv_create) create = nullptr;
    decltype(&mpv_initialize) initialize = nullptr;
    decltype(&mpv_terminate_destroy) terminate = nullptr;
    decltype(&mpv_set_option_string) option = nullptr;
    decltype(&mpv_set_property_async) property = nullptr;
    decltype(&mpv_command_async) command = nullptr;
    decltype(&mpv_wait_event) wait = nullptr;
    decltype(&mpv_observe_property) observe = nullptr;
    decltype(&mpv_error_string) error = nullptr;

    bool Load()
    {
        if (!dlopen("libqtube_mpv_shim.so", RTLD_NOW | RTLD_GLOBAL)) {
            OH_LOG_Print(LOG_APP, LOG_ERROR, kLogDomain, kLogTag, "OHCodec compatibility load: %{public}s", dlerror());
            return false;
        }
        void* library = dlopen("libqtube_mpv.so", RTLD_NOW | RTLD_LOCAL);
        if (!library) {
            OH_LOG_Print(LOG_APP, LOG_ERROR, kLogDomain, kLogTag, "MPV load: %{public}s", dlerror());
            return false;
        }
        return Symbol(library, create, "mpv_create") && Symbol(library, initialize, "mpv_initialize") &&
            Symbol(library, terminate, "mpv_terminate_destroy") && Symbol(library, option, "mpv_set_option_string") &&
            Symbol(library, property, "mpv_set_property_async") && Symbol(library, command, "mpv_command_async") &&
            Symbol(library, wait, "mpv_wait_event") && Symbol(library, observe, "mpv_observe_property") &&
            Symbol(library, error, "mpv_error_string");
    }

    template<class T>
    bool Symbol(void* library, T& target, const char* name)
    {
        target = reinterpret_cast<T>(dlsym(library, name));
        return target != nullptr;
    }
};

MpvApi mpv;
struct Player {
    mpv_handle* handle;
    double position = 0;
    int64_t droppedFrames = 0;
    bool started = false;
    bool paused = false;
    bool buffering = false;
    bool completed = false;
    int error = 0;
    int64_t height = 0;
    int64_t width = 0;
    int64_t displayHeight = 0;
    double cacheDuration = 0;
    int64_t downloadSpeed = 0;
    int64_t videoBitrate = 0;
    double fps = 0;
    int64_t videoWidth = 0;
    std::string decoder;
    std::string videoFormat;
};
std::map<int32_t, Player> players;
int32_t nextPlayer = 0;

napi_value Number(napi_env env, double value)
{
    napi_value result;
    napi_create_double(env, value, &result);
    return result;
}

napi_value Boolean(napi_env env, bool value)
{
    napi_value result;
    napi_get_boolean(env, value, &result);
    return result;
}

std::string String(napi_env env, napi_value value)
{
    size_t length = 0;
    if (napi_get_value_string_utf8(env, value, nullptr, 0, &length) != napi_ok || length > 2048) {
        return {};
    }
    std::vector<char> data(length + 1);
    napi_get_value_string_utf8(env, value, data.data(), data.size(), &length);
    return std::string(data.data(), length);
}

int32_t Int(napi_env env, napi_value value)
{
    int32_t number = 0;
    napi_get_value_int32(env, value, &number);
    return number;
}

void Retire(mpv_handle* handle)
{
    std::thread([handle] { mpv.terminate(handle); }).detach();
}

bool IsPrivateDownload(const std::string& path)
{
    constexpr char folder[] = "/files/downloads/";
    const auto offset = path.rfind(folder);
    if (path.rfind("/data/storage/", 0) != 0 || offset == std::string::npos ||
        path.find("/../") != std::string::npos) {
        return false;
    }
    const auto name = path.substr(offset + sizeof(folder) - 1);
    return name.size() == 15 && name.compare(11, 4, ".mp4") == 0 &&
        name.substr(0, 11).find_first_not_of(
            "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_-") == std::string::npos;
}

napi_value Create(napi_env env, napi_callback_info info)
{
    size_t count = 6;
    napi_value args[6];
    napi_get_cb_info(env, info, &count, args, nullptr, nullptr);
    if (count != 6) {
        return Number(env, 0);
    }
    const auto url = String(env, args[0]);
    const auto surface = String(env, args[1]);
    if ((url.rfind("http://127.0.0.1:", 0) != 0 && !IsPrivateDownload(url)) || surface.empty() ||
        surface.find_first_not_of("0123456789") != std::string::npos) {
        return Number(env, 0);
    }
    static const bool available = mpv.Load();
    if (!available) {
        return Number(env, 0);
    }
    bool playing = true;
    napi_get_value_bool(env, args[2], &playing);
    auto* handle = mpv.create();
    if (!handle) {
        return Number(env, 0);
    }
    const std::pair<const char*, const char*> options[] = {
        {"wid", surface.c_str()}, {"vo", "gpu-next"}, {"gpu-api", "vulkan"}, {"gpu-context", "ohosvk"},
        {"ao", "ohaudio"}, {"hwdec", "ohcodec-copy"}, {"vd-lavc-software-fallback", "yes"},
        {"video-sync", "audio"}, {"framedrop", "vo"}, {"scale", "bilinear"}, {"cscale", "bilinear"},
        {"audio-buffer", "0.4"}, {"demuxer-readahead-secs", "12"}, {"network-timeout", "12"},
        {"demuxer-lavf-o", "live_start_index=0"}, {"hr-seek", "yes"}, {"hr-seek-demuxer-offset", "7"},
        {"pause", playing ? "no" : "yes"}, {"idle", "yes"},
        {"config", "no"}, {"load-scripts", "no"}, {"ytdl", "no"}, {"osc", "no"},
        {"audio-display", "no"}
    };
    for (const auto& [name, value] : options) {
        const int result = mpv.option(handle, name, value);
        if (result < 0) {
            OH_LOG_Print(LOG_APP, LOG_WARN, kLogDomain, kLogTag, "MPV option %{public}s: %{public}s", name, mpv.error(result));
        }
    }
    double offset = 0;
    if (napi_get_value_double(env, args[3], &offset) == napi_ok && std::isfinite(offset) && offset > 0) {
        mpv.option(handle, "start", std::to_string(offset).c_str());
    }
    const int width = Int(env, args[4]);
    const int height = Int(env, args[5]);
    if (width > 0 && height > 0) {
        const auto size = std::to_string(width) + "x" + std::to_string(height);
        mpv.option(handle, "ohos-surface-size", size.c_str());
    }
    const int status = mpv.initialize(handle);
    if (status < 0) {
        OH_LOG_Print(LOG_APP, LOG_ERROR, kLogDomain, kLogTag, "MPV initialize: %{public}s", mpv.error(status));
        Retire(handle);
        return Number(env, 0);
    }
    mpv.observe(handle, 1, "time-pos", MPV_FORMAT_DOUBLE);
    mpv.observe(handle, 2, "pause", MPV_FORMAT_FLAG);
    mpv.observe(handle, 3, "paused-for-cache", MPV_FORMAT_FLAG);
    mpv.observe(handle, 4, "frame-drop-count", MPV_FORMAT_INT64);
    mpv.observe(handle, 5, "hwdec-current", MPV_FORMAT_STRING);
    mpv.observe(handle, 6, "height", MPV_FORMAT_INT64);
    mpv.observe(handle, 7, "dwidth", MPV_FORMAT_INT64);
    mpv.observe(handle, 8, "dheight", MPV_FORMAT_INT64);
    mpv.observe(handle, 9, "cache-speed", MPV_FORMAT_INT64);
    mpv.observe(handle, 10, "demuxer-cache-duration", MPV_FORMAT_DOUBLE);
    mpv.observe(handle, 11, "video-bitrate", MPV_FORMAT_INT64);
    mpv.observe(handle, 12, "container-fps", MPV_FORMAT_DOUBLE);
    mpv.observe(handle, 13, "video-format", MPV_FORMAT_STRING);
    mpv.observe(handle, 14, "width", MPV_FORMAT_INT64);
    const char* command[] = {"loadfile", url.c_str(), "replace", nullptr};
    const int queued = mpv.command(handle, 1, command);
    if (queued < 0) {
        Retire(handle);
        return Number(env, 0);
    }
    const int32_t id = ++nextPlayer;
    players.emplace(id, Player {handle, 0, 0, false, !playing});
    return Number(env, id);
}

void ReadProperty(Player& player, const mpv_event_property* property, uint64_t id)
{
    if (!property->data) {
        return;
    }
    if (id == 1 && property->format == MPV_FORMAT_DOUBLE) {
        player.position = std::max(0.0, *static_cast<double*>(property->data));
    } else if (id == 2 && property->format == MPV_FORMAT_FLAG) {
        player.paused = *static_cast<int*>(property->data) != 0;
    } else if (id == 3 && property->format == MPV_FORMAT_FLAG) {
        player.buffering = *static_cast<int*>(property->data) != 0;
    } else if (id == 4 && property->format == MPV_FORMAT_INT64) {
        player.droppedFrames = *static_cast<int64_t*>(property->data);
    } else if (id == 5 && property->format == MPV_FORMAT_STRING) {
        const auto* mode = *static_cast<char**>(property->data);
        player.decoder = mode ? mode : "";
    } else if (id == 6 && property->format == MPV_FORMAT_INT64) {
        player.height = *static_cast<int64_t*>(property->data);
        OH_LOG_Print(LOG_APP, LOG_INFO, kLogDomain, kLogTag, "Video height %{public}lld px",
            static_cast<long long>(player.height));
    } else if (id == 7 && property->format == MPV_FORMAT_INT64) {
        player.width = *static_cast<int64_t*>(property->data);
    } else if (id == 8 && property->format == MPV_FORMAT_INT64) {
        player.displayHeight = *static_cast<int64_t*>(property->data);
    } else if (id == 9 && property->format == MPV_FORMAT_INT64) {
        player.downloadSpeed = *static_cast<int64_t*>(property->data);
    } else if (id == 10 && property->format == MPV_FORMAT_DOUBLE) {
        player.cacheDuration = std::max(0.0, *static_cast<double*>(property->data));
    } else if (id == 11 && property->format == MPV_FORMAT_INT64) {
        player.videoBitrate = *static_cast<int64_t*>(property->data);
    } else if (id == 12 && property->format == MPV_FORMAT_DOUBLE) {
        player.fps = *static_cast<double*>(property->data);
    } else if (id == 13 && property->format == MPV_FORMAT_STRING) {
        const auto* format = *static_cast<char**>(property->data);
        player.videoFormat = format ? format : "";
    } else if (id == 14 && property->format == MPV_FORMAT_INT64) {
        player.videoWidth = *static_cast<int64_t*>(property->data);
    }
}

void Drain(Player& player)
{
    for (int count = 0; count < 128; ++count) {
        const auto* event = mpv.wait(player.handle, 0);
        if (event->event_id == MPV_EVENT_NONE) {
            break;
        }
        if (event->event_id == MPV_EVENT_PROPERTY_CHANGE) {
            ReadProperty(player, static_cast<mpv_event_property*>(event->data), event->reply_userdata);
        } else if (event->event_id == MPV_EVENT_PLAYBACK_RESTART) {
            player.started = true;
        } else if (event->event_id == MPV_EVENT_END_FILE) {
            const auto* end = static_cast<mpv_event_end_file*>(event->data);
            player.completed = end->reason == MPV_END_FILE_REASON_EOF;
            player.error = end->reason == MPV_END_FILE_REASON_ERROR ? end->error : 0;
        } else if (event->event_id == MPV_EVENT_COMMAND_REPLY && event->reply_userdata == 1 && event->error < 0) {
            player.error = event->error;
        }
    }
}

napi_value Poll(napi_env env, napi_callback_info info)
{
    size_t count = 1;
    napi_value args[1];
    napi_value result;
    napi_create_object(env, &result);
    napi_get_cb_info(env, info, &count, args, nullptr, nullptr);
    const auto it = players.find(count ? Int(env, args[0]) : 0);
    if (it == players.end()) {
        napi_set_named_property(env, result, "error", Number(env, -1));
        return result;
    }
    auto& player = it->second;
    Drain(player);
    napi_set_named_property(env, result, "position", Number(env, player.position));
    napi_set_named_property(env, result, "started", Boolean(env, player.started));
    napi_set_named_property(env, result, "paused", Boolean(env, player.paused));
    napi_set_named_property(env, result, "buffering", Boolean(env, player.buffering));
    napi_set_named_property(env, result, "completed", Boolean(env, player.completed));
    napi_set_named_property(env, result, "droppedFrames", Number(env, static_cast<double>(player.droppedFrames)));
    napi_set_named_property(env, result, "height", Number(env, static_cast<double>(player.height)));
    const double aspect = player.displayHeight > 0 ? static_cast<double>(player.width) / player.displayHeight : 0;
    napi_set_named_property(env, result, "aspect", Number(env, aspect));
    napi_set_named_property(env, result, "error", Number(env, player.error));
    napi_set_named_property(env, result, "cacheDuration", Number(env, player.cacheDuration));
    napi_set_named_property(env, result, "downloadSpeed", Number(env, static_cast<double>(player.downloadSpeed)));
    napi_set_named_property(env, result, "videoBitrate", Number(env, static_cast<double>(player.videoBitrate)));
    napi_set_named_property(env, result, "fps", Number(env, player.fps));
    napi_set_named_property(env, result, "videoWidth", Number(env, static_cast<double>(player.videoWidth)));
    napi_value decoder = nullptr;
    napi_create_string_utf8(env, player.decoder.c_str(), NAPI_AUTO_LENGTH, &decoder);
    napi_set_named_property(env, result, "decoder", decoder);
    napi_value videoFormat = nullptr;
    napi_create_string_utf8(env, player.videoFormat.c_str(), NAPI_AUTO_LENGTH, &videoFormat);
    napi_set_named_property(env, result, "videoFormat", videoFormat);
    return result;
}

napi_value Playing(napi_env env, napi_callback_info info)
{
    size_t count = 2;
    napi_value args[2];
    napi_get_cb_info(env, info, &count, args, nullptr, nullptr);
    const auto it = players.find(count == 2 ? Int(env, args[0]) : 0);
    bool playing = false;
    if (it == players.end() || napi_get_value_bool(env, args[1], &playing) != napi_ok) {
        return Boolean(env, false);
    }
    int pause = playing ? 0 : 1;
    return Boolean(env, mpv.property(it->second.handle, 0, "pause", MPV_FORMAT_FLAG, &pause) >= 0);
}

napi_value Resize(napi_env env, napi_callback_info info)
{
    size_t count = 3;
    napi_value args[3];
    napi_get_cb_info(env, info, &count, args, nullptr, nullptr);
    const auto it = players.find(count == 3 ? Int(env, args[0]) : 0);
    if (it == players.end()) {
        return Boolean(env, false);
    }
    const int width = Int(env, args[1]);
    const int height = Int(env, args[2]);
    if (width <= 0 || height <= 0) {
        return Boolean(env, false);
    }
    const auto size = std::to_string(width) + "x" + std::to_string(height);
    const char* value = size.c_str();
    const int status = mpv.property(it->second.handle, 2, "ohos-surface-size", MPV_FORMAT_STRING, &value);
    if (status >= 0) {
        OH_LOG_Print(LOG_APP, LOG_INFO, kLogDomain, kLogTag, "Surface layout %{public}s", value);
    }
    return Boolean(env, status >= 0);
}

napi_value SetCover(napi_env env, napi_callback_info info)
{
    size_t count = 2;
    napi_value args[2];
    napi_get_cb_info(env, info, &count, args, nullptr, nullptr);
    const auto it = players.find(count == 2 ? Int(env, args[0]) : 0);
    bool enabled = false;
    if (it == players.end() || napi_get_value_bool(env, args[1], &enabled) != napi_ok) {
        return Boolean(env, false);
    }
    double panscan = enabled ? 1.0 : 0.0;
    return Boolean(env, mpv.property(it->second.handle, 3, "panscan", MPV_FORMAT_DOUBLE, &panscan) >= 0);
}

napi_value Release(napi_env env, napi_callback_info info)
{
    size_t count = 1;
    napi_value args[1];
    napi_get_cb_info(env, info, &count, args, nullptr, nullptr);
    const auto it = players.find(count ? Int(env, args[0]) : 0);
    if (it != players.end()) {
        Retire(it->second.handle);
        players.erase(it);
    }
    return Boolean(env, true);
}

napi_value Register(napi_env env, napi_value exports)
{
    napi_property_descriptor bindings[] = {
        {"create", nullptr, Create, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"poll", nullptr, Poll, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"setPlaying", nullptr, Playing, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"resize", nullptr, Resize, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"setCover", nullptr, SetCover, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"release", nullptr, Release, nullptr, nullptr, nullptr, napi_default, nullptr}
    };
    napi_define_properties(env, exports, sizeof(bindings) / sizeof(*bindings), bindings);
    return exports;
}
} // namespace

static napi_module module = {
    1, 0, nullptr, Register, "qtube_player", nullptr, {nullptr}
};

extern "C" __attribute__((constructor)) void RegisterQtubePlayer()
{
    napi_module_register(&module);
}
