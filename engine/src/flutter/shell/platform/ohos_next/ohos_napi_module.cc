// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

// N-API module bridging ArkTS to OhosEngine instances on OpenHarmony.

#include <napi/native_api.h>
#include <uv.h>

#include <cstdint>
#include <cstdio>
#include <fstream>
#include <iterator>
#include <map>
#include <memory>
#include <optional>
#include <string>
#include <vector>

#include "flutter/shell/platform/ohos_next/ohos_engine.h"
#include "flutter/shell/platform/ohos_next/ohos_napi_util.h"

namespace flutter {

namespace {

// All N-API calls run on the ArkUI main thread.
uv_loop_t* g_platform_loop = nullptr;
int64_t g_next_engine_id = 1;
std::map<int64_t, std::unique_ptr<OhosEngine>> g_engines;

}  // namespace

template <>
struct NapiTraits<OhosEngine*> {
  static OhosEngine* From(napi_env env, napi_value value) {
    const int64_t id = FromNapi<int64_t>(env, value);
    auto it = g_engines.find(id);
    NAPI_CHECK(it != g_engines.end(), "Unknown Flutter engineId");
    return it->second.get();
  }
};

namespace {

int64_t Start(std::shared_ptr<NativeResourceManager> resource_manager,
              std::optional<std::string> entrypoint,
              std::optional<std::vector<std::string>> dart_args,
              std::optional<std::string> aot_library) {
  NAPI_CHECK(g_platform_loop != nullptr, "libuv platform event loop is null");

  OhosEngineConfig config;
  config.resource_manager = std::move(resource_manager);
  if (entrypoint) {
    config.custom_dart_entrypoint = std::move(*entrypoint);
  }
  if (dart_args) {
    config.dart_entrypoint_args = std::move(*dart_args);
  }
  if (aot_library) {
    config.aot_library = std::move(*aot_library);
  }

  const int64_t id = g_next_engine_id++;
  config.engine_id = id;

  auto engine =
      std::make_unique<OhosEngine>(std::move(config), g_platform_loop);
  NAPI_CHECK(engine->Start(), "Failed to start Flutter engine");
  g_engines[id] = std::move(engine);
  return id;
}

void Stop(int64_t engine_id) {
  g_engines.erase(engine_id);
}

bool IsRunning(int64_t engine_id) {
  auto it = g_engines.find(engine_id);
  return it != g_engines.end() && it->second->IsRunning();
}

void AttachView(OhosEngine* engine,
                int64_t view_id,
                ArkUI_NodeContentHandle content) {
  NAPI_CHECK(engine->AttachView(view_id, content), "AttachView failed");
}

void DetachView(OhosEngine* engine, int64_t view_id) {
  engine->DetachView(view_id);
}

void SetPixelRatio(OhosEngine* engine, int64_t view_id, double pixel_ratio) {
  NAPI_CHECK(engine->SetPixelRatio(view_id, pixel_ratio),
             "SetPixelRatio failed");
}

bool IsDebuggerAttached() {
#if !defined(NDEBUG)
  std::ifstream status("/proc/self/status");
  std::string line;
  while (std::getline(status, line)) {
    int tracer_pid = 0;
    if (std::sscanf(line.c_str(), "TracerPid: %d", &tracer_pid) == 1) {
      return tracer_pid != 0;
    }
  }
#endif
  return false;
}

napi_value Init(napi_env env, napi_value exports) {
  if (g_platform_loop == nullptr) {
    NAPI_OK(napi_get_uv_event_loop(env, &g_platform_loop));
  }

  napi_property_descriptor descriptors[] = {
      NapiMethod<&Start>("start"),
      NapiMethod<&Stop>("stop"),
      NapiMethod<&IsRunning>("isRunning"),
      NapiMethod<&AttachView>("attachView"),
      NapiMethod<&DetachView>("detachView"),
      NapiMethod<&SetPixelRatio>("setPixelRatio"),
      NapiMethod<&IsDebuggerAttached>("isDebuggerAttached"),
  };
  NAPI_OK(napi_define_properties(env, exports, std::size(descriptors),
                                 descriptors));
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
