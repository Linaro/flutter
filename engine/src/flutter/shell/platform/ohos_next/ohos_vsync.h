// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef FLUTTER_SHELL_PLATFORM_OHOS_NEXT_OHOS_VSYNC_H_
#define FLUTTER_SHELL_PLATFORM_OHOS_NEXT_OHOS_VSYNC_H_

#include <ace/xcomponent/native_interface_xcomponent.h>
#include <arkui/native_node.h>
#include <native_vsync/native_vsync.h>

#include <cstdint>
#include <memory>
#include <mutex>
#include <unordered_map>
#include <vector>

#include "flutter/shell/platform/ohos_next/ohos_function.h"

namespace flutter {

class OhosPlatformTaskRunner;

struct NativeVSyncDeleter {
  void operator()(OH_NativeVSync* vsync) const {
    OH_NativeVSync_Destroy(vsync);
  }
};

using NativeVSyncPtr = std::unique_ptr<OH_NativeVSync, NativeVSyncDeleter>;

// Bridges OpenHarmony vsync signals to Flutter's embedder vsync callback.
//
// When an ArkUI XComponent and its UIContext are attached (API 18+), vsync is
// driven by ArkUI's PipelineContext::FlushVsync via a two-hook sequence:
//   1. OH_NativeXComponent_RegisterOnFrameCallback (DispatchDisplaySync) arms
//      ACE's RequestFrame() and captures the exact display period.
//   2. OH_ArkUI_PostFrameCallback (FlushFrameCallbackFromCAPI) delivers batons
//      strictly after ACE's FlushTouchEvents() in the exact same FlushVsync,
//      eliminating the double-vsync race between touch MOVE and OH_NativeVSync.
//
// When no view is attached (or OH_ArkUI_PostFrameCallback is unavailable), this
// falls back to OH_NativeVSync.
//
// Request() may be called from any thread by the Flutter engine. Ready batons
// are always delivered via |on_vsync| on the platform thread driven by
// |task_runner|. SetAceTarget(), touch dispatch hooks, FlushPendingNow(), and
// Shutdown() must be called on the platform thread.
class OhosVsync {
 public:
  using DeliveryCallback = MoveOnlyFunction<void(intptr_t baton,
                                                 uint64_t frame_start_nanos,
                                                 uint64_t frame_target_nanos)>;

  OhosVsync(OhosPlatformTaskRunner* task_runner, DeliveryCallback on_vsync);
  ~OhosVsync();

  OhosVsync(const OhosVsync&) = delete;
  OhosVsync& operator=(const OhosVsync&) = delete;

  bool IsValid() const;

  // Attaches (or clears, when either argument is null) the ArkUI XComponent
  // and UIContext used to synchronize vsync with ACE's FlushVsync. Must be
  // called on the platform thread.
  void SetAceTarget(OH_NativeXComponent* xcomponent,
                    ArkUI_ContextHandle ui_context);

  // Marks a synchronous touch MOVE dispatch occurring inside ACE's
  // FlushTouchEvents(). While active, Request() registers only
  // OH_ArkUI_PostFrameCallback (avoiding a redundant XComponent OnFrame wakeup)
  // so the baton is delivered later in the same FlushVsync.
  void BeginTouchMoveDispatch();
  void EndTouchMoveDispatch();

  // Marks a synchronous touch DOWN dispatch arriving outside FlushVsync. If
  // Dart schedules a frame while the engine is idle, EndTouchDownDispatch()
  // immediately short-circuits and delivers the baton without waiting for the
  // next vsync tick.
  void BeginTouchDownDispatch();
  void EndTouchDownDispatch();

  // Schedules |baton| to be returned on the next platform vsync.
  void Request(intptr_t baton);

  // Synchronously delivers any pending/ready vsync batons on the platform
  // thread without waiting for the next vsync signal (used for synchronous
  // resize frames). Returns true if at least one baton was delivered.
  bool FlushPendingNow();

  // Unregisters ArkUI callbacks, destroys the underlying OH_NativeVSync, and
  // synchronously returns any pending batons on the platform thread before
  // engine shutdown.
  void Shutdown();

 private:
  using PostFrameCallbackFn =
      int32_t (*)(ArkUI_ContextHandle ui_context,
                  void* user_data,
                  void (*callback)(uint64_t nano_timestamp,
                                   uint32_t frame_count,
                                   void* user_data));

  struct ReadyBaton {
    intptr_t baton;
    uint64_t frame_start_nanos;
    uint64_t frame_target_nanos;
  };

  struct State;

  struct AceFrameCallbackData {
    std::weak_ptr<State> state;
    uint64_t generation = 0;
  };

  struct State : std::enable_shared_from_this<State> {
    std::mutex mutex;
    NativeVSyncPtr native_vsync;
    OhosPlatformTaskRunner* task_runner = nullptr;
    DeliveryCallback on_vsync;

    PostFrameCallbackFn post_frame_cb = nullptr;
    OH_NativeXComponent* ace_xcomponent = nullptr;
    ArkUI_ContextHandle ace_ui_context = nullptr;
    uint64_t ace_generation = 0;
    bool ace_frame_cb_registered = false;
    bool ace_post_frame_armed = false;
    bool ace_period_known = false;
    uint64_t last_ace_frame_start_nanos = 0;
    uint64_t last_ace_frame_target_nanos = 0;

    bool stopped = false;
    bool request_in_flight = false;
    int move_dispatch_depth = 0;
    int down_dispatch_depth = 0;
    uint64_t period_nanos = 16'666'667;  // 60 Hz fallback
    uint64_t last_delivery_nanos = 0;
    std::vector<intptr_t> pending_batons;
    std::vector<ReadyBaton> ready_batons;

    bool HasAceTargetLocked() const {
      return ace_xcomponent != nullptr && ace_ui_context != nullptr &&
             post_frame_cb != nullptr;
    }
  };

  static std::unordered_map<OH_NativeXComponent*, std::weak_ptr<State>>&
  AceTargetMap();
  static void OnXComponentFrame(OH_NativeXComponent* component,
                                uint64_t timestamp,
                                uint64_t target_timestamp);
  static void OnAceFrameCallback(uint64_t nano_timestamp,
                                 uint32_t frame_count,
                                 void* user_data);
  static void OnNativeVsync(long long timestamp, void* data);

  static void ArmAceOnPlatformThread(const std::shared_ptr<State>& state,
                                     bool suppress_frame_cb_registration);
  static void RequestNativeVsync(const std::shared_ptr<State>& state);
  static void DeliverReadyOnPlatformThread(const std::shared_ptr<State>& state);

  std::shared_ptr<State> state_;
};

}  // namespace flutter

#endif  // FLUTTER_SHELL_PLATFORM_OHOS_NEXT_OHOS_VSYNC_H_
