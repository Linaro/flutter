// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "flutter/shell/platform/ohos_next/ohos_engine.h"

#include <dlfcn.h>
#include <unistd.h>

#include <cstdio>
#include <fstream>
#include <string_view>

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

#if !FLUTTER_RELEASE
// Saves the address of the VM service, as "<process ID> <URL>", in the app's
// cache folder. `flutter attach` reads it there. The address is in the log
// too, but a phone's log is small and can lose the line within minutes.
void SaveVmServiceAddress(std::string_view message) {
  constexpr std::string_view kPrefix = "The Dart VM service is listening on ";
  constexpr char kFile[] = "/data/storage/el2/base/cache/flutter_vm_service";
  constexpr char kNewFile[] =
      "/data/storage/el2/base/cache/flutter_vm_service.new";
  if (!message.starts_with(kPrefix)) {
    return;
  }
  std::ofstream file(kNewFile);
  file << getpid() << ' ' << message.substr(kPrefix.size()) << '\n';
  file.close();
  // Renamed, so that nobody reads half a file.
  if (file.fail() || std::rename(kNewFile, kFile) != 0) {
    OHOS_LOG_WARN("Could not save the VM service address in %{public}s", kFile);
  }
}
#endif  // !FLUTTER_RELEASE

const uint8_t* FindSnapshotSymbol(void* library, const char* name) {
  void* symbol = dlsym(library, name);
  if (symbol == nullptr && name[0] == '_') {
    symbol = dlsym(library, name + 1);
  }
  return static_cast<const uint8_t*>(symbol);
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

  vulkan_renderer_ = std::make_unique<OhosVulkanRenderer>();
  if (!vulkan_renderer_->Initialize()) {
    OHOS_LOG_ERROR("Failed to initialize Vulkan renderer");
    Shutdown();
    return false;
  }

  FlutterRendererConfig renderer_config = {};
  vulkan_renderer_->FillRendererConfig(&renderer_config);

  compositor_ = std::make_unique<OhosCompositor>(*vulkan_renderer_);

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
        config_.resource_manager.get(), config_.rawfile_assets_dir);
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

  args.engine_id = config_.engine_id;
  args.custom_task_runners = &task_runners;
  args.compositor = compositor_->GetDescription();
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
#if !FLUTTER_RELEASE
    if (message != nullptr) {
      SaveVmServiceAddress(message);
    }
#endif  // !FLUTTER_RELEASE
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

  OHOS_LOG_INFO("Flutter engine started with Vulkan renderer");
  return true;
}

void OhosEngine::Shutdown() {
  for (auto& [view_id, state] : views_) {
    if (state.xcomponent != nullptr) {
      state.xcomponent->DetachCallbacks();
    }
    state.has_surface = false;
    state.added_to_engine = false;
  }
  if (engine_ != nullptr) {
    FlutterEngineShutdown(engine_);
    engine_ = nullptr;
    OHOS_LOG_INFO("Flutter engine stopped");
  }
  compositor_.reset();
  if (vulkan_renderer_ != nullptr) {
    vulkan_renderer_->Shutdown();
    vulkan_renderer_.reset();
  }
  views_.clear();
  platform_task_runner_.reset();
  asset_resolver_.reset();
  if (aot_library_ != nullptr) {
    dlclose(aot_library_);
    aot_library_ = nullptr;
  }
}

bool OhosEngine::AttachView(FlutterViewId view_id,
                            ArkUI_NodeContentHandle content) {
  if (engine_ == nullptr || content == nullptr) {
    return false;
  }
  auto& state = views_[view_id];
  if (state.xcomponent != nullptr) {
    state.xcomponent->DetachCallbacks();
    DetachSurface(view_id);
    state.xcomponent.reset();
  }
  auto xcomponent = std::make_unique<OhosXComponent>(this, view_id);
  if (!xcomponent->Attach(content)) {
    return false;
  }
  state.xcomponent = std::move(xcomponent);
  return true;
}

void OhosEngine::DetachView(FlutterViewId view_id) {
  auto it = views_.find(view_id);
  if (it == views_.end()) {
    return;
  }
  if (it->second.xcomponent != nullptr) {
    it->second.xcomponent->DetachCallbacks();
  }
  DetachSurface(view_id);
  views_.erase(it);
}

