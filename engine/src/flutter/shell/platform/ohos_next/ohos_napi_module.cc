// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

// N-API module bridging ArkTS to OhosEngine instances on OpenHarmony.
//
// ArkTS usage:
//   import flutter from 'libflutter.so';
//   const id = flutter.start({
//     resourceManager: context.resourceManager,
//   });
//   flutter.stop(id);

#include <napi/native_api.h>
#include <rawfile/raw_file_manager.h>
#include <uv.h>

#include <charconv>
#include <cstdint>
#include <cstdio>
#include <fstream>
#include <map>
#include <memory>
#include <string>
#include <vector>

#include "flutter/shell/platform/ohos_next/ohos_engine.h"

namespace flutter {

namespace {

// All N-API calls run on the ArkUI main thread.
uv_loop_t* g_platform_loop = nullptr;
int64_t g_next_engine_id = 1;
std::map<int64_t, std::unique_ptr<OhosEngine>> g_engines;

bool GetString(napi_env env, napi_value value, std::string* out) {
  napi_valuetype type;
  if (napi_typeof(env, value, &type) != napi_ok || type != napi_string) {
    return false;
  }
  size_t length = 0;
  if (napi_get_value_string_utf8(env, value, nullptr, 0, &length) != napi_ok) {
    return false;
  }
  std::string result(length, '\0');
  if (napi_get_value_string_utf8(env, value, result.data(), length + 1,
                                 &length) != napi_ok) {
    return false;
  }
  *out = std::move(result);
  return true;
}

bool GetStringProperty(napi_env env,
                       napi_value object,
                       const char* name,
                       std::string* out) {
  napi_value value;
  if (napi_get_named_property(env, object, name, &value) != napi_ok) {
    return false;
  }
  return GetString(env, value, out);
}

bool GetStringArrayProperty(napi_env env,
                            napi_value object,
                            const char* name,
                            std::vector<std::string>* out) {
  napi_value array;
  bool is_array = false;
  if (napi_get_named_property(env, object, name, &array) != napi_ok ||
      napi_is_array(env, array, &is_array) != napi_ok || !is_array) {
    return false;
  }
  uint32_t length = 0;
  if (napi_get_array_length(env, array, &length) != napi_ok) {
    return false;
  }
  std::vector<std::string> items;
  items.reserve(length);
  for (uint32_t i = 0; i < length; i++) {
    napi_value elem;
    std::string str;
    if (napi_get_element(env, array, i, &elem) != napi_ok ||
        !GetString(env, elem, &str)) {
      return false;
    }
    items.push_back(std::move(str));
  }
  *out = std::move(items);
  return true;
}

// start(options): number
//
// options:
//   - resourceManager: ResourceManager
//   - aotLibrary?: string
//   - entrypoint?: string
//   - dartArgs?: string[]
napi_value Start(napi_env env, napi_callback_info info) {
  size_t argc = 1;
  napi_value options = nullptr;
  if (napi_get_cb_info(env, info, &argc, &options, nullptr, nullptr) !=
          napi_ok ||
      argc < 1) {
    napi_throw_error(env, nullptr, "start() expects an options object");
    return nullptr;
  }

  OhosEngineConfig config;
  napi_value js_resource_manager = nullptr;
  if (napi_get_named_property(env, options, "resourceManager",
                              &js_resource_manager) != napi_ok) {
    napi_throw_error(env, nullptr, "start() requires {resourceManager}");
    return nullptr;
  }
  NativeResourceManager* raw_mgr =
      OH_ResourceManager_InitNativeResourceManager(env, js_resource_manager);
  if (raw_mgr == nullptr) {
    napi_throw_error(env, nullptr,
                     "resourceManager is not a valid ResourceManager");
    return nullptr;
  }
  config.resource_manager = std::shared_ptr<NativeResourceManager>(
      raw_mgr, &OH_ResourceManager_ReleaseNativeResourceManager);

  GetStringProperty(env, options, "aotLibrary", &config.aot_library);
  GetStringProperty(env, options, "entrypoint", &config.custom_dart_entrypoint);
  GetStringArrayProperty(env, options, "dartArgs",
                         &config.dart_entrypoint_args);

  if (g_platform_loop == nullptr) {
    napi_throw_error(env, nullptr, "libuv platform event loop is unavailable");
    return nullptr;
  }

  const int64_t id = g_next_engine_id++;
  config.engine_id = id;

  auto engine =
      std::make_unique<OhosEngine>(std::move(config), g_platform_loop);
  if (!engine->Start()) {
    napi_throw_error(env, nullptr, "Failed to start Flutter engine");
    return nullptr;
  }

  g_engines[id] = std::move(engine);

  napi_value result = nullptr;
  napi_create_int64(env, id, &result);
  return result;
}

// stop(engineId: number): boolean
napi_value Stop(napi_env env, napi_callback_info info) {
  size_t argc = 1;
  napi_value arg = nullptr;
  int64_t id = 0;
  if (napi_get_cb_info(env, info, &argc, &arg, nullptr, nullptr) != napi_ok ||
      argc < 1 || napi_get_value_int64(env, arg, &id) != napi_ok) {
    napi_throw_error(env, nullptr, "stop() expects an engine id");
    return nullptr;
  }

  const bool removed = g_engines.erase(id) > 0;
  napi_value result = nullptr;
  napi_get_boolean(env, removed, &result);
  return result;
}

// isRunning(engineId: number): boolean
napi_value IsRunning(napi_env env, napi_callback_info info) {
  size_t argc = 1;
  napi_value arg = nullptr;
  int64_t id = 0;
  if (napi_get_cb_info(env, info, &argc, &arg, nullptr, nullptr) != napi_ok ||
      argc < 1 || napi_get_value_int64(env, arg, &id) != napi_ok) {
    napi_throw_error(env, nullptr, "isRunning() expects an engine id");
    return nullptr;
  }

  auto it = g_engines.find(id);
  const bool running = it != g_engines.end() && it->second->IsRunning();
  napi_value result = nullptr;
  napi_get_boolean(env, running, &result);
  return result;
}

// attachSurface(engineId: number, viewId: number, surfaceId: string,
//               width: number, height: number, pixelRatio: number): boolean
napi_value AttachSurface(napi_env env, napi_callback_info info) {
  size_t argc = 6;
  napi_value argv[6] = {};
  int64_t id = 0;
  int64_t view_id = 0;
  std::string surface_id_str;
  double width = 0;
  double height = 0;
  double pixel_ratio = 1.0;
  if (napi_get_cb_info(env, info, &argc, argv, nullptr, nullptr) != napi_ok ||
      argc < 6 || napi_get_value_int64(env, argv[0], &id) != napi_ok ||
      napi_get_value_int64(env, argv[1], &view_id) != napi_ok ||
      !GetString(env, argv[2], &surface_id_str) ||
      napi_get_value_double(env, argv[3], &width) != napi_ok ||
      napi_get_value_double(env, argv[4], &height) != napi_ok ||
      napi_get_value_double(env, argv[5], &pixel_ratio) != napi_ok) {
    napi_throw_error(
        env, nullptr,
        "attachSurface() expects (engineId, viewId, surfaceId, width, height, "
        "pixelRatio)");
    return nullptr;
  }

  uint64_t surface_id = 0;
  const char* begin = surface_id_str.data();
  const char* end = begin + surface_id_str.size();
  auto [ptr, ec] = std::from_chars(begin, end, surface_id);
  if (ec != std::errc{} || ptr != end) {
    napi_throw_error(env, nullptr, "surfaceId must be a base-10 uint64 string");
    return nullptr;
  }

  auto it = g_engines.find(id);
  bool ok = false;
  if (it != g_engines.end()) {
    ok = it->second->AttachSurface(
        view_id, surface_id, width > 0 ? static_cast<uint32_t>(width) : 0,
        height > 0 ? static_cast<uint32_t>(height) : 0, pixel_ratio);
  }
  napi_value result = nullptr;
  napi_get_boolean(env, ok, &result);
  return result;
}

// resizeSurface(engineId: number, viewId: number, width: number,
//               height: number, pixelRatio: number): boolean
napi_value ResizeSurface(napi_env env, napi_callback_info info) {
  size_t argc = 5;
  napi_value argv[5] = {};
  int64_t id = 0;
  int64_t view_id = 0;
  double width = 0;
  double height = 0;
  double pixel_ratio = 1.0;
  if (napi_get_cb_info(env, info, &argc, argv, nullptr, nullptr) != napi_ok ||
      argc < 5 || napi_get_value_int64(env, argv[0], &id) != napi_ok ||
      napi_get_value_int64(env, argv[1], &view_id) != napi_ok ||
      napi_get_value_double(env, argv[2], &width) != napi_ok ||
      napi_get_value_double(env, argv[3], &height) != napi_ok ||
      napi_get_value_double(env, argv[4], &pixel_ratio) != napi_ok) {
    napi_throw_error(
        env, nullptr,
        "resizeSurface() expects (engineId, viewId, width, height, "
        "pixelRatio)");
    return nullptr;
  }

  auto it = g_engines.find(id);
  bool ok = false;
  if (it != g_engines.end()) {
    ok = it->second->ResizeSurface(
        view_id, width > 0 ? static_cast<uint32_t>(width) : 0,
        height > 0 ? static_cast<uint32_t>(height) : 0, pixel_ratio);
  }
  napi_value result = nullptr;
  napi_get_boolean(env, ok, &result);
  return result;
}

// detachSurface(engineId: number, viewId: number): boolean
napi_value DetachSurface(napi_env env, napi_callback_info info) {
  size_t argc = 2;
  napi_value argv[2] = {};
  int64_t id = 0;
  int64_t view_id = 0;
  if (napi_get_cb_info(env, info, &argc, argv, nullptr, nullptr) != napi_ok ||
      argc < 2 || napi_get_value_int64(env, argv[0], &id) != napi_ok ||
      napi_get_value_int64(env, argv[1], &view_id) != napi_ok) {
    napi_throw_error(env, nullptr,
                     "detachSurface() expects (engineId, viewId)");
    return nullptr;
  }

  auto it = g_engines.find(id);
  bool ok = false;
  if (it != g_engines.end()) {
    it->second->DetachSurface(view_id);
    ok = true;
  }
  napi_value result = nullptr;
  napi_get_boolean(env, ok, &result);
  return result;
}

// isDebuggerAttached(): boolean
napi_value IsDebuggerAttached(napi_env env, napi_callback_info /* info */) {
  bool attached = false;
#if !defined(NDEBUG)
  std::ifstream status("/proc/self/status");
  std::string line;
  while (std::getline(status, line)) {
    int tracer_pid = 0;
    if (std::sscanf(line.c_str(), "TracerPid: %d", &tracer_pid) == 1) {
      attached = tracer_pid != 0;
      break;
    }
  }
#endif
  napi_value result = nullptr;
  napi_get_boolean(env, attached, &result);
  return result;
}

napi_value Init(napi_env env, napi_value exports) {
  if (g_platform_loop == nullptr) {
    napi_get_uv_event_loop(env, &g_platform_loop);
  }

  napi_property_descriptor descriptors[] = {
      {"start", nullptr, Start, nullptr, nullptr, nullptr, napi_default,
       nullptr},
      {"stop", nullptr, Stop, nullptr, nullptr, nullptr, napi_default, nullptr},
      {"isRunning", nullptr, IsRunning, nullptr, nullptr, nullptr, napi_default,
       nullptr},
      {"attachSurface", nullptr, AttachSurface, nullptr, nullptr, nullptr,
       napi_default, nullptr},
      {"resizeSurface", nullptr, ResizeSurface, nullptr, nullptr, nullptr,
       napi_default, nullptr},
      {"detachSurface", nullptr, DetachSurface, nullptr, nullptr, nullptr,
       napi_default, nullptr},
      {"isDebuggerAttached", nullptr, IsDebuggerAttached, nullptr, nullptr,
       nullptr, napi_default, nullptr},
  };
  napi_define_properties(
      env, exports, sizeof(descriptors) / sizeof(descriptors[0]), descriptors);
  return exports;
}

napi_module g_module = {
    .nm_version = 1,
    .nm_flags = 0,
    .nm_filename = nullptr,
    .nm_register_func = Init,
    .nm_modname = "flutter",
    .nm_priv = nullptr,
    .reserved = {nullptr},
};

}  // namespace

}  // namespace flutter

extern "C" __attribute__((constructor)) void RegisterFlutterOhosNext() {
  napi_module_register(&flutter::g_module);
}
