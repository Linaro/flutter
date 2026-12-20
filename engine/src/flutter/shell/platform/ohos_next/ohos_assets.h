// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef FLUTTER_SHELL_PLATFORM_OHOS_NEXT_OHOS_ASSETS_H_
#define FLUTTER_SHELL_PLATFORM_OHOS_NEXT_OHOS_ASSETS_H_

#include <rawfile/raw_file_manager.h>

#include <memory>
#include <string>

#include "flutter/shell/platform/embedder/embedder.h"

namespace flutter {

struct NativeResourceManagerDeleter {
  void operator()(NativeResourceManager* mgr) const {
    OH_ResourceManager_ReleaseNativeResourceManager(mgr);
  }
};

using NativeResourceManagerPtr =
    std::unique_ptr<NativeResourceManager, NativeResourceManagerDeleter>;

// Serves Flutter assets directly from the HAP's resources/rawfile via the
// embedder's FlutterAssetResolver C API without extracting them to disk.
// Must outlive the FlutterEngine instance (destroyed after
// FlutterEngineShutdown returns), and |resource_manager| must outlive this
// resolver.
class OhosAssetResolver {
 public:
  OhosAssetResolver(const NativeResourceManager* resource_manager,
                    std::string assets_dir = "flutter_assets");
  ~OhosAssetResolver();

  OhosAssetResolver(const OhosAssetResolver&) = delete;
  OhosAssetResolver& operator=(const OhosAssetResolver&) = delete;

  // Returns the C descriptor to pass to FlutterProjectArgs.
  const FlutterAssetResolver* GetDescription() const { return &description_; }

 private:
  static bool FindAsset(void* user_data,
                        const char* asset_name,
                        FlutterAsset* asset_out);

  const NativeResourceManager* resource_manager_;
  std::string assets_dir_;
  FlutterAssetResolver description_ = {};
};

}  // namespace flutter

#endif  // FLUTTER_SHELL_PLATFORM_OHOS_NEXT_OHOS_ASSETS_H_
