// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "flutter/shell/platform/ohos_next/ohos_xcomponent.h"

#include <arkui/native_interface.h>
#include <native_window/external_window.h>

#include <algorithm>
#include <array>
#include <unordered_map>

#include "flutter/shell/platform/ohos_next/ohos_engine.h"
#include "flutter/shell/platform/ohos_next/ohos_logging.h"

namespace flutter {

namespace {

constexpr int32_t kMouseDeviceId = -1;

// ArkUI main-thread registry mapping OH_NativeXComponent* callbacks back to
// their owning OhosXComponent instance.
std::unordered_map<OH_NativeXComponent*, OhosXComponent*>& InstanceMap() {
  static auto* map =
      new std::unordered_map<OH_NativeXComponent*, OhosXComponent*>();
  return *map;
}

size_t EventTimestampMicros(int64_t timestamp_ns) {
  if (timestamp_ns > 0) {
    return static_cast<size_t>(timestamp_ns / 1000);
  }
  return static_cast<size_t>(FlutterEngineGetCurrentTime() / 1000);
}

FlutterPointerPhase TouchTypeToPhase(OH_NativeXComponent_TouchEventType type) {
  switch (type) {
    case OH_NATIVEXCOMPONENT_DOWN:
      return kDown;
    case OH_NATIVEXCOMPONENT_MOVE:
      return kMove;
    case OH_NATIVEXCOMPONENT_UP:
      return kUp;
    case OH_NATIVEXCOMPONENT_CANCEL:
    case OH_NATIVEXCOMPONENT_UNKNOWN:
      return kCancel;
  }
  return kCancel;
}

FlutterPointerDeviceKind ToolTypeToDeviceKind(
    OH_NativeXComponent_TouchPointToolType tool_type) {
  switch (tool_type) {
    case OH_NATIVEXCOMPONENT_TOOL_TYPE_PEN:
    case OH_NATIVEXCOMPONENT_TOOL_TYPE_BRUSH:
    case OH_NATIVEXCOMPONENT_TOOL_TYPE_PENCIL:
    case OH_NATIVEXCOMPONENT_TOOL_TYPE_AIRBRUSH:
      return kFlutterPointerDeviceKindStylus;
    case OH_NATIVEXCOMPONENT_TOOL_TYPE_RUBBER:
      return kFlutterPointerDeviceKindInvertedStylus;
    case OH_NATIVEXCOMPONENT_TOOL_TYPE_MOUSE:
      return kFlutterPointerDeviceKindMouse;
    case OH_NATIVEXCOMPONENT_TOOL_TYPE_FINGER:
    case OH_NATIVEXCOMPONENT_TOOL_TYPE_LENS:
    case OH_NATIVEXCOMPONENT_TOOL_TYPE_UNKNOWN:
      return kFlutterPointerDeviceKindTouch;
  }
  return kFlutterPointerDeviceKindTouch;
}

int64_t MouseButtonToMask(OH_NativeXComponent_MouseEventButton button) {
  switch (button) {
    case OH_NATIVEXCOMPONENT_LEFT_BUTTON:
      return kFlutterPointerButtonMousePrimary;
    case OH_NATIVEXCOMPONENT_RIGHT_BUTTON:
      return kFlutterPointerButtonMouseSecondary;
    case OH_NATIVEXCOMPONENT_MIDDLE_BUTTON:
      return kFlutterPointerButtonMouseMiddle;
    case OH_NATIVEXCOMPONENT_BACK_BUTTON:
      return kFlutterPointerButtonMouseBack;
    case OH_NATIVEXCOMPONENT_FORWARD_BUTTON:
      return kFlutterPointerButtonMouseForward;
    case OH_NATIVEXCOMPONENT_NONE_BUTTON:
      return 0;
  }
  return 0;
}

template <typename TouchT>
FlutterPointerEvent MakeTouchPointerEvent(OH_NativeXComponent* component,
                                          FlutterViewId view_id,
                                          const TouchT& point,
                                          int64_t fallback_timestamp_ns,
                                          uint32_t point_index) {
  OH_NativeXComponent_TouchPointToolType tool_type =
      OH_NATIVEXCOMPONENT_TOOL_TYPE_FINGER;
  OH_NativeXComponent_GetTouchPointToolType(component, point_index, &tool_type);

  FlutterPointerEvent event = {};
  event.struct_size = sizeof(FlutterPointerEvent);
  event.phase = TouchTypeToPhase(point.type);
  event.timestamp = EventTimestampMicros(
      point.timeStamp > 0 ? point.timeStamp : fallback_timestamp_ns);
  event.x = point.x;
  event.y = point.y;
  event.device = point.id;
  event.signal_kind = kFlutterPointerSignalKindNone;
  event.device_kind = ToolTypeToDeviceKind(tool_type);
  if (event.device_kind == kFlutterPointerDeviceKindStylus ||
      event.device_kind == kFlutterPointerDeviceKindInvertedStylus) {
    if (event.phase == kDown || event.phase == kMove) {
      event.buttons = kFlutterPointerButtonStylusContact;
    }
  }
  event.view_id = view_id;
  event.pressure = point.force;
  event.pressure_min = 0.0;
  event.pressure_max = 1.0;
  return event;
}

}  // namespace

OhosXComponent::OhosXComponent(OhosEngine* engine, FlutterViewId view_id)
    : engine_(engine), view_id_(view_id) {}

OhosXComponent::~OhosXComponent() {
  Dispose();
}

bool OhosXComponent::Attach(ArkUI_NodeContentHandle content) {
  if (content == nullptr) {
    return false;
  }
  OH_ArkUI_GetModuleInterface(ARKUI_NATIVE_NODE, ArkUI_NativeNodeAPI_1,
                              node_api_);
  if (node_api_ == nullptr) {
    OHOS_LOG_ERROR("Failed to acquire ArkUI_NativeNodeAPI_1");
    return false;
  }

  node_ = node_api_->createNode(ARKUI_NODE_XCOMPONENT);
  if (node_ == nullptr) {
    OHOS_LOG_ERROR("Failed to create ARKUI_NODE_XCOMPONENT");
    return false;
  }

  ArkUI_NumberValue full_percent = {.f32 = 1.0f};
  ArkUI_AttributeItem percent_item = {&full_percent, 1};
  node_api_->setAttribute(node_, NODE_WIDTH_PERCENT, &percent_item);
  node_api_->setAttribute(node_, NODE_HEIGHT_PERCENT, &percent_item);

  ArkUI_NumberValue focusable = {.i32 = 1};
  ArkUI_AttributeItem focusable_item = {&focusable, 1};
  node_api_->setAttribute(node_, NODE_FOCUSABLE, &focusable_item);

  xcomponent_ = OH_NativeXComponent_GetNativeXComponent(node_);
  if (xcomponent_ == nullptr) {
    OHOS_LOG_ERROR("OH_NativeXComponent_GetNativeXComponent failed");
    node_api_->disposeNode(node_);
    node_ = nullptr;
    return false;
  }

  callback_.OnSurfaceCreated = &OhosXComponent::OnSurfaceCreatedCB;
  callback_.OnSurfaceChanged = &OhosXComponent::OnSurfaceChangedCB;
  callback_.OnSurfaceDestroyed = &OhosXComponent::OnSurfaceDestroyedCB;
  callback_.DispatchTouchEvent = &OhosXComponent::DispatchTouchEventCB;

  mouse_callback_.DispatchMouseEvent = &OhosXComponent::DispatchMouseEventCB;
  mouse_callback_.DispatchHoverEvent = &OhosXComponent::DispatchHoverEventCB;

  InstanceMap()[xcomponent_] = this;

  int32_t ret = OH_NativeXComponent_RegisterCallback(xcomponent_, &callback_);
  if (ret != OH_NATIVEXCOMPONENT_RESULT_SUCCESS) {
    OHOS_LOG_ERROR("OH_NativeXComponent_RegisterCallback failed: %{public}d",
                   ret);
    Dispose();
    return false;
  }

  ret = OH_NativeXComponent_RegisterMouseEventCallback(xcomponent_,
                                                       &mouse_callback_);
  if (ret != OH_NATIVEXCOMPONENT_RESULT_SUCCESS) {
    OHOS_LOG_WARN(
        "OH_NativeXComponent_RegisterMouseEventCallback failed: %{public}d",
        ret);
  }

  content_ = content;
  ret = OH_ArkUI_NodeContent_AddNode(content_, node_);
  if (ret != ARKUI_ERROR_CODE_NO_ERROR) {
    OHOS_LOG_ERROR("OH_ArkUI_NodeContent_AddNode failed: %{public}d", ret);
    content_ = nullptr;
    Dispose();
    return false;
  }

  return true;
}

void OhosXComponent::DetachCallbacks() {
  if (xcomponent_ != nullptr) {
    InstanceMap().erase(xcomponent_);
    xcomponent_ = nullptr;
  }
  engine_ = nullptr;
}

void OhosXComponent::Dispose() {
  DetachCallbacks();
  if (content_ != nullptr && node_ != nullptr) {
    OH_ArkUI_NodeContent_RemoveNode(content_, node_);
  }
  content_ = nullptr;
  if (node_ != nullptr && node_api_ != nullptr) {
    node_api_->disposeNode(node_);
  }
  node_ = nullptr;
}

// static
OhosXComponent* OhosXComponent::FromNative(OH_NativeXComponent* component) {
  auto it = InstanceMap().find(component);
  return it != InstanceMap().end() ? it->second : nullptr;
}

// static
void OhosXComponent::OnSurfaceCreatedCB(OH_NativeXComponent* component,
                                        void* window) {
  if (auto* self = FromNative(component)) {
    self->OnSurfaceCreated(component, window);
  }
}

// static
void OhosXComponent::OnSurfaceChangedCB(OH_NativeXComponent* component,
                                        void* window) {
  if (auto* self = FromNative(component)) {
    self->OnSurfaceChanged(component, window);
  }
}

// static
void OhosXComponent::OnSurfaceDestroyedCB(OH_NativeXComponent* component,
                                          void* /* window */) {
  if (auto* self = FromNative(component)) {
    self->OnSurfaceDestroyed();
  }
}

// static
void OhosXComponent::DispatchTouchEventCB(OH_NativeXComponent* component,
                                          void* window) {
  if (auto* self = FromNative(component)) {
    self->OnDispatchTouchEvent(component, window);
  }
}

// static
void OhosXComponent::DispatchMouseEventCB(OH_NativeXComponent* component,
                                          void* window) {
  if (auto* self = FromNative(component)) {
    self->OnDispatchMouseEvent(component, window);
  }
}

// static
void OhosXComponent::DispatchHoverEventCB(OH_NativeXComponent* component,
                                          bool is_hover) {
  if (auto* self = FromNative(component)) {
    self->OnDispatchHoverEvent(is_hover);
  }
}

void OhosXComponent::OnSurfaceCreated(OH_NativeXComponent* component,
                                      void* window) {
  if (engine_ == nullptr || window == nullptr) {
    return;
  }
  uint64_t width = 0;
  uint64_t height = 0;
  int32_t ret =
      OH_NativeXComponent_GetXComponentSize(component, window, &width, &height);
  if (ret != OH_NATIVEXCOMPONENT_RESULT_SUCCESS) {
    OHOS_LOG_ERROR("OH_NativeXComponent_GetXComponentSize failed: %{public}d",
                   ret);
    return;
  }

  // Take a reference because OhosVulkanRenderer releases the window on detach.
  ret = OH_NativeWindow_NativeObjectReference(window);
  if (ret != 0) {
    OHOS_LOG_ERROR("OH_NativeWindow_NativeObjectReference failed: %{public}d",
                   ret);
    return;
  }

  engine_->AttachWindow(view_id_, static_cast<OHNativeWindow*>(window),
                        static_cast<uint32_t>(width),
                        static_cast<uint32_t>(height));
}

void OhosXComponent::OnSurfaceChanged(OH_NativeXComponent* component,
                                      void* window) {
  if (engine_ == nullptr || window == nullptr) {
    return;
  }
  uint64_t width = 0;
  uint64_t height = 0;
  int32_t ret =
      OH_NativeXComponent_GetXComponentSize(component, window, &width, &height);
  if (ret != OH_NATIVEXCOMPONENT_RESULT_SUCCESS) {
    OHOS_LOG_ERROR("OH_NativeXComponent_GetXComponentSize failed: %{public}d",
                   ret);
    return;
  }
  engine_->ResizeSurface(view_id_, static_cast<uint32_t>(width),
                         static_cast<uint32_t>(height));
}

void OhosXComponent::OnSurfaceDestroyed() {
  active_touch_ids_.clear();
  mouse_buttons_ = 0;
  mouse_hovering_ = false;
  if (engine_ != nullptr) {
    engine_->DetachSurface(view_id_);
  }
}

void OhosXComponent::OnDispatchTouchEvent(OH_NativeXComponent* component,
                                          void* window) {
  if (engine_ == nullptr || window == nullptr) {
    return;
  }
  OH_NativeXComponent_TouchEvent touch_event = {};
  int32_t ret =
      OH_NativeXComponent_GetTouchEvent(component, window, &touch_event);
  if (ret != OH_NATIVEXCOMPONENT_RESULT_SUCCESS) {
    OHOS_LOG_ERROR("OH_NativeXComponent_GetTouchEvent failed: %{public}d", ret);
    return;
  }

  // Mouse clicks also emit synthetic touch events; ignore them here because
  // DispatchMouseEvent handles mouse input directly.
  OH_NativeXComponent_EventSourceType source_type =
      OH_NATIVEXCOMPONENT_SOURCE_TYPE_UNKNOWN;
  if (OH_NativeXComponent_GetTouchEventSourceType(component, touch_event.id,
                                                  &source_type) ==
          OH_NATIVEXCOMPONENT_RESULT_SUCCESS &&
      source_type == OH_NATIVEXCOMPONENT_SOURCE_TYPE_MOUSE) {
    return;
  }

  // Drop duplicate DOWN/UP transitions for the same finger ID.
  if (touch_event.type == OH_NATIVEXCOMPONENT_DOWN) {
    if (!active_touch_ids_.insert(touch_event.id).second) {
      return;
    }
  } else if (touch_event.type == OH_NATIVEXCOMPONENT_UP) {
    if (active_touch_ids_.erase(touch_event.id) == 0) {
      return;
    }
  } else if (touch_event.type == OH_NATIVEXCOMPONENT_CANCEL) {
    active_touch_ids_.erase(touch_event.id);
  }

  std::array<FlutterPointerEvent, OH_NATIVE_XCOMPONENT_MAX_TOUCH_POINTS_NUMBER>
      events{};
  size_t event_count = 0;

  if (touch_event.type == OH_NATIVEXCOMPONENT_MOVE &&
      touch_event.numPoints > 1) {
    const uint32_t count =
        std::min<uint32_t>(touch_event.numPoints, events.size());
    for (uint32_t i = 0; i < count; ++i) {
      const OH_NativeXComponent_TouchPoint& pt = touch_event.touchPoints[i];
      if (pt.type == OH_NATIVEXCOMPONENT_MOVE &&
          active_touch_ids_.count(pt.id) > 0) {
        events[event_count++] = MakeTouchPointerEvent(component, view_id_, pt,
                                                      touch_event.timeStamp, i);
      }
    }
  }

  if (event_count == 0) {
    events[event_count++] = MakeTouchPointerEvent(
        component, view_id_, touch_event, touch_event.timeStamp, 0);
  }

  engine_->SendPointerEvents(events.data(), event_count);
}

void OhosXComponent::OnDispatchMouseEvent(OH_NativeXComponent* component,
                                          void* window) {
  if (engine_ == nullptr || window == nullptr) {
    return;
  }
  OH_NativeXComponent_MouseEvent mouse_event = {};
  int32_t ret =
      OH_NativeXComponent_GetMouseEvent(component, window, &mouse_event);
  if (ret != OH_NATIVEXCOMPONENT_RESULT_SUCCESS) {
    OHOS_LOG_ERROR("OH_NativeXComponent_GetMouseEvent failed: %{public}d", ret);
    return;
  }

  last_mouse_x_ = mouse_event.x;
  last_mouse_y_ = mouse_event.y;
  mouse_hovering_ = true;

  const int64_t button_mask = MouseButtonToMask(mouse_event.button);
  FlutterPointerPhase phase = kHover;
  switch (mouse_event.action) {
    case OH_NATIVEXCOMPONENT_MOUSE_PRESS: {
      if (button_mask != 0 && (mouse_buttons_ & button_mask) != 0) {
        return;
      }
      const int64_t previous = mouse_buttons_;
      mouse_buttons_ |= button_mask;
      phase = previous == 0 ? kDown : kMove;
      break;
    }
    case OH_NATIVEXCOMPONENT_MOUSE_RELEASE: {
      if (button_mask != 0 && (mouse_buttons_ & button_mask) == 0) {
        return;
      }
      mouse_buttons_ &= ~button_mask;
      phase = mouse_buttons_ == 0 ? kUp : kMove;
      break;
    }
    case OH_NATIVEXCOMPONENT_MOUSE_MOVE:
      phase = mouse_buttons_ != 0 ? kMove : kHover;
      break;
    case OH_NATIVEXCOMPONENT_MOUSE_CANCEL:
      mouse_buttons_ = 0;
      phase = kCancel;
      break;
    case OH_NATIVEXCOMPONENT_MOUSE_NONE:
      return;
  }

  FlutterPointerEvent event = {};
  event.struct_size = sizeof(FlutterPointerEvent);
  event.phase = phase;
  event.timestamp = EventTimestampMicros(mouse_event.timestamp);
  event.x = mouse_event.x;
  event.y = mouse_event.y;
  event.device = kMouseDeviceId;
  event.signal_kind = kFlutterPointerSignalKindNone;
  event.device_kind = kFlutterPointerDeviceKindMouse;
  event.buttons = mouse_buttons_;
  event.view_id = view_id_;
  engine_->SendPointerEvents(&event, 1);
}

void OhosXComponent::OnDispatchHoverEvent(bool is_hover) {
  if (engine_ == nullptr) {
    return;
  }
  if (is_hover) {
    mouse_hovering_ = true;
    return;
  }
  if (!mouse_hovering_) {
    return;
  }
  mouse_hovering_ = false;

  FlutterPointerEvent event = {};
  event.struct_size = sizeof(FlutterPointerEvent);
  event.phase = kRemove;
  event.timestamp = EventTimestampMicros(0);
  event.x = last_mouse_x_;
  event.y = last_mouse_y_;
  event.device = kMouseDeviceId;
  event.signal_kind = kFlutterPointerSignalKindNone;
  event.device_kind = kFlutterPointerDeviceKindMouse;
  event.buttons = 0;
  event.view_id = view_id_;
  engine_->SendPointerEvents(&event, 1);
}

}  // namespace flutter