bool OhosEngine::SetPixelRatio(FlutterViewId view_id, double pixel_ratio) {
  if (pixel_ratio <= 0.0) {
    return false;
  }
  auto& state = views_[view_id];
  if (state.pixel_ratio == pixel_ratio) {
    return true;
  }
  state.pixel_ratio = pixel_ratio;
  if (engine_ != nullptr && state.has_surface &&
      (view_id == kImplicitViewId || state.added_to_engine)) {
    SendWindowMetrics(view_id, state.width, state.height, state.pixel_ratio);
  }
  return true;
}

bool OhosEngine::AttachWindow(FlutterViewId view_id,
                              NativeWindowPtr window,
                              uint32_t width,
                              uint32_t height) {
  if (engine_ == nullptr || vulkan_renderer_ == nullptr || window == nullptr) {
    return false;
  }
  auto& state = views_[view_id];
  if (view_id != kImplicitViewId && state.added_to_engine) {
    DetachSurface(view_id);
  }
  if (!vulkan_renderer_->AttachWindow(view_id, std::move(window), width,
                                      height)) {
    return false;
  }

  state.width = width;
  state.height = height;
  state.has_surface = true;

  if (view_id != kImplicitViewId && !state.added_to_engine) {
    FlutterWindowMetricsEvent metrics = {};
    metrics.struct_size = sizeof(FlutterWindowMetricsEvent);
    metrics.width = width;
    metrics.height = height;
    metrics.pixel_ratio = state.pixel_ratio;
    metrics.view_id = view_id;

    struct AddViewState {
      OhosPlatformTaskRunner* task_runner{};
      bool done = false;
      bool added = false;
    } add_state{platform_task_runner_.get()};

    FlutterAddViewInfo add_info = {};
    add_info.struct_size = sizeof(FlutterAddViewInfo);
    add_info.view_id = view_id;
    add_info.view_metrics = &metrics;
    add_info.user_data = &add_state;
    add_info.add_view_callback = [](const FlutterAddViewResult* result) {
      auto* s = static_cast<AddViewState*>(result->user_data);
      const bool added = result->added;
      s->task_runner->PostCallback([s, added]() {
        s->added = added;
        s->done = true;
      });
    };
    FlutterEngineResult add_result = FlutterEngineAddView(engine_, &add_info);
    if (add_result != kSuccess) {
      OHOS_LOG_ERROR("FlutterEngineAddView(%{public}lld) failed: %{public}d",
                     static_cast<long long>(view_id), add_result);
      state.has_surface = false;
      vulkan_renderer_->DetachWindow(view_id);
      return false;
    }
    while (!add_state.done) {
      platform_task_runner_->PollOnce();
    }
    if (!add_state.added) {
      OHOS_LOG_ERROR("FlutterEngineAddView(%{public}lld) rejected by engine",
                     static_cast<long long>(view_id));
      state.has_surface = false;
      vulkan_renderer_->DetachWindow(view_id);
      return false;
    }
    state.added_to_engine = true;
  } else {
    SendWindowMetrics(view_id, width, height, state.pixel_ratio);
  }
  return true;
}

bool OhosEngine::ResizeSurface(FlutterViewId view_id,
                               uint32_t width,
                               uint32_t height) {
  if (engine_ == nullptr || vulkan_renderer_ == nullptr) {
    return false;
  }
  auto& state = views_[view_id];
  state.width = width;
  state.height = height;
  vulkan_renderer_->Resize(view_id, width, height);
  SendWindowMetrics(view_id, width, height, state.pixel_ratio);
  return true;
}

