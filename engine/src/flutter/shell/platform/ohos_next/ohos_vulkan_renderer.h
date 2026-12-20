// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef FLUTTER_SHELL_PLATFORM_OHOS_NEXT_OHOS_VULKAN_RENDERER_H_
#define FLUTTER_SHELL_PLATFORM_OHOS_NEXT_OHOS_VULKAN_RENDERER_H_

#include <native_window/external_window.h>
#include <vulkan/vulkan.h>
#include <vulkan/vulkan_ohos.h>

#include <cstdint>
#include <map>
#include <memory>
#include <mutex>
#include <vector>

#include "flutter/shell/platform/embedder/embedder.h"

namespace flutter {

struct NativeWindowDeleter {
  void operator()(OHNativeWindow* window) const {
    OH_NativeWindow_NativeObjectUnreference(window);
  }
};

using NativeWindowPtr = std::unique_ptr<OHNativeWindow, NativeWindowDeleter>;

inline NativeWindowPtr RetainNativeWindow(OHNativeWindow* window) {
  if (window == nullptr || OH_NativeWindow_NativeObjectReference(window) != 0) {
    return nullptr;
  }
  return NativeWindowPtr(window);
}

// Minimal multi-view Vulkan renderer for the OpenHarmony embedder.
//
// Owns a shared VkInstance, VkDevice, VkQueue, and VkCommandPool per engine,
// plus an independent VkSurfaceKHR / VkSwapchainKHR per FlutterViewId.
// The instance and device are created up front so FlutterEngineInitialize can
// succeed before any ArkUI XComponent surface is ready.
class OhosVulkanRenderer {
 public:
  OhosVulkanRenderer();
  ~OhosVulkanRenderer();

  OhosVulkanRenderer(const OhosVulkanRenderer&) = delete;
  OhosVulkanRenderer& operator=(const OhosVulkanRenderer&) = delete;

  // Creates the Vulkan instance, physical device, logical device, queue, and
  // command pool. Must be called before FillRendererConfig.
  bool Initialize();

  // Populates |config| for compositor-based Vulkan rendering.
  void FillRendererConfig(FlutterRendererConfig* config);

  // Attaches an OHNativeWindow to |view_id| and schedules swapchain creation.
  bool AttachWindow(FlutterViewId view_id,
                    NativeWindowPtr window,
                    uint32_t width,
                    uint32_t height);

  // Updates the target surface dimensions for |view_id| and schedules
  // swapchain recreation.
  void Resize(FlutterViewId view_id, uint32_t width, uint32_t height);

  // Destroys the swapchain, VkSurfaceKHR, and releases the OHNativeWindow for
  // |view_id|.
  void DetachWindow(FlutterViewId view_id);

  FlutterVulkanImage GetNextImage(FlutterViewId view_id,
                                  uint32_t width,
                                  uint32_t height);
  bool PresentImage(FlutterViewId view_id, const FlutterVulkanImage* image);

  // Tears down all views and Vulkan objects. Must only be called after
  // FlutterEngineShutdown has completed.
  void Shutdown();

 private:
  struct SwapchainImage {
    VkImage image = VK_NULL_HANDLE;
    VkCommandBuffer transition_buffer = VK_NULL_HANDLE;
    VkSemaphore present_semaphore = VK_NULL_HANDLE;
    VkFence present_fence = VK_NULL_HANDLE;
    bool present_in_flight = false;
  };

  struct ViewSurface {
    NativeWindowPtr window;
    VkSurfaceKHR surface = VK_NULL_HANDLE;
    VkSurfaceFormatKHR surface_format = {};
    VkSwapchainKHR swapchain = VK_NULL_HANDLE;
    VkExtent2D swapchain_extent = {0, 0};
    std::vector<SwapchainImage> images;
    VkFence image_ready_fence = VK_NULL_HANDLE;
    uint32_t width = 0;
    uint32_t height = 0;
    bool swapchain_dirty = false;
  };

  static void* GetInstanceProcAddressCallback(
      void* user_data,
      FlutterVulkanInstanceHandle instance,
      const char* procname);

  static PFN_vkVoidFunction VKAPI_CALL
  WrappedGetInstanceProcAddr(VkInstance instance, const char* procname);
  static PFN_vkVoidFunction VKAPI_CALL
  WrappedGetDeviceProcAddr(VkDevice device, const char* procname);
  static VkResult VKAPI_CALL LockedQueueSubmit(VkQueue queue,
                                               uint32_t submit_count,
                                               const VkSubmitInfo* submits,
                                               VkFence fence);
  static VkResult VKAPI_CALL LockedQueueWaitIdle(VkQueue queue);
  static VkResult VKAPI_CALL LockedDeviceWaitIdle(VkDevice device);

  bool CreateOrRecreateSwapchainLocked(ViewSurface* view,
                                       uint32_t requested_width,
                                       uint32_t requested_height);
  void DestroySwapchainLocked(ViewSurface* view);
  void DestroyViewSurfaceLocked(ViewSurface* view);

  // Mutex protecting all VkQueue submissions / waits / presents across the
  // raster thread, IO thread, and platform thread.
  static std::mutex& QueueMutex();

  // Mutex protecting views_ across the platform thread (Attach/Resize/Detach)
  // and raster thread (GetNext/Present).
  std::mutex surface_mutex_;

  std::vector<const char*> enabled_instance_extensions_;
  std::vector<const char*> enabled_device_extensions_;

  VkInstance instance_ = VK_NULL_HANDLE;
  VkPhysicalDevice physical_device_ = VK_NULL_HANDLE;
  VkDevice device_ = VK_NULL_HANDLE;
  uint32_t queue_family_index_ = UINT32_MAX;
  VkQueue queue_ = VK_NULL_HANDLE;
  PFN_vkCreateSurfaceOHOS vk_create_surface_ohos_ = nullptr;
  VkCommandPool command_pool_ = VK_NULL_HANDLE;

  std::map<FlutterViewId, std::unique_ptr<ViewSurface>> views_;
};

}  // namespace flutter

#endif  // FLUTTER_SHELL_PLATFORM_OHOS_NEXT_OHOS_VULKAN_RENDERER_H_
