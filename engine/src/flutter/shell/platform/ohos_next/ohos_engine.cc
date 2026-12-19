// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "flutter/shell/platform/ohos_next/ohos_engine.h"

#include <dlfcn.h>

#include "flutter/shell/platform/ohos_next/ohos_assets.h"
#include "flutter/shell/platform/ohos_next/ohos_logging.h"

namespace flutter {

namespace {

// A JIT (debug) engine resolves its VM/isolate snapshot symbols from the
// engine shared library. Because N-API loads libflutter.so with RTLD_LOCAL,
// pass its path explicitly via --aot-shared-library-name.
std::string EngineLibrarySearchSwitch() {
  Dl_info info = {};
  if (dladdr(reinterpret_cast<void*>(&FlutterEngineInitialize), &info) == 0 ||
      info.dli_fname == nullptr) {
    return "";
  }
  return std::string("--aot-shared-library-name=") + info.dli_fname;
}

const uint8_t* FindSnapshotSymbol(void* library, const char* name) {
  void* symbol = dlsym(library, name);
  if (symbol == nullptr && name[0] == '_') {
    symbol = dlsym(library, name + 1);
  }
  return static_cast<const uint8_t*>(symbol);
}

bool HeadlessSurfacePresent(void* /* user_data */,
                            const void* /* allocation */,
                            size_t /* row_bytes */,
                            size_t /* height */) {
  return true;
}

}  // namespace

OhosEngine::OhosEngine(OhosEngineConfig config, uv_loop_t* platform_loop)
    : config_(std::move(config)), platform_loop_(platform_loop) {}

OhosEngine::~OhosEngine() {
  Shutdown();
}

bool OhosEngine::Start() {
  if (engine_ != nullptr) {
    return true;
  }

  FlutterRendererConfig renderer_config = {};
  renderer_config.type = kSoftware;
  renderer_config.software.struct_size = sizeof(FlutterSoftwareRendererConfig);
  renderer_config.software.surface_present_callback = &HeadlessSurfacePresent;

  platform_task_runner_ = std::make_unique<OhosPlatformTaskRunner>(
      platform_loop_, [this](const FlutterTask& task) {
        if (engine_ != nullptr &&
            FlutterEngineRunTask(engine_, &task) != kSuccess) {
          OHOS_LOG_ERROR("FlutterEngineRunTask failed");
        }
      });
  FlutterCustomTaskRunners task_runners = {};
  task_runners.struct_size = sizeof(FlutterCustomTaskRunners);
  task_runners.platform_task_runner = platform_task_runner_->GetDescription();
  task_runners.ui_task_runner = platform_task_runner_->GetDescription();

  FlutterProjectArgs args = {};
  args.struct_size = sizeof(FlutterProjectArgs);

  if (config_.resource_manager != nullptr) {
    asset_resolver_ = std::make_unique<OhosAssetResolver>(
        config_.resource_manager, config_.rawfile_assets_dir);
    args.asset_resolver = asset_resolver_->GetDescription();
  }

  // The engine skips argv[0]. Use icudtl.dat statically linked into
  // libflutter.so.
  std::vector<std::string> switches = {
      "flutter_ohos",
      // The symbol value is never used but without setting it the engine
      // will not use GetICUStaticMapping (see switches.cc).
      "--icu-symbol-prefix=_binary_icudtl_dat",
  };
  if (!FlutterEngineRunsAOTCompiledDartCode()) {
    const std::string lib_switch = EngineLibrarySearchSwitch();
    if (!lib_switch.empty()) {
      switches.push_back(lib_switch);
    }
  }
  std::vector<const char*> argv;
  argv.reserve(switches.size());
  for (const std::string& value : switches) {
    argv.push_back(value.c_str());
  }
  args.command_line_argc = static_cast<int>(argv.size());
  args.command_line_argv = argv.data();

  if (!config_.custom_dart_entrypoint.empty()) {
    args.custom_dart_entrypoint = config_.custom_dart_entrypoint.c_str();
  }
  std::vector<const char*> dart_argv;
  if (!config_.dart_entrypoint_args.empty()) {
    dart_argv.reserve(config_.dart_entrypoint_args.size());
    for (const std::string& value : config_.dart_entrypoint_args) {
      dart_argv.push_back(value.c_str());
    }
    args.dart_entrypoint_argc = static_cast<int>(dart_argv.size());
    args.dart_entrypoint_argv = dart_argv.data();
  }

  args.custom_task_runners = &task_runners;
  if (FlutterEngineRunsAOTCompiledDartCode() && !LoadAotSnapshot(&args)) {
    Shutdown();
    return false;
  }

  args.platform_message_callback = &OhosEngine::OnPlatformMessage;
  args.log_message_callback = [](const char* tag, const char* message,
                                 void* /* user_data */) {
    OH_LOG_Print(LOG_APP, LOG_INFO, LOG_DOMAIN, "FlutterEngine",
                 "%{public}s %{public}s", tag != nullptr ? tag : "flutter",
                 message != nullptr ? message : "");
  };

  FlutterEngineResult result = FlutterEngineInitialize(
      FLUTTER_ENGINE_VERSION, &renderer_config, &args, this, &engine_);
  if (result != kSuccess || engine_ == nullptr) {
    OHOS_LOG_ERROR("FlutterEngineInitialize failed: %{public}d", result);
    engine_ = nullptr;
    Shutdown();
    return false;
  }

  result = FlutterEngineRunInitialized(engine_);
  if (result != kSuccess) {
    OHOS_LOG_ERROR("FlutterEngineRunInitialized failed: %{public}d", result);
    Shutdown();
    return false;
  }

  OHOS_LOG_INFO("Headless Flutter engine started");
  return true;
}

void OhosEngine::Shutdown() {
  if (engine_ != nullptr) {
    FlutterEngineShutdown(engine_);
    engine_ = nullptr;
    OHOS_LOG_INFO("Headless Flutter engine stopped");
  }
  platform_task_runner_.reset();
  asset_resolver_.reset();
  if (aot_library_ != nullptr) {
    dlclose(aot_library_);
    aot_library_ = nullptr;
  }
}

bool OhosEngine::LoadAotSnapshot(FlutterProjectArgs* args) {
  aot_library_ = dlopen(config_.aot_library.c_str(), RTLD_NOW | RTLD_LOCAL);
  if (aot_library_ == nullptr) {
    OHOS_LOG_ERROR("Could not load %{public}s: %{public}s",
                   config_.aot_library.c_str(), dlerror());
    return false;
  }
  args->vm_snapshot_data =
      FindSnapshotSymbol(aot_library_, "_kDartVmSnapshotData");
  args->vm_snapshot_instructions =
      FindSnapshotSymbol(aot_library_, "_kDartVmSnapshotInstructions");
  args->isolate_snapshot_data =
      FindSnapshotSymbol(aot_library_, "_kDartIsolateSnapshotData");
  args->isolate_snapshot_instructions =
      FindSnapshotSymbol(aot_library_, "_kDartIsolateSnapshotInstructions");
  if (args->vm_snapshot_data == nullptr ||
      args->vm_snapshot_instructions == nullptr ||
      args->isolate_snapshot_data == nullptr ||
      args->isolate_snapshot_instructions == nullptr) {
    OHOS_LOG_ERROR("%{public}s is missing Dart AOT snapshot symbols",
                   config_.aot_library.c_str());
    return false;
  }
  return true;
}

void OhosEngine::OnPlatformMessage(const FlutterPlatformMessage* message,
                                   void* user_data) {
  auto* self = static_cast<OhosEngine*>(user_data);
  if (self->engine_ != nullptr && message->response_handle != nullptr) {
    FlutterEngineSendPlatformMessageResponse(
        self->engine_, message->response_handle, nullptr, 0);
  }
}

}  // namespace flutter
