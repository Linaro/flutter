// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef FLUTTER_SHELL_PLATFORM_OHOS_NEXT_OHOS_ASSETS_H_
#define FLUTTER_SHELL_PLATFORM_OHOS_NEXT_OHOS_ASSETS_H_

#include <rawfile/raw_file_manager.h>

#include <optional>
#include <string>

namespace flutter {

// Files the embedder API reads from disk.
struct OhosAppFiles {
  std::string assets_path;
};

// Extracts `flutter_assets/` (and optional debug `vmservice_snapshot.dill`)
// from the HAP's resources/rawfile into `files_dir/flutter/`. If
// `rawfile/flutter_ohos_build_id` is present and matches the previously
// extracted stamp, extraction is skipped.
std::optional<OhosAppFiles> ExtractAppFiles(const NativeResourceManager* mgr,
                                            const std::string& files_dir);

}  // namespace flutter

#endif  // FLUTTER_SHELL_PLATFORM_OHOS_NEXT_OHOS_ASSETS_H_
