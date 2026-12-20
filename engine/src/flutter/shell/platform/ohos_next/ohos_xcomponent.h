// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef FLUTTER_SHELL_PLATFORM_OHOS_NEXT_OHOS_XCOMPONENT_H_
#define FLUTTER_SHELL_PLATFORM_OHOS_NEXT_OHOS_XCOMPONENT_H_

#include <ace/xcomponent/native_interface_xcomponent.h>
#include <arkui/native_node.h>

#include <cstdint>
#include <set>

#include "flutter/shell/platform/embedder/embedder.h"

namespace flutter {

class OhosEngine;

// Hosts a native ARKUI_NODE_XCOMPONENT inside an ArkTS NodeContent slot.
// Receives surface lifecycle and touch/mouse input callbacks directly in C++
// without crossing N-API per event.
//
// All methods and callbacks run on the ArkUI main thread.
class OhosXComponent {
 public:
  OhosXComponent(OhosEngine* engine, FlutterViewId view_id);
  ~OhosXComponent();

  OhosXComponent(const OhosXComponent&) = delete;
  OhosXComponent& operator=(const OhosXComponent&) = delete;

  // Creates the native XComponent node, registers callbacks, and mounts it into
  // |content|.
  bool Attach(ArkUI_NodeContentHandle content);

  // Stops forwarding callbacks to |engine_| (used before engine shutdown so
  // teardown does not re-enter OhosEngine).
  void DetachCallbacks();

  // Removes the native node from its NodeContent and disposes it.
  void Dispose();

 private:
  static OhosXComponent* FromNative(OH_NativeXComponent* component);

  static void OnSurfaceCreatedCB(OH_NativeXComponent* component, void* window);
  static void OnSurfaceChangedCB(OH_NativeXComponent* component, void* window);
  static void OnSurfaceDestroyedCB(OH_NativeXComponent* component,
                                   void* window);
  static void DispatchTouchEventCB(OH_NativeXComponent* component,
                                   void* window);
  static void DispatchMouseEventCB(OH_NativeXComponent* component,
                                   void* window);
  static void DispatchHoverEventCB(OH_NativeXComponent* component,
                                   bool is_hover);

  void OnSurfaceCreated(OH_NativeXComponent* component, void* window);
  void OnSurfaceChanged(OH_NativeXComponent* component, void* window);
  void OnSurfaceDestroyed();
  void OnDispatchTouchEvent(OH_NativeXComponent* component, void* window);
  void OnDispatchMouseEvent(OH_NativeXComponent* component, void* window);
  void OnDispatchHoverEvent(bool is_hover);

  OhosEngine* engine_;
  const FlutterViewId view_id_;

  ArkUI_NativeNodeAPI_1* node_api_ = nullptr;
  ArkUI_NodeContentHandle content_ = nullptr;
  ArkUI_NodeHandle node_ = nullptr;
  OH_NativeXComponent* xcomponent_ = nullptr;
  OH_NativeXComponent_Callback callback_ = {};
  OH_NativeXComponent_MouseEvent_Callback mouse_callback_ = {};

  std::set<int32_t> active_touch_ids_;
  int64_t mouse_buttons_ = 0;
  double last_mouse_x_ = 0.0;
  double last_mouse_y_ = 0.0;
  bool mouse_hovering_ = false;
};

}  // namespace flutter

#endif  // FLUTTER_SHELL_PLATFORM_OHOS_NEXT_OHOS_XCOMPONENT_H_
