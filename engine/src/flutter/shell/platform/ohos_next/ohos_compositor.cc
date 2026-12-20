// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "flutter/shell/platform/ohos_next/ohos_compositor.h"

namespace flutter {

OhosCompositor::OhosCompositor(OhosVulkanRenderer& renderer)
    : renderer_(renderer) {
  description_.struct_size = sizeof(FlutterCompositor);
  description_.user_data = this;
  description_.create_backing_store_callback =
      &OhosCompositor::OnCreateBackingStore_;
  description_.collect_backing_store_callback =
      &OhosCompositor::OnCollectBackingStore_;
  description_.present_view_callback = &OhosCompositor::OnPresentView_;
  description_.avoid_backing_store_cache = true;
}

bool OhosCompositor::OnCreateBackingStore_(
    const FlutterBackingStoreConfig* config,
    FlutterBackingStore* backing_store_out,
    void* user_data) {
  if (user_data == nullptr) {
    return false;
  }
  return static_cast<OhosCompositor*>(user_data)->OnCreateBackingStore(
      config, backing_store_out);
}

bool OhosCompositor::OnCollectBackingStore_(
    const FlutterBackingStore* backing_store,
    void* user_data) {
  if (user_data == nullptr) {
    return false;
  }
  return static_cast<OhosCompositor*>(user_data)->OnCollectBackingStore(
      backing_store);
}

bool OhosCompositor::OnPresentView_(const FlutterPresentViewInfo* info) {
  if (info == nullptr || info->user_data == nullptr) {
    return false;
  }
  return static_cast<OhosCompositor*>(info->user_data)->OnPresentView(info);
}

bool OhosCompositor::OnCreateBackingStore(
    const FlutterBackingStoreConfig* config,
    FlutterBackingStore* backing_store_out) {
  if (config == nullptr || backing_store_out == nullptr ||
      config->size.width <= 0 || config->size.height <= 0) {
    return false;
  }
  FlutterVulkanImage image = renderer_.GetNextImage(
      config->view_id, static_cast<uint32_t>(config->size.width),
      static_cast<uint32_t>(config->size.height));
  if (image.image == 0) {
    return false;
  }
  auto* owned_image = new FlutterVulkanImage(image);
  backing_store_out->struct_size = sizeof(FlutterBackingStore);
  backing_store_out->type = kFlutterBackingStoreTypeVulkan;
  backing_store_out->vulkan.struct_size = sizeof(FlutterVulkanBackingStore);
  backing_store_out->vulkan.image = owned_image;
  backing_store_out->vulkan.user_data = owned_image;
  backing_store_out->vulkan.destruction_callback = [](void* data) {
    delete static_cast<FlutterVulkanImage*>(data);
  };
  // Match Skia's fixed output layout so OhosVulkanRenderer::PresentImage() can
  // run the same COLOR_ATTACHMENT_OPTIMAL -> PRESENT_SRC_KHR transition for
  // both Impeller and Skia.
  backing_store_out->vulkan.presentation_layout =
      VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL;
  return true;
}

bool OhosCompositor::OnCollectBackingStore(
    const FlutterBackingStore* /* backing_store */) {
  return true;
}

bool OhosCompositor::OnPresentView(const FlutterPresentViewInfo* info) {
  if (info->layers_count == 0) {
    return true;
  }
  for (size_t i = 0; i < info->layers_count; ++i) {
    const FlutterLayer* layer = info->layers[i];
    if (layer != nullptr &&
        layer->type == kFlutterLayerContentTypeBackingStore &&
        layer->backing_store != nullptr &&
        layer->backing_store->type == kFlutterBackingStoreTypeVulkan) {
      return renderer_.PresentImage(info->view_id,
                                    layer->backing_store->vulkan.image);
    }
  }
  return true;
}

}  // namespace flutter
