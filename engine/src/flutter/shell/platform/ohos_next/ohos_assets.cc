// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "flutter/shell/platform/ohos_next/ohos_assets.h"

#include <rawfile/raw_file.h>
#include <sys/mman.h>
#include <unistd.h>

#include <cstdint>
#include <utility>

#include "flutter/shell/platform/ohos_next/ohos_defer.h"
#include "flutter/shell/platform/ohos_next/ohos_logging.h"

namespace flutter {

namespace {

struct MappedRegion {
  void* addr;
  size_t length;
};

void FreeMappedRegion(void* user_data) {
  auto* region = static_cast<MappedRegion*>(user_data);
  munmap(region->addr, region->length);
  delete region;
}

void FreeAssetBuffer(void* user_data) {
  delete[] static_cast<uint8_t*>(user_data);
}

bool TryMapRawFile(RawFile64* file, FlutterAsset* asset_out) {
  RawFileDescriptor64 desc = {};
  if (!OH_ResourceManager_GetRawFileDescriptor64(file, &desc)) {
    return false;
  }
  Defer release_desc(
      [&] { OH_ResourceManager_ReleaseRawFileDescriptor64(&desc); });

  if (desc.fd < 0 || desc.start < 0 || desc.length <= 0) {
    return false;
  }

  static const size_t kPageSize = []() {
    const int64_t ps = sysconf(_SC_PAGESIZE);
    return ps > 0 ? static_cast<size_t>(ps) : size_t{4096};
  }();

  // Offset aligned to page boundary
  const off_t aligned_offset =
      static_cast<off_t>(desc.start) & ~static_cast<off_t>(kPageSize - 1);

  // Offset within the mapped region where the actual file data starts
  const size_t delta = static_cast<size_t>(desc.start - aligned_offset);

  // Total size of mapped region
  const size_t map_size = static_cast<size_t>(desc.length) + delta;

  void* mapped =
      mmap(nullptr, map_size, PROT_READ, MAP_PRIVATE, desc.fd, aligned_offset);
  if (mapped == MAP_FAILED) {
    return false;
  }

  asset_out->data = static_cast<const uint8_t*>(mapped) + delta;
  asset_out->size = static_cast<size_t>(desc.length);
  asset_out->user_data = new MappedRegion{mapped, map_size};
  asset_out->asset_free_callback = &FreeMappedRegion;
  return true;
}

}  // namespace

OhosAssetResolver::OhosAssetResolver(
    std::shared_ptr<NativeResourceManager> resource_manager,
    std::string assets_dir)
    : resource_manager_(std::move(resource_manager)),
      assets_dir_(std::move(assets_dir)) {
  description_.struct_size = sizeof(FlutterAssetResolver);
  description_.user_data = this;
  description_.find_asset_callback = &OhosAssetResolver::FindAsset;
}

OhosAssetResolver::~OhosAssetResolver() = default;

bool OhosAssetResolver::FindAsset(void* user_data,
                                  const char* asset_name,
                                  FlutterAsset* asset_out) {
  auto* self = static_cast<OhosAssetResolver*>(user_data);
  if (self == nullptr || !self->resource_manager_ || asset_name == nullptr ||
      asset_out == nullptr) {
    return false;
  }

  const NativeResourceManager* mgr = self->resource_manager_.get();
  RawFile64* file = nullptr;
  if (!self->assets_dir_.empty()) {
    const std::string relative_path = self->assets_dir_ + "/" + asset_name;
    file = OH_ResourceManager_OpenRawFile64(mgr, relative_path.c_str());
  }

  // TODO(knopp): Remove this once switched to upstreamed flutter_tools (which
  // should put vmservice_snapshot.dill in the assets directory)
  if (file == nullptr) {
    file = OH_ResourceManager_OpenRawFile64(mgr, asset_name);
  }
  if (file == nullptr) {
    return false;
  }
  Defer close_file([&] { OH_ResourceManager_CloseRawFile64(file); });

  const int64_t file_size = OH_ResourceManager_GetRawFileSize64(file);
  if (file_size < 0) {
    return false;
  }

  const size_t size = static_cast<size_t>(file_size);
  if (size == 0) {
    asset_out->data = nullptr;
    asset_out->size = 0;
    asset_out->user_data = nullptr;
    asset_out->asset_free_callback = nullptr;
    return true;
  }

  if (TryMapRawFile(file, asset_out)) {
    return true;
  }

  auto buffer = std::make_unique<uint8_t[]>(size);
  int64_t total_read = 0;
  while (total_read < file_size) {
    const int64_t n = OH_ResourceManager_ReadRawFile64(
        file, buffer.get() + total_read, file_size - total_read);
    if (n <= 0) {
      OHOS_LOG_ERROR("Failed to read rawfile %{public}s", asset_name);
      return false;
    }
    total_read += n;
  }

  asset_out->data = buffer.get();
  asset_out->size = size;
  asset_out->user_data = buffer.release();
  asset_out->asset_free_callback = &FreeAssetBuffer;
  return true;
}

}  // namespace flutter
