// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "flutter/shell/platform/ohos_next/ohos_vulkan_renderer.h"

#include <algorithm>
#include <cassert>
#include <cstring>
#include <limits>
#include <optional>

#include "flutter/shell/platform/ohos_next/ohos_logging.h"

namespace flutter {

namespace {

constexpr uint32_t kVulkanApiVersion = VK_API_VERSION_1_1;

VkCompositeAlphaFlagBitsKHR ChooseCompositeAlpha(
    VkCompositeAlphaFlagsKHR supported) {
  constexpr VkCompositeAlphaFlagBitsKHR kPreferred[] = {
      VK_COMPOSITE_ALPHA_OPAQUE_BIT_KHR,
      VK_COMPOSITE_ALPHA_INHERIT_BIT_KHR,
      VK_COMPOSITE_ALPHA_PRE_MULTIPLIED_BIT_KHR,
      VK_COMPOSITE_ALPHA_POST_MULTIPLIED_BIT_KHR,
  };
  for (VkCompositeAlphaFlagBitsKHR flag : kPreferred) {
    if ((supported & flag) != 0) {
      return flag;
    }
  }
  return VK_COMPOSITE_ALPHA_OPAQUE_BIT_KHR;
}

std::optional<VkSurfaceFormatKHR> ChooseSurfaceFormat(
    const std::vector<VkSurfaceFormatKHR>& formats) {
  auto is_supported = [](VkFormat format) {
    return format == VK_FORMAT_R8G8B8A8_UNORM ||
           format == VK_FORMAT_B8G8R8A8_UNORM;
  };
  for (const auto& fmt : formats) {
    if (is_supported(fmt.format) &&
        fmt.colorSpace == VK_COLOR_SPACE_SRGB_NONLINEAR_KHR) {
      return fmt;
    }
  }
  for (const auto& fmt : formats) {
    if (is_supported(fmt.format)) {
      return fmt;
    }
  }
  return std::nullopt;
}

}  // namespace

std::mutex& OhosVulkanRenderer::QueueMutex() {
  static std::mutex mutex;
  return mutex;
}

VkResult VKAPI_CALL
OhosVulkanRenderer::LockedQueueSubmit(VkQueue queue,
                                      uint32_t submit_count,
                                      const VkSubmitInfo* submits,
                                      VkFence fence) {
  std::lock_guard<std::mutex> lock(QueueMutex());
  return vkQueueSubmit(queue, submit_count, submits, fence);
}

VkResult VKAPI_CALL OhosVulkanRenderer::LockedQueueWaitIdle(VkQueue queue) {
  std::lock_guard<std::mutex> lock(QueueMutex());
  return vkQueueWaitIdle(queue);
}

VkResult VKAPI_CALL OhosVulkanRenderer::LockedDeviceWaitIdle(VkDevice device) {
  std::lock_guard<std::mutex> lock(QueueMutex());
  return vkDeviceWaitIdle(device);
}

OhosVulkanRenderer::OhosVulkanRenderer() = default;

OhosVulkanRenderer::~OhosVulkanRenderer() {
  Shutdown();
}

bool OhosVulkanRenderer::Initialize() {
  if (device_ != VK_NULL_HANDLE) {
    return true;
  }

  enabled_instance_extensions_ = {
      VK_KHR_SURFACE_EXTENSION_NAME,
      VK_OHOS_SURFACE_EXTENSION_NAME,
  };

  VkApplicationInfo app_info = {};
  app_info.sType = VK_STRUCTURE_TYPE_APPLICATION_INFO;
  app_info.pApplicationName = "Flutter";
  app_info.applicationVersion = VK_MAKE_VERSION(1, 0, 0);
  app_info.pEngineName = "Flutter";
  app_info.engineVersion = VK_MAKE_VERSION(1, 0, 0);
  app_info.apiVersion = kVulkanApiVersion;

  VkInstanceCreateInfo instance_info = {};
  instance_info.sType = VK_STRUCTURE_TYPE_INSTANCE_CREATE_INFO;
  instance_info.pApplicationInfo = &app_info;
  instance_info.enabledExtensionCount =
      static_cast<uint32_t>(enabled_instance_extensions_.size());
  instance_info.ppEnabledExtensionNames = enabled_instance_extensions_.data();

  VkResult result = vkCreateInstance(&instance_info, nullptr, &instance_);
  if (result != VK_SUCCESS || instance_ == VK_NULL_HANDLE) {
    OHOS_LOG_ERROR("vkCreateInstance failed: %{public}d", result);
    Shutdown();
    return false;
  }

  vk_create_surface_ohos_ = reinterpret_cast<PFN_vkCreateSurfaceOHOS>(
      vkGetInstanceProcAddr(instance_, "vkCreateSurfaceOHOS"));
  if (vk_create_surface_ohos_ == nullptr) {
    OHOS_LOG_ERROR("vkCreateSurfaceOHOS is unavailable");
    Shutdown();
    return false;
  }

  uint32_t device_count = 0;
  result = vkEnumeratePhysicalDevices(instance_, &device_count, nullptr);
  if (result != VK_SUCCESS || device_count == 0) {
    OHOS_LOG_ERROR("No Vulkan physical devices found (result=%{public}d)",
                   result);
    Shutdown();
    return false;
  }

  std::vector<VkPhysicalDevice> physical_devices(device_count);
  vkEnumeratePhysicalDevices(instance_, &device_count, physical_devices.data());

  for (VkPhysicalDevice candidate : physical_devices) {
    uint32_t qfp_count = 0;
    vkGetPhysicalDeviceQueueFamilyProperties(candidate, &qfp_count, nullptr);
    std::vector<VkQueueFamilyProperties> qfp(qfp_count);
    vkGetPhysicalDeviceQueueFamilyProperties(candidate, &qfp_count, qfp.data());

    std::optional<uint32_t> graphics_queue;
    for (uint32_t i = 0; i < qfp_count; ++i) {
      if ((qfp[i].queueFlags & VK_QUEUE_GRAPHICS_BIT) != 0) {
        graphics_queue = i;
        break;
      }
    }
    if (!graphics_queue) {
      continue;
    }

    uint32_t ext_count = 0;
    vkEnumerateDeviceExtensionProperties(candidate, nullptr, &ext_count,
                                         nullptr);
    std::vector<VkExtensionProperties> available_exts(ext_count);
    vkEnumerateDeviceExtensionProperties(candidate, nullptr, &ext_count,
                                         available_exts.data());

    bool has_swapchain = false;
    std::vector<const char*> selected_exts;
    for (const auto& ext : available_exts) {
      if (std::strcmp(ext.extensionName, VK_KHR_SWAPCHAIN_EXTENSION_NAME) ==
          0) {
        has_swapchain = true;
        selected_exts.push_back(VK_KHR_SWAPCHAIN_EXTENSION_NAME);
      } else if (std::strcmp(ext.extensionName,
                             VK_KHR_GET_MEMORY_REQUIREMENTS_2_EXTENSION_NAME) ==
                 0) {
        selected_exts.push_back(
            VK_KHR_GET_MEMORY_REQUIREMENTS_2_EXTENSION_NAME);
      }
    }
    if (!has_swapchain) {
      continue;
    }

    VkPhysicalDeviceProperties props = {};
    vkGetPhysicalDeviceProperties(candidate, &props);
    OHOS_LOG_INFO("Selected Vulkan physical device: %{public}s",
                  props.deviceName);

    physical_device_ = candidate;
    queue_family_index_ = *graphics_queue;
    enabled_device_extensions_ = std::move(selected_exts);
    break;
  }

  if (physical_device_ == VK_NULL_HANDLE) {
    OHOS_LOG_ERROR("No compatible Vulkan physical device found");
    Shutdown();
    return false;
  }

  float queue_priority = 1.0f;
  VkDeviceQueueCreateInfo queue_info = {};
  queue_info.sType = VK_STRUCTURE_TYPE_DEVICE_QUEUE_CREATE_INFO;
  queue_info.queueFamilyIndex = queue_family_index_;
  queue_info.queueCount = 1;
  queue_info.pQueuePriorities = &queue_priority;

  VkPhysicalDeviceFeatures device_features = {};
  VkDeviceCreateInfo device_info = {};
  device_info.sType = VK_STRUCTURE_TYPE_DEVICE_CREATE_INFO;
  device_info.queueCreateInfoCount = 1;
  device_info.pQueueCreateInfos = &queue_info;
  device_info.enabledExtensionCount =
      static_cast<uint32_t>(enabled_device_extensions_.size());
  device_info.ppEnabledExtensionNames = enabled_device_extensions_.data();
  device_info.pEnabledFeatures = &device_features;

  result = vkCreateDevice(physical_device_, &device_info, nullptr, &device_);
  if (result != VK_SUCCESS || device_ == VK_NULL_HANDLE) {
    OHOS_LOG_ERROR("vkCreateDevice failed: %{public}d", result);
    Shutdown();
    return false;
  }

  vkGetDeviceQueue(device_, queue_family_index_, 0, &queue_);

  VkCommandPoolCreateInfo pool_info = {};
  pool_info.sType = VK_STRUCTURE_TYPE_COMMAND_POOL_CREATE_INFO;
  pool_info.queueFamilyIndex = queue_family_index_;
  if (vkCreateCommandPool(device_, &pool_info, nullptr, &command_pool_) !=
      VK_SUCCESS) {
    OHOS_LOG_ERROR("vkCreateCommandPool failed");
    Shutdown();
    return false;
  }

  OHOS_LOG_INFO("Vulkan renderer initialized");
  return true;
}

void OhosVulkanRenderer::FillRendererConfig(FlutterRendererConfig* config) {
  config->type = kVulkan;
  config->vulkan.struct_size = sizeof(FlutterVulkanRendererConfig);
  config->vulkan.version = kVulkanApiVersion;
  config->vulkan.instance = instance_;
  config->vulkan.physical_device = physical_device_;
  config->vulkan.device = device_;
  config->vulkan.queue_family_index = queue_family_index_;
  config->vulkan.queue = queue_;
  config->vulkan.enabled_instance_extension_count =
      enabled_instance_extensions_.size();
  config->vulkan.enabled_instance_extensions =
      enabled_instance_extensions_.data();
  config->vulkan.enabled_device_extension_count =
      enabled_device_extensions_.size();
  config->vulkan.enabled_device_extensions = enabled_device_extensions_.data();
  config->vulkan.get_instance_proc_address_callback =
      &OhosVulkanRenderer::GetInstanceProcAddressCallback;
  // TODO(knopp): Fix Flutter's embedder API (embedder.cc and
  // EmbedderSurfaceVulkan*) upstream so get_next_image_callback and
  // present_image_callback are optional when a FlutterCompositor is supplied,
  // then remove these dummy callbacks.
  config->vulkan.get_next_image_callback =
      [](void* /* user_data */,
         const FlutterFrameInfo* /* info */) -> FlutterVulkanImage {
    assert(false &&
           "get_next_image_callback should not be called in compositor mode");
    return {};
  };
  config->vulkan.present_image_callback =
      [](void* /* user_data */, const FlutterVulkanImage* /* image */) -> bool {
    assert(false &&
           "present_image_callback should not be called in compositor mode");
    return false;
  };
}

bool OhosVulkanRenderer::AttachWindow(FlutterViewId view_id,
                                      OHNativeWindow* window,
                                      uint32_t width,
                                      uint32_t height) {
  std::lock_guard<std::mutex> lock(surface_mutex_);
  auto existing = views_.find(view_id);
  if (existing != views_.end()) {
    DestroyViewSurfaceLocked(existing->second.get());
    views_.erase(existing);
  }

  if (window == nullptr || instance_ == VK_NULL_HANDLE ||
      device_ == VK_NULL_HANDLE || vk_create_surface_ohos_ == nullptr) {
    if (window != nullptr) {
      OH_NativeWindow_DestroyNativeWindow(window);
    }
    return false;
  }

  auto view = std::make_unique<ViewSurface>();

  VkSurfaceCreateInfoOHOS surface_info = {};
  surface_info.sType = VK_STRUCTURE_TYPE_SURFACE_CREATE_INFO_OHOS;
  surface_info.window = window;

  VkResult result = vk_create_surface_ohos_(instance_, &surface_info, nullptr,
                                            &view->surface);
  if (result != VK_SUCCESS || view->surface == VK_NULL_HANDLE) {
    OHOS_LOG_ERROR("vkCreateSurfaceOHOS(view=%{public}lld) failed: %{public}d",
                   static_cast<long long>(view_id), result);
    OH_NativeWindow_DestroyNativeWindow(window);
    return false;
  }

  VkBool32 present_supported = VK_FALSE;
  vkGetPhysicalDeviceSurfaceSupportKHR(physical_device_, queue_family_index_,
                                       view->surface, &present_supported);
  if (present_supported != VK_TRUE) {
    OHOS_LOG_ERROR(
        "Graphics queue does not support OHOS surface (view=%{public}lld)",
        static_cast<long long>(view_id));
    vkDestroySurfaceKHR(instance_, view->surface, nullptr);
    OH_NativeWindow_DestroyNativeWindow(window);
    return false;
  }

  VkFenceCreateInfo fence_info = {};
  fence_info.sType = VK_STRUCTURE_TYPE_FENCE_CREATE_INFO;
  if (vkCreateFence(device_, &fence_info, nullptr, &view->image_ready_fence) !=
      VK_SUCCESS) {
    OHOS_LOG_ERROR("Failed to create image_ready_fence for view %{public}lld",
                   static_cast<long long>(view_id));
    view->window = window;
    DestroyViewSurfaceLocked(view.get());
    return false;
  }

  view->window = window;
  view->width = width;
  view->height = height;
  view->swapchain_dirty = true;
  views_[view_id] = std::move(view);

  OHOS_LOG_INFO(
      "Attached OHOS Vulkan surface for view %{public}lld "
      "(%{public}ux%{public}u)",
      static_cast<long long>(view_id), width, height);
  return true;
}

void OhosVulkanRenderer::Resize(FlutterViewId view_id,
                                uint32_t width,
                                uint32_t height) {
  std::lock_guard<std::mutex> lock(surface_mutex_);
  auto it = views_.find(view_id);
  if (it == views_.end()) {
    return;
  }
  ViewSurface* view = it->second.get();
  if (view->width == width && view->height == height) {
    return;
  }
  view->width = width;
  view->height = height;
  view->swapchain_dirty = true;
}

void OhosVulkanRenderer::DetachWindow(FlutterViewId view_id) {
  std::lock_guard<std::mutex> lock(surface_mutex_);
  auto it = views_.find(view_id);
  if (it == views_.end()) {
    return;
  }
  DestroyViewSurfaceLocked(it->second.get());
  views_.erase(it);
}

void OhosVulkanRenderer::DestroySwapchainLocked(ViewSurface* view) {
  if (device_ == VK_NULL_HANDLE || view == nullptr) {
    return;
  }
  {
    std::lock_guard<std::mutex> qlock(QueueMutex());
    vkDeviceWaitIdle(device_);
  }
  std::vector<VkCommandBuffer> cmd_buffers;
  cmd_buffers.reserve(view->images.size());
  for (SwapchainImage& slot : view->images) {
    if (slot.transition_buffer != VK_NULL_HANDLE) {
      cmd_buffers.push_back(slot.transition_buffer);
    }
    if (slot.present_fence != VK_NULL_HANDLE) {
      vkDestroyFence(device_, slot.present_fence, nullptr);
    }
    if (slot.present_semaphore != VK_NULL_HANDLE) {
      vkDestroySemaphore(device_, slot.present_semaphore, nullptr);
    }
  }
  if (!cmd_buffers.empty() && command_pool_ != VK_NULL_HANDLE) {
    vkFreeCommandBuffers(device_, command_pool_,
                         static_cast<uint32_t>(cmd_buffers.size()),
                         cmd_buffers.data());
  }
  view->images.clear();
  view->swapchain_extent = {0, 0};
  if (view->swapchain != VK_NULL_HANDLE) {
    vkDestroySwapchainKHR(device_, view->swapchain, nullptr);
    view->swapchain = VK_NULL_HANDLE;
  }
}

void OhosVulkanRenderer::DestroyViewSurfaceLocked(ViewSurface* view) {
  if (view == nullptr) {
    return;
  }
  DestroySwapchainLocked(view);
  if (device_ != VK_NULL_HANDLE && view->image_ready_fence != VK_NULL_HANDLE) {
    vkDestroyFence(device_, view->image_ready_fence, nullptr);
    view->image_ready_fence = VK_NULL_HANDLE;
  }
  if (view->surface != VK_NULL_HANDLE && instance_ != VK_NULL_HANDLE) {
    vkDestroySurfaceKHR(instance_, view->surface, nullptr);
    view->surface = VK_NULL_HANDLE;
  }
  if (view->window != nullptr) {
    OH_NativeWindow_DestroyNativeWindow(view->window);
    view->window = nullptr;
  }
  view->width = 0;
  view->height = 0;
  view->swapchain_dirty = false;
}

bool OhosVulkanRenderer::CreateOrRecreateSwapchainLocked(
    ViewSurface* view,
    uint32_t requested_width,
    uint32_t requested_height) {
  if (view == nullptr || view->surface == VK_NULL_HANDLE ||
      device_ == VK_NULL_HANDLE || requested_width == 0 ||
      requested_height == 0) {
    return false;
  }

  DestroySwapchainLocked(view);
  view->swapchain_dirty = false;

  uint32_t format_count = 0;
  vkGetPhysicalDeviceSurfaceFormatsKHR(physical_device_, view->surface,
                                       &format_count, nullptr);
  if (format_count == 0) {
    OHOS_LOG_ERROR("No Vulkan surface formats available");
    return false;
  }
  std::vector<VkSurfaceFormatKHR> formats(format_count);
  vkGetPhysicalDeviceSurfaceFormatsKHR(physical_device_, view->surface,
                                       &format_count, formats.data());

  std::optional<VkSurfaceFormatKHR> selected_format =
      ChooseSurfaceFormat(formats);
  if (!selected_format) {
    OHOS_LOG_ERROR(
        "No supported Vulkan surface format (R8G8B8A8_UNORM or B8G8R8A8_UNORM) "
        "available");
    return false;
  }
  view->surface_format = *selected_format;

  VkSurfaceCapabilitiesKHR caps = {};
  if (vkGetPhysicalDeviceSurfaceCapabilitiesKHR(physical_device_, view->surface,
                                                &caps) != VK_SUCCESS) {
    OHOS_LOG_ERROR("vkGetPhysicalDeviceSurfaceCapabilitiesKHR failed");
    return false;
  }

  VkExtent2D extent = {};
  if (caps.currentExtent.width != std::numeric_limits<uint32_t>::max() &&
      caps.currentExtent.width > 0 && caps.currentExtent.height > 0) {
    extent = caps.currentExtent;
  } else {
    extent.width = std::clamp(requested_width, caps.minImageExtent.width,
                              caps.maxImageExtent.width);
    extent.height = std::clamp(requested_height, caps.minImageExtent.height,
                               caps.maxImageExtent.height);
  }
  if (extent.width == 0 || extent.height == 0) {
    return false;
  }

  uint32_t min_image_count = caps.minImageCount + 1;
  if (caps.maxImageCount > 0 && min_image_count > caps.maxImageCount) {
    min_image_count = caps.maxImageCount;
  }

  VkImageUsageFlags usage = VK_IMAGE_USAGE_COLOR_ATTACHMENT_BIT;
  usage |= caps.supportedUsageFlags &
           (VK_IMAGE_USAGE_TRANSFER_SRC_BIT | VK_IMAGE_USAGE_TRANSFER_DST_BIT |
            VK_IMAGE_USAGE_SAMPLED_BIT);

  VkSwapchainCreateInfoKHR create_info = {};
  create_info.sType = VK_STRUCTURE_TYPE_SWAPCHAIN_CREATE_INFO_KHR;
  create_info.surface = view->surface;
  create_info.minImageCount = min_image_count;
  create_info.imageFormat = view->surface_format.format;
  create_info.imageColorSpace = view->surface_format.colorSpace;
  create_info.imageExtent = extent;
  create_info.imageArrayLayers = 1;
  create_info.imageUsage = usage;
  create_info.imageSharingMode = VK_SHARING_MODE_EXCLUSIVE;
  create_info.preTransform = caps.currentTransform;
  create_info.compositeAlpha =
      ChooseCompositeAlpha(caps.supportedCompositeAlpha);
  create_info.presentMode = VK_PRESENT_MODE_FIFO_KHR;
  create_info.clipped = VK_TRUE;

  VkResult result =
      vkCreateSwapchainKHR(device_, &create_info, nullptr, &view->swapchain);
  if (result != VK_SUCCESS || view->swapchain == VK_NULL_HANDLE) {
    OHOS_LOG_ERROR("vkCreateSwapchainKHR failed: %{public}d", result);
    view->swapchain = VK_NULL_HANDLE;
    return false;
  }
  view->swapchain_extent = extent;

  uint32_t image_count = 0;
  vkGetSwapchainImagesKHR(device_, view->swapchain, &image_count, nullptr);
  std::vector<VkImage> raw_images(image_count);
  vkGetSwapchainImagesKHR(device_, view->swapchain, &image_count,
                          raw_images.data());

  std::vector<VkCommandBuffer> cmd_buffers(image_count, VK_NULL_HANDLE);
  VkCommandBufferAllocateInfo alloc_info = {};
  alloc_info.sType = VK_STRUCTURE_TYPE_COMMAND_BUFFER_ALLOCATE_INFO;
  alloc_info.commandPool = command_pool_;
  alloc_info.level = VK_COMMAND_BUFFER_LEVEL_PRIMARY;
  alloc_info.commandBufferCount = image_count;
  if (vkAllocateCommandBuffers(device_, &alloc_info, cmd_buffers.data()) !=
      VK_SUCCESS) {
    OHOS_LOG_ERROR("vkAllocateCommandBuffers failed");
    DestroySwapchainLocked(view);
    return false;
  }

  view->images.resize(image_count);
  for (uint32_t i = 0; i < image_count; ++i) {
    view->images[i].image = raw_images[i];
    view->images[i].transition_buffer = cmd_buffers[i];
  }

  VkSemaphoreCreateInfo sem_info = {};
  sem_info.sType = VK_STRUCTURE_TYPE_SEMAPHORE_CREATE_INFO;
  VkFenceCreateInfo fence_info = {};
  fence_info.sType = VK_STRUCTURE_TYPE_FENCE_CREATE_INFO;
  for (SwapchainImage& slot : view->images) {
    VkCommandBufferBeginInfo begin_info = {};
    begin_info.sType = VK_STRUCTURE_TYPE_COMMAND_BUFFER_BEGIN_INFO;
    vkBeginCommandBuffer(slot.transition_buffer, &begin_info);

    VkImageMemoryBarrier barrier = {};
    barrier.sType = VK_STRUCTURE_TYPE_IMAGE_MEMORY_BARRIER;
    barrier.srcAccessMask = VK_ACCESS_COLOR_ATTACHMENT_WRITE_BIT;
    barrier.dstAccessMask = 0;
    barrier.oldLayout = VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL;
    barrier.newLayout = VK_IMAGE_LAYOUT_PRESENT_SRC_KHR;
    barrier.srcQueueFamilyIndex = VK_QUEUE_FAMILY_IGNORED;
    barrier.dstQueueFamilyIndex = VK_QUEUE_FAMILY_IGNORED;
    barrier.image = slot.image;
    barrier.subresourceRange.aspectMask = VK_IMAGE_ASPECT_COLOR_BIT;
    barrier.subresourceRange.baseMipLevel = 0;
    barrier.subresourceRange.levelCount = 1;
    barrier.subresourceRange.baseArrayLayer = 0;
    barrier.subresourceRange.layerCount = 1;

    vkCmdPipelineBarrier(slot.transition_buffer,
                         VK_PIPELINE_STAGE_COLOR_ATTACHMENT_OUTPUT_BIT,
                         VK_PIPELINE_STAGE_BOTTOM_OF_PIPE_BIT, 0, 0, nullptr, 0,
                         nullptr, 1, &barrier);
    vkEndCommandBuffer(slot.transition_buffer);

    if (vkCreateSemaphore(device_, &sem_info, nullptr,
                          &slot.present_semaphore) != VK_SUCCESS ||
        vkCreateFence(device_, &fence_info, nullptr, &slot.present_fence) !=
            VK_SUCCESS) {
      OHOS_LOG_ERROR("Failed to create per-image swapchain sync primitives");
      DestroySwapchainLocked(view);
      return false;
    }
  }

  OHOS_LOG_INFO(
      "Created Vulkan swapchain %{public}ux%{public}u (%{public}u images, "
      "format=%{public}d)",
      extent.width, extent.height, image_count, view->surface_format.format);
  return true;
}

void OhosVulkanRenderer::Shutdown() {
  std::lock_guard<std::mutex> lock(surface_mutex_);
  for (auto& [view_id, view] : views_) {
    DestroyViewSurfaceLocked(view.get());
  }
  views_.clear();
  if (device_ != VK_NULL_HANDLE) {
    if (command_pool_ != VK_NULL_HANDLE) {
      vkDestroyCommandPool(device_, command_pool_, nullptr);
      command_pool_ = VK_NULL_HANDLE;
    }
    vkDestroyDevice(device_, nullptr);
    device_ = VK_NULL_HANDLE;
  }
  queue_ = VK_NULL_HANDLE;
  physical_device_ = VK_NULL_HANDLE;
  vk_create_surface_ohos_ = nullptr;
  if (instance_ != VK_NULL_HANDLE) {
    vkDestroyInstance(instance_, nullptr);
    instance_ = VK_NULL_HANDLE;
  }
}

PFN_vkVoidFunction VKAPI_CALL
OhosVulkanRenderer::WrappedGetDeviceProcAddr(VkDevice device,
                                             const char* procname) {
  if (procname != nullptr) {
    if (std::strcmp(procname, "vkQueueSubmit") == 0) {
      PFN_vkQueueSubmit fn = &OhosVulkanRenderer::LockedQueueSubmit;
      return reinterpret_cast<PFN_vkVoidFunction>(fn);
    }
    if (std::strcmp(procname, "vkQueueWaitIdle") == 0) {
      PFN_vkQueueWaitIdle fn = &OhosVulkanRenderer::LockedQueueWaitIdle;
      return reinterpret_cast<PFN_vkVoidFunction>(fn);
    }
    if (std::strcmp(procname, "vkDeviceWaitIdle") == 0) {
      PFN_vkDeviceWaitIdle fn = &OhosVulkanRenderer::LockedDeviceWaitIdle;
      return reinterpret_cast<PFN_vkVoidFunction>(fn);
    }
  }
  return vkGetDeviceProcAddr(device, procname);
}

PFN_vkVoidFunction VKAPI_CALL
OhosVulkanRenderer::WrappedGetInstanceProcAddr(VkInstance instance,
                                               const char* procname) {
  if (procname != nullptr) {
    if (std::strcmp(procname, "vkGetInstanceProcAddr") == 0) {
      PFN_vkGetInstanceProcAddr fn =
          &OhosVulkanRenderer::WrappedGetInstanceProcAddr;
      return reinterpret_cast<PFN_vkVoidFunction>(fn);
    }
    if (std::strcmp(procname, "vkGetDeviceProcAddr") == 0) {
      PFN_vkGetDeviceProcAddr fn =
          &OhosVulkanRenderer::WrappedGetDeviceProcAddr;
      return reinterpret_cast<PFN_vkVoidFunction>(fn);
    }
    if (std::strcmp(procname, "vkQueueSubmit") == 0) {
      PFN_vkQueueSubmit fn = &OhosVulkanRenderer::LockedQueueSubmit;
      return reinterpret_cast<PFN_vkVoidFunction>(fn);
    }
    if (std::strcmp(procname, "vkQueueWaitIdle") == 0) {
      PFN_vkQueueWaitIdle fn = &OhosVulkanRenderer::LockedQueueWaitIdle;
      return reinterpret_cast<PFN_vkVoidFunction>(fn);
    }
    if (std::strcmp(procname, "vkDeviceWaitIdle") == 0) {
      PFN_vkDeviceWaitIdle fn = &OhosVulkanRenderer::LockedDeviceWaitIdle;
      return reinterpret_cast<PFN_vkVoidFunction>(fn);
    }
  }
  return vkGetInstanceProcAddr(instance, procname);
}

void* OhosVulkanRenderer::GetInstanceProcAddressCallback(
    void* /* user_data */,
    FlutterVulkanInstanceHandle instance,
    const char* procname) {
  return reinterpret_cast<void*>(WrappedGetInstanceProcAddr(
      reinterpret_cast<VkInstance>(instance), procname));
}

FlutterVulkanImage OhosVulkanRenderer::GetNextImage(FlutterViewId view_id,
                                                    uint32_t width,
                                                    uint32_t height) {
  if (width == 0 || height == 0) {
    return {};
  }
  std::lock_guard<std::mutex> lock(surface_mutex_);
  auto it = views_.find(view_id);
  if (it == views_.end()) {
    return {};
  }
  ViewSurface* view = it->second.get();
  if (view->surface == VK_NULL_HANDLE) {
    return {};
  }
  if (view->swapchain == VK_NULL_HANDLE || view->swapchain_dirty ||
      view->swapchain_extent.width != width ||
      view->swapchain_extent.height != height) {
    if (!CreateOrRecreateSwapchainLocked(view, width, height)) {
      return {};
    }
  }
  if (view->swapchain_extent.width != width ||
      view->swapchain_extent.height != height) {
    // Surface extent differs from the size Flutter requested (e.g. a stale
    // frame in flight during resize). Refuse the backing store rather than
    // handing the engine an image whose dimensions do not match config->size.
    return {};
  }

  uint32_t image_index = 0;
  VkResult result = vkAcquireNextImageKHR(
      device_, view->swapchain, UINT64_MAX, VK_NULL_HANDLE,
      view->image_ready_fence, &image_index);
  if (result == VK_ERROR_OUT_OF_DATE_KHR) {
    if (!CreateOrRecreateSwapchainLocked(view, width, height) ||
        view->swapchain_extent.width != width ||
        view->swapchain_extent.height != height) {
      return {};
    }
    result = vkAcquireNextImageKHR(device_, view->swapchain, UINT64_MAX,
                                   VK_NULL_HANDLE, view->image_ready_fence,
                                   &image_index);
  }
  if (result != VK_SUCCESS && result != VK_SUBOPTIMAL_KHR) {
    OHOS_LOG_ERROR("vkAcquireNextImageKHR failed: %{public}d", result);
    return {};
  }

  vkWaitForFences(device_, 1, &view->image_ready_fence, VK_TRUE, UINT64_MAX);
  vkResetFences(device_, 1, &view->image_ready_fence);

  SwapchainImage& slot = view->images[image_index];
  if (slot.present_in_flight) {
    vkWaitForFences(device_, 1, &slot.present_fence, VK_TRUE, UINT64_MAX);
    vkResetFences(device_, 1, &slot.present_fence);
    slot.present_in_flight = false;
  }

  FlutterVulkanImage out = {};
  out.struct_size = sizeof(FlutterVulkanImage);
  out.image = reinterpret_cast<uint64_t>(slot.image);
  out.format = static_cast<uint32_t>(view->surface_format.format);
  return out;
}

bool OhosVulkanRenderer::PresentImage(FlutterViewId view_id,
                                      const FlutterVulkanImage* image) {
  if (image == nullptr || image->image == 0) {
    return false;
  }
  std::lock_guard<std::mutex> lock(surface_mutex_);
  auto it = views_.find(view_id);
  if (it == views_.end()) {
    return false;
  }
  ViewSurface* view = it->second.get();
  if (view->swapchain == VK_NULL_HANDLE) {
    return false;
  }

  const VkImage target_image = reinterpret_cast<VkImage>(image->image);
  std::optional<uint32_t> image_index;
  for (uint32_t i = 0; i < view->images.size(); ++i) {
    if (view->images[i].image == target_image) {
      image_index = i;
      break;
    }
  }
  if (!image_index) {
    OHOS_LOG_WARN(
        "PresentImage(view=%{public}lld): image does not belong to current "
        "swapchain",
        static_cast<long long>(view_id));
    return false;
  }

  SwapchainImage& slot = view->images[*image_index];
  if (slot.present_in_flight) {
    vkWaitForFences(device_, 1, &slot.present_fence, VK_TRUE, UINT64_MAX);
    vkResetFences(device_, 1, &slot.present_fence);
    slot.present_in_flight = false;
  }

  VkResult present_result = VK_SUCCESS;
  {
    std::lock_guard<std::mutex> qlock(QueueMutex());

    VkSubmitInfo submit_info = {};
    submit_info.sType = VK_STRUCTURE_TYPE_SUBMIT_INFO;
    submit_info.commandBufferCount = 1;
    submit_info.pCommandBuffers = &slot.transition_buffer;
    submit_info.signalSemaphoreCount = 1;
    submit_info.pSignalSemaphores = &slot.present_semaphore;

    VkResult submit_result =
        vkQueueSubmit(queue_, 1, &submit_info, slot.present_fence);
    if (submit_result != VK_SUCCESS) {
      OHOS_LOG_ERROR("vkQueueSubmit (present transition) failed: %{public}d",
                     submit_result);
      return false;
    }
    slot.present_in_flight = true;

    VkPresentInfoKHR present_info = {};
    present_info.sType = VK_STRUCTURE_TYPE_PRESENT_INFO_KHR;
    present_info.waitSemaphoreCount = 1;
    present_info.pWaitSemaphores = &slot.present_semaphore;
    present_info.swapchainCount = 1;
    present_info.pSwapchains = &view->swapchain;
    present_info.pImageIndices = &(*image_index);

    present_result = vkQueuePresentKHR(queue_, &present_info);
  }

  if (present_result == VK_SUBOPTIMAL_KHR ||
      present_result == VK_ERROR_OUT_OF_DATE_KHR) {
    view->swapchain_dirty = true;
  }
  return present_result == VK_SUCCESS || present_result == VK_SUBOPTIMAL_KHR;
}

}  // namespace flutter
