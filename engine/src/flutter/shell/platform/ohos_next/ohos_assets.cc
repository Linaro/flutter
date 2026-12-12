// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "flutter/shell/platform/ohos_next/ohos_assets.h"

#include <ftw.h>
#include <rawfile/raw_dir.h>
#include <rawfile/raw_file.h>
#include <sys/stat.h>
#include <unistd.h>

#include <cerrno>
#include <cstring>
#include <fstream>
#include <sstream>
#include <vector>

#include "flutter/shell/platform/ohos_next/ohos_logging.h"

namespace flutter {

namespace {

constexpr char kAssetsDir[] = "flutter_assets";
constexpr char kIcuData[] = "icudtl.dat";
constexpr char kVmServiceDill[] = "vmservice_snapshot.dill";
constexpr char kBuildId[] = "flutter_ohos_build_id";
constexpr char kFilesSubdir[] = "flutter";

bool MakeDirs(const std::string& path) {
  for (size_t pos = 1; pos != std::string::npos;) {
    pos = path.find('/', pos + 1);
    const std::string prefix = path.substr(0, pos);
    if (mkdir(prefix.c_str(), 0700) != 0 && errno != EEXIST) {
      OHOS_LOG_ERROR("mkdir %{public}s failed: %{public}s", prefix.c_str(),
                     strerror(errno));
      return false;
    }
  }
  return true;
}

bool RemoveTree(const std::string& path) {
  if (access(path.c_str(), F_OK) != 0) {
    return true;
  }
  return nftw(
             path.c_str(),
             [](const char* entry, const struct stat*, int, struct FTW*) {
               return remove(entry);
             },
             16, FTW_DEPTH | FTW_PHYS) == 0;
}

std::optional<std::string> ReadRawFile(const NativeResourceManager* mgr,
                                       const std::string& name) {
  RawFile* file = OH_ResourceManager_OpenRawFile(mgr, name.c_str());
  if (file == nullptr) {
    return std::nullopt;
  }
  std::string contents(OH_ResourceManager_GetRawFileSize(file), '\0');
  const int read =
      OH_ResourceManager_ReadRawFile(file, contents.data(), contents.size());
  OH_ResourceManager_CloseRawFile(file);
  if (read < 0 || static_cast<size_t>(read) != contents.size()) {
    return std::nullopt;
  }
  return contents;
}

bool CopyRawFile(const NativeResourceManager* mgr,
                 const std::string& name,
                 const std::string& dest) {
  RawFile* file = OH_ResourceManager_OpenRawFile(mgr, name.c_str());
  if (file == nullptr) {
    OHOS_LOG_ERROR("Missing rawfile %{public}s", name.c_str());
    return false;
  }
  std::ofstream out(dest, std::ios::binary | std::ios::trunc);
  std::vector<char> buffer(64 * 1024);
  long remaining = OH_ResourceManager_GetRawFileSize(file);
  while (out && remaining > 0) {
    const int read =
        OH_ResourceManager_ReadRawFile(file, buffer.data(), buffer.size());
    if (read <= 0) {
      break;
    }
    out.write(buffer.data(), read);
    remaining -= read;
  }
  OH_ResourceManager_CloseRawFile(file);
  if (!out || remaining != 0) {
    OHOS_LOG_ERROR("Failed to copy rawfile %{public}s", name.c_str());
    return false;
  }
  return true;
}

bool CopyRawDir(const NativeResourceManager* mgr,
                const std::string& name,
                const std::string& dest) {
  if (!MakeDirs(dest)) {
    return false;
  }
  RawDir* dir = OH_ResourceManager_OpenRawDir(mgr, name.c_str());
  if (dir == nullptr) {
    OHOS_LOG_ERROR("Missing rawfile directory %{public}s", name.c_str());
    return false;
  }
  bool ok = true;
  const int count = OH_ResourceManager_GetRawFileCount(dir);
  for (int i = 0; ok && i < count; i++) {
    const std::string entry = OH_ResourceManager_GetRawFileName(dir, i);
    const std::string child = name + "/" + entry;
    const std::string child_dest = dest + "/" + entry;
    ok = OH_ResourceManager_IsRawDir(mgr, child.c_str())
             ? CopyRawDir(mgr, child, child_dest)
             : CopyRawFile(mgr, child, child_dest);
  }
  OH_ResourceManager_CloseRawDir(dir);
  return ok;
}

std::string ReadFile(const std::string& path) {
  std::ifstream in(path, std::ios::binary);
  std::stringstream contents;
  contents << in.rdbuf();
  return contents.str();
}

bool WriteFile(const std::string& path, const std::string& contents) {
  std::ofstream out(path, std::ios::binary | std::ios::trunc);
  out << contents;
  return static_cast<bool>(out);
}

}  // namespace

std::optional<OhosAppFiles> ExtractAppFiles(const NativeResourceManager* mgr,
                                            const std::string& files_dir) {
  const std::string root = files_dir + "/" + kFilesSubdir;
  const OhosAppFiles files = {
      .assets_path = root + "/" + kAssetsDir,
      .icu_data_path = root + "/" + kIcuData,
  };
  const std::string stamp_path = root + "/" + kBuildId;

  const std::optional<std::string> build_id = ReadRawFile(mgr, kBuildId);
  if (build_id.has_value() && ReadFile(stamp_path) == *build_id) {
    return files;
  }

  OHOS_LOG_INFO("Extracting Flutter assets to %{public}s", root.c_str());
  if (!RemoveTree(root) || !MakeDirs(root) ||
      !CopyRawDir(mgr, kAssetsDir, files.assets_path) ||
      !CopyRawFile(mgr, kIcuData, files.icu_data_path)) {
    return std::nullopt;
  }
  if (RawFile* vmservice = OH_ResourceManager_OpenRawFile(mgr, kVmServiceDill);
      vmservice != nullptr) {
    OH_ResourceManager_CloseRawFile(vmservice);
    if (!CopyRawFile(mgr, kVmServiceDill,
                     files.assets_path + "/" + kVmServiceDill)) {
      return std::nullopt;
    }
  }
  if (build_id.has_value() && !WriteFile(stamp_path, *build_id)) {
    return std::nullopt;
  }
  return files;
}

}  // namespace flutter
