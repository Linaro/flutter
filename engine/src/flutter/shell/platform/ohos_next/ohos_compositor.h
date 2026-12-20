// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef FLUTTER_SHELL_PLATFORM_OHOS_NEXT_OHOS_COMPOSITOR_H_
#define FLUTTER_SHELL_PLATFORM_OHOS_NEXT_OHOS_COMPOSITOR_H_

#include "flutter/shell/platform/embedder/embedder.h"
#include "flutter/shell/platform/ohos_next/ohos_vulkan_renderer.h"

namespace flutter {

// Embedder compositor that supplies per-view Vulkan swapchain backing stores
// from OhosVulkanRenderer and presents rendered layers. Must outlive the
// FlutterEngine instance (destroyed after FlutterEngineShutdown returns).
class OhosCompositor {
 public:
  explicit OhosCompositor(OhosVulkanRenderer& renderer);
  ~OhosCompositor() = default;

  OhosCompositor(const OhosCompositor&) = delete;
  OhosCompositor& operator=(const OhosCompositor&) = delete;

  // Returns the C descriptor to pass to FlutterProjectArgs.compositor.
  const FlutterCompositor* GetDescription() const { return &description_; }

 private:
  static bool OnCreateBackingStore_(const FlutterBackingStoreConfig* config,
                                    FlutterBackingStore* backing_store_out,
                                    void* user_data);
  static bool OnCollectBackingStore_(const FlutterBackingStore* backing_store,
                                     void* user_data);
  static bool OnPresentView_(const FlutterPresentViewInfo* info);

  bool OnCreateBackingStore(const FlutterBackingStoreConfig* config,
                            FlutterBackingStore* backing_store_out);
  bool OnCollectBackingStore(const FlutterBackingStore* backing_store);
  bool OnPresentView(const FlutterPresentViewInfo* info);

  OhosVulkanRenderer& renderer_;
  FlutterCompositor description_ = {};
};

}  // namespace flutter

#endif  // FLUTTER_SHELL_PLATFORM_OHOS_NEXT_OHOS_COMPOSITOR_H_