void OhosEngine::DetachSurface(FlutterViewId view_id) {
  auto it = views_.find(view_id);
  bool remove_explicit_view = false;
  if (it != views_.end()) {
    remove_explicit_view = view_id != kImplicitViewId &&
                           it->second.added_to_engine && engine_ != nullptr;
    it->second.added_to_engine = false;
    it->second.has_surface = false;
    it->second.width = 0;
    it->second.height = 0;
  }
  if (remove_explicit_view) {
    // Per embedder.h, the underlying surface must not be destroyed until
    // remove_view_callback runs (on the raster thread). Block the platform
    // thread while pumping due FlutterTasks (without re-entering libuv) so the
    // raster thread cannot deadlock waiting on the merged platform/UI thread,
    // then tear down the surface synchronously on the platform thread.
    bool removed = false;
    struct RemoveViewState {
      OhosPlatformTaskRunner* task_runner;
      bool* removed;
    } state{platform_task_runner_.get(), &removed};

    FlutterRemoveViewInfo remove_info = {};
    remove_info.struct_size = sizeof(FlutterRemoveViewInfo);
    remove_info.view_id = view_id;
    remove_info.user_data = &state;
    remove_info.remove_view_callback =
        [](const FlutterRemoveViewResult* result) {
          auto* s = static_cast<RemoveViewState*>(result->user_data);
          s->task_runner->PostCallback(
              [removed = s->removed]() { *removed = true; });
        };
    FlutterEngineResult remove_result =
        FlutterEngineRemoveView(engine_, &remove_info);
    if (remove_result == kSuccess) {
      while (!removed) {
        platform_task_runner_->PollOnce();
      }
    } else {
      OHOS_LOG_ERROR("FlutterEngineRemoveView(%{public}lld) failed: %{public}d",
                     static_cast<long long>(view_id), remove_result);
    }
  }

  if (vulkan_renderer_ != nullptr) {
    vulkan_renderer_->DetachWindow(view_id);
  }
  if (!remove_explicit_view && engine_ != nullptr) {
    const double pixel_ratio =
        it != views_.end() ? it->second.pixel_ratio : 1.0;
    SendWindowMetrics(view_id, 0, 0, pixel_ratio);
  }
}

void OhosEngine::SendPointerEvents(const FlutterPointerEvent* events,
                                   size_t count) {
  if (engine_ == nullptr || events == nullptr || count == 0) {
    return;
  }
  FlutterEngineResult result =
      FlutterEngineSendPointerEvent(engine_, events, count);
  if (result != kSuccess) {
    OHOS_LOG_ERROR("FlutterEngineSendPointerEvent failed: %{public}d", result);
  }
}

void OhosEngine::SendWindowMetrics(FlutterViewId view_id,
                                   uint32_t width,
                                   uint32_t height,
                                   double pixel_ratio) {
  if (engine_ == nullptr) {
    return;
  }
  FlutterWindowMetricsEvent event = {};
  event.struct_size = sizeof(FlutterWindowMetricsEvent);
  event.width = width;
  event.height = height;
  event.pixel_ratio = pixel_ratio > 0.0 ? pixel_ratio : 1.0;
  event.view_id = view_id;
  FlutterEngineResult result =
      FlutterEngineSendWindowMetricsEvent(engine_, &event);
  if (result != kSuccess) {
    OHOS_LOG_ERROR("FlutterEngineSendWindowMetricsEvent failed: %{public}d",
                   result);
  }
}

bool OhosEngine::LoadAotSnapshot(FlutterProjectArgs* args) {
  aot_library_ = dlopen(config_.aot_library.c_str(), RTLD_NOW | RTLD_LOCAL);
  if (aot_library_ == nullptr) {
    OHOS_LOG_ERROR("Could not load %{public}s: %{public}s",
                   config_.aot_library.c_str(), dlerror());
    return false;
  }
  // This Dart writes one combined snapshot
  // (_kDartSnapshotData/_kDartSnapshotText). Use it for the VM and the
  // isolate, as FlutterEngineCreateAOTData does. Fall back to the old names.
  const uint8_t* data = FindSnapshotSymbol(aot_library_, "_kDartSnapshotData");
  const uint8_t* text = FindSnapshotSymbol(aot_library_, "_kDartSnapshotText");
  if (data != nullptr && text != nullptr) {
    args->vm_snapshot_data = data;
    args->vm_snapshot_instructions = text;
    args->isolate_snapshot_data = data;
    args->isolate_snapshot_instructions = text;
  } else {
    args->vm_snapshot_data =
        FindSnapshotSymbol(aot_library_, "_kDartVmSnapshotData");
    args->vm_snapshot_instructions =
        FindSnapshotSymbol(aot_library_, "_kDartVmSnapshotInstructions");
    args->isolate_snapshot_data =
        FindSnapshotSymbol(aot_library_, "_kDartIsolateSnapshotData");
    args->isolate_snapshot_instructions =
        FindSnapshotSymbol(aot_library_, "_kDartIsolateSnapshotInstructions");
  }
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
