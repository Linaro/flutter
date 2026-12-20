// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef FLUTTER_SHELL_PLATFORM_OHOS_NEXT_OHOS_ENGINE_H_
#define FLUTTER_SHELL_PLATFORM_OHOS_NEXT_OHOS_ENGINE_H_

#include <rawfile/raw_file_manager.h>
#include <uv.h>

#include <memory>
#include <set>
#include <string>
#include <vector>

#include "flutter/shell/platform/embedder/embedder.h"
#include "flutter/shell/platform/ohos_next/ohos_assets.h"
#include "flutter/shell/platform/ohos_next/ohos_compositor.h"
#include "flutter/shell/platform/ohos_next/ohos_platform_task_runner.h"
#include "flutter/shell/platform/ohos_next/ohos_vulkan_renderer.h"

namespace flutter {

struct OhosEngineConfig {
  // Unique engine identifier exposed to ArkTS and Dart's
  // PlatformDispatcher.engineId.
  int64_t engine_id = 0;
  // OHOS NativeResourceManager used to serve Flutter assets directly from HAP
  // rawfiles without extracting them to disk.
  std::shared_ptr<NativeResourceManager> resource_manager;
  // Subdirectory under resources/rawfile containing Flutter assets.
  std::string rawfile_assets_dir = "flutter_assets";
  // AOT snapshot shared library name (used in profile/release builds).
  std::string aot_library = "libapp.so";
  // Optional custom Dart entrypoint name (defaults to "main").
  std::string custom_dart_entrypoint;
  // Optional Dart entrypoint arguments.
  std::vector<std::string> dart_entrypoint_args;
};

// Minimal headless Flutter engine instance driven exclusively via embedder.h.
// All methods must be called on the ArkUI main thread (the thread running
// |platform_loop|).
class OhosEngine {
 public:
  OhosEngine(OhosEngineConfig config, uv_loop_t* platform_loop);
  ~OhosEngine();

  OhosEngine(const OhosEngine&) = delete;
  OhosEngine& operator=(const OhosEngine&) = delete;

  bool Start();
  void Shutdown();
  bool IsRunning() const { return engine_ != nullptr; }

  bool AttachSurface(FlutterViewId view_id,
                     uint64_t surface_id,
                     uint32_t width,
                     uint32_t height,
                     double pixel_ratio);
  bool ResizeSurface(FlutterViewId view_id,
                     uint32_t width,
                     uint32_t height,
                     double pixel_ratio);
  void DetachSurface(FlutterViewId view_id);

 private:
  static constexpr FlutterViewId kImplicitViewId = 0;

  static void OnPlatformMessage(const FlutterPlatformMessage* message,
                                void* user_data);

  bool LoadAotSnapshot(FlutterProjectArgs* args);
  void SendWindowMetrics(FlutterViewId view_id,
                         uint32_t width,
                         uint32_t height,
                         double pixel_ratio);

  const OhosEngineConfig config_;
  uv_loop_t* platform_loop_;
  std::unique_ptr<OhosVulkanRenderer> vulkan_renderer_;
  std::unique_ptr<OhosCompositor> compositor_;
  std::unique_ptr<OhosPlatformTaskRunner> platform_task_runner_;
  std::unique_ptr<OhosAssetResolver> asset_resolver_;
  std::set<FlutterViewId> added_views_;
  void* aot_library_ = nullptr;
  FlutterEngine engine_ = nullptr;
};

}  // namespace flutter

#endif  // FLUTTER_SHELL_PLATFORM_OHOS_NEXT_OHOS_ENGINE_H_
