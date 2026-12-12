// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

// Minimal N-API module for running headless Flutter engines on OpenHarmony.
//
// ArkTS usage:
//   import flutter from 'libflutter.so';
//   const id = flutter.start({
//     resourceManager: context.resourceManager,
//     filesDir: context.filesDir,
//   });
//   flutter.stop(id);

#include <napi/native_api.h>
#include <rawfile/raw_file_manager.h>
#include <uv.h>

#include <cstdint>
#include <map>
#include <memory>
#include <string>
#include <vector>

#include "flutter/shell/platform/ohos_next/ohos_assets.h"
#include "flutter/shell/platform/ohos_next/ohos_engine.h"
#include "flutter/shell/platform/ohos_next/ohos_logging.h"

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
//   - { resourceManager, filesDir } OR { assetsPath, icuDataPath }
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
  const bool has_direct_paths =
      GetStringProperty(env, options, "assetsPath", &config.assets_path) &&
      GetStringProperty(env, options, "icuDataPath", &config.icu_data_path);

  if (!has_direct_paths) {
    std::string files_dir;
    napi_value js_resource_manager = nullptr;
    if (!GetStringProperty(env, options, "filesDir", &files_dir) ||
        napi_get_named_property(env, options, "resourceManager",
                                &js_resource_manager) != napi_ok) {
      napi_throw_error(env, nullptr,
                       "start() requires either {assetsPath, icuDataPath} or "
                       "{resourceManager, filesDir}");
      return nullptr;
    }
    NativeResourceManager* resource_manager =
        OH_ResourceManager_InitNativeResourceManager(env, js_resource_manager);
    if (resource_manager == nullptr) {
      napi_throw_error(env, nullptr,
                       "resourceManager is not a valid ResourceManager");
      return nullptr;
    }
    const std::optional<OhosAppFiles> files =
        ExtractAppFiles(resource_manager, files_dir);
    OH_ResourceManager_ReleaseNativeResourceManager(resource_manager);
    if (!files.has_value()) {
      napi_throw_error(env, nullptr, "Failed to extract Flutter assets");
      return nullptr;
    }
    config.assets_path = files->assets_path;
    config.icu_data_path = files->icu_data_path;
  }

  GetStringProperty(env, options, "aotLibrary", &config.aot_library);
  GetStringProperty(env, options, "entrypoint", &config.custom_dart_entrypoint);
  GetStringArrayProperty(env, options, "dartArgs",
                         &config.dart_entrypoint_args);

  if (g_platform_loop == nullptr) {
    napi_throw_error(env, nullptr, "libuv platform event loop is unavailable");
    return nullptr;
  }

  auto engine =
      std::make_unique<OhosEngine>(std::move(config), g_platform_loop);
  if (!engine->Start()) {
    napi_throw_error(env, nullptr, "Failed to start Flutter engine");
    return nullptr;
  }

  const int64_t id = g_next_engine_id++;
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
