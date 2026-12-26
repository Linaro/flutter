// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "flutter/shell/platform/ohos_next/ohos_vsync.h"

#include <dlfcn.h>

#include <algorithm>
#include <cstring>
#include <unordered_map>
#include <utility>

#include "flutter/shell/platform/embedder/embedder.h"
#include "flutter/shell/platform/ohos_next/ohos_logging.h"
#include "flutter/shell/platform/ohos_next/ohos_platform_task_runner.h"

namespace flutter {

namespace {

constexpr char kVsyncName[] = "flutter_ohos_vsync";
constexpr uint64_t kMaxTimestampDriftNanos = 1'000'000'000;  // 1 s
constexpr uint64_t kMinPeriodNanos = 1'000'000;              // 1 ms (1000 Hz)
constexpr uint64_t kMaxPeriodNanos = 100'000'000;            // 100 ms (10 Hz)

using PostFrameCallbackFn =
    int32_t (*)(ArkUI_ContextHandle ui_context,
                void* user_data,
                void (*callback)(uint64_t nano_timestamp,
                                 uint32_t frame_count,
                                 void* user_data));

PostFrameCallbackFn ResolvePostFrameCallback() {
  static PostFrameCallbackFn fn = []() -> PostFrameCallbackFn {
    if (void* sym = dlsym(RTLD_DEFAULT, "OH_ArkUI_PostFrameCallback")) {
      return reinterpret_cast<PostFrameCallbackFn>(sym);
    }
    // libflutter.so is loaded with RTLD_LOCAL by N-API, which can hide its
    // DT_NEEDED dependencies from RTLD_DEFAULT.
    if (void* lib = dlopen("libace_ndk.z.so", RTLD_LAZY | RTLD_LOCAL)) {
      if (void* sym = dlsym(lib, "OH_ArkUI_PostFrameCallback")) {
        return reinterpret_cast<PostFrameCallbackFn>(sym);
      }
    }
    return nullptr;
  }();
  return fn;
}

uint64_t ComputeFrameStartNanos(long long native_timestamp,
                                uint64_t now_nanos) {
  if (native_timestamp <= 0) {
    return now_nanos;
  }
  const uint64_t ts = static_cast<uint64_t>(native_timestamp);
  const uint64_t diff = ts > now_nanos ? (ts - now_nanos) : (now_nanos - ts);
  if (diff > kMaxTimestampDriftNanos) {
    return now_nanos;
  }
  // Clamp to now so a slightly future timestamp doesn't stall frame start.
  return std::min(ts, now_nanos);
}

bool IsPlausiblePeriodNanos(uint64_t period_nanos) {
  return period_nanos >= kMinPeriodNanos && period_nanos <= kMaxPeriodNanos;
}

}  // namespace

// static
std::unordered_map<OH_NativeXComponent*, std::weak_ptr<OhosVsync::State>>&
OhosVsync::AceTargetMap() {
  static auto* map =
      new std::unordered_map<OH_NativeXComponent*, std::weak_ptr<State>>();
  return *map;
}

OhosVsync::OhosVsync(OhosPlatformTaskRunner* task_runner,
                     DeliveryCallback on_vsync)
    : state_(std::make_shared<State>()) {
  state_->task_runner = task_runner;
  state_->on_vsync = std::move(on_vsync);
  state_->post_frame_cb = ResolvePostFrameCallback();
  state_->native_vsync.reset(
      OH_NativeVSync_Create(kVsyncName, std::strlen(kVsyncName)));
  if (state_->native_vsync == nullptr) {
    OHOS_LOG_ERROR("OH_NativeVSync_Create failed");
  }
  if (state_->post_frame_cb == nullptr) {
    OHOS_LOG_INFO(
        "OH_ArkUI_PostFrameCallback unavailable; using OH_NativeVSync");
  }
}

OhosVsync::~OhosVsync() {
  Shutdown();
}

bool OhosVsync::IsValid() const {
  std::lock_guard<std::mutex> lock(state_->mutex);
  return !state_->stopped &&
         (state_->native_vsync != nullptr || state_->HasAceTargetLocked());
}

void OhosVsync::SetAceTarget(OH_NativeXComponent* xcomponent,
                             ArkUI_ContextHandle ui_context) {
  OH_NativeXComponent* old_xcomponent = nullptr;
  bool was_registered = false;
  bool has_pending = false;
  bool use_ace = false;

  {
    std::lock_guard<std::mutex> lock(state_->mutex);
    if (state_->stopped) {
      return;
    }
    if (state_->post_frame_cb == nullptr || xcomponent == nullptr ||
        ui_context == nullptr) {
      xcomponent = nullptr;
      ui_context = nullptr;
    }
    if (state_->ace_xcomponent == xcomponent &&
        state_->ace_ui_context == ui_context) {
      return;
    }

    old_xcomponent = state_->ace_xcomponent;
    was_registered = state_->ace_frame_cb_registered;

    state_->ace_xcomponent = xcomponent;
    state_->ace_ui_context = ui_context;
    ++state_->ace_generation;
    state_->ace_frame_cb_registered = false;
    state_->ace_post_frame_armed = false;
    state_->last_ace_frame_start_nanos = 0;
    state_->last_ace_frame_target_nanos = 0;

    has_pending = !state_->pending_batons.empty();
    use_ace = state_->HasAceTargetLocked();
  }

  if (old_xcomponent != nullptr) {
    if (was_registered) {
      OH_NativeXComponent_UnregisterOnFrameCallback(old_xcomponent);
    }
    AceTargetMap().erase(old_xcomponent);
  }

  if (use_ace) {
    AceTargetMap()[xcomponent] = state_;
    if (has_pending) {
      ArmAceOnPlatformThread(state_, /*suppress_frame_cb_registration=*/false);
    }
  } else if (has_pending) {
    RequestNativeVsync(state_);
  }
}

void OhosVsync::BeginTouchMoveDispatch() {
  std::lock_guard<std::mutex> lock(state_->mutex);
  ++state_->move_dispatch_depth;
}

void OhosVsync::EndTouchMoveDispatch() {
  std::lock_guard<std::mutex> lock(state_->mutex);
  if (state_->move_dispatch_depth > 0) {
    --state_->move_dispatch_depth;
  }
}

void OhosVsync::BeginTouchDownDispatch() {
  std::lock_guard<std::mutex> lock(state_->mutex);
  ++state_->down_dispatch_depth;
}

void OhosVsync::EndTouchDownDispatch() {
  bool should_short_circuit = false;
  bool should_arm_ace = false;
  bool should_arm_native = false;
  std::vector<ReadyBaton> to_deliver;

  {
    std::lock_guard<std::mutex> lock(state_->mutex);
    if (state_->down_dispatch_depth > 0) {
      --state_->down_dispatch_depth;
    }
    if (state_->stopped || state_->down_dispatch_depth > 0 ||
        state_->pending_batons.empty()) {
      return;
    }

    const uint64_t now = FlutterEngineGetCurrentTime();
    const bool is_idle =
        state_->last_delivery_nanos == 0 ||
        now >= state_->last_delivery_nanos + state_->period_nanos;
    if (is_idle) {
      should_short_circuit = true;
      to_deliver = std::move(state_->ready_batons);
      state_->ready_batons.clear();
      const uint64_t target = now + state_->period_nanos;
      for (intptr_t baton : state_->pending_batons) {
        to_deliver.push_back({baton, now, target});
      }
      state_->pending_batons.clear();
      state_->last_delivery_nanos = now;
    } else if (state_->HasAceTargetLocked()) {
      should_arm_ace = true;
    } else {
      should_arm_native = true;
    }
  }

  if (should_short_circuit) {
    for (const ReadyBaton& item : to_deliver) {
      if (state_->on_vsync) {
        state_->on_vsync(item.baton, item.frame_start_nanos,
                         item.frame_target_nanos);
      }
    }
  } else if (should_arm_ace) {
    ArmAceOnPlatformThread(state_, /*suppress_frame_cb_registration=*/false);
  } else if (should_arm_native) {
    RequestNativeVsync(state_);
  }
}

void OhosVsync::Request(intptr_t baton) {
  OhosPlatformTaskRunner* task_runner = nullptr;
  bool should_post_delivery = false;
  bool should_arm_ace_now = false;
  bool suppress_frame_cb = false;
  bool should_post_arm_ace = false;
  bool should_arm_native = false;

  {
    std::lock_guard<std::mutex> lock(state_->mutex);
    task_runner = state_->task_runner;
    const bool on_platform_thread =
        task_runner != nullptr && task_runner->IsCurrentThread();

    if (state_->stopped) {
      const uint64_t now = FlutterEngineGetCurrentTime();
      state_->ready_batons.push_back({baton, now, now + state_->period_nanos});
      should_post_delivery = task_runner != nullptr;
    } else if (on_platform_thread && state_->down_dispatch_depth > 0) {
      // Defer arming until EndTouchDownDispatch() decides whether to
      // short-circuit immediately (idle) or wait for the next vsync.
      state_->pending_batons.push_back(baton);
    } else if (state_->HasAceTargetLocked()) {
      state_->pending_batons.push_back(baton);
      if (on_platform_thread) {
        should_arm_ace_now = true;
        // During ACE's FlushTouchEvents() for MOVE, FlushFrameCallbackFromCAPI
        // will run later in this same FlushVsync, so we only need
        // OH_ArkUI_PostFrameCallback once the display period is known.
        suppress_frame_cb =
            state_->move_dispatch_depth > 0 && state_->ace_period_known;
      } else {
        should_post_arm_ace = task_runner != nullptr;
      }
    } else if (state_->native_vsync == nullptr) {
      const uint64_t now = FlutterEngineGetCurrentTime();
      state_->ready_batons.push_back({baton, now, now + state_->period_nanos});
      should_post_delivery = task_runner != nullptr;
    } else {
      state_->pending_batons.push_back(baton);
      should_arm_native = true;
    }
  }

  if (should_arm_ace_now) {
    ArmAceOnPlatformThread(state_, suppress_frame_cb);
  } else if (should_post_arm_ace) {
    std::weak_ptr<State> weak_state = state_;
    task_runner->PostCallback([weak_state]() {
      if (auto state = weak_state.lock()) {
        ArmAceOnPlatformThread(state, /*suppress_frame_cb_registration=*/false);
      }
    });
  } else if (should_arm_native) {
    RequestNativeVsync(state_);
  } else if (should_post_delivery) {
    std::weak_ptr<State> weak_state = state_;
    task_runner->PostCallback([weak_state]() {
      if (auto state = weak_state.lock()) {
        DeliverReadyOnPlatformThread(state);
      }
    });
  }
}

bool OhosVsync::FlushPendingNow() {
  std::vector<ReadyBaton> to_deliver;
  {
    std::lock_guard<std::mutex> lock(state_->mutex);
    if (state_->stopped) {
      return false;
    }
    to_deliver = std::move(state_->ready_batons);
    state_->ready_batons.clear();
    if (!state_->pending_batons.empty()) {
      const uint64_t now = FlutterEngineGetCurrentTime();
      const uint64_t target = now + state_->period_nanos;
      for (intptr_t baton : state_->pending_batons) {
        to_deliver.push_back({baton, now, target});
      }
      state_->pending_batons.clear();
    }
    if (!to_deliver.empty()) {
      state_->last_delivery_nanos = FlutterEngineGetCurrentTime();
    }
  }
  for (const ReadyBaton& item : to_deliver) {
    if (state_->on_vsync) {
      state_->on_vsync(item.baton, item.frame_start_nanos,
                       item.frame_target_nanos);
    }
  }
  return !to_deliver.empty();
}

void OhosVsync::Shutdown() {
  NativeVSyncPtr native_vsync;
  OH_NativeXComponent* old_xcomponent = nullptr;
  bool was_registered = false;
  std::vector<ReadyBaton> to_deliver;

  {
    std::lock_guard<std::mutex> lock(state_->mutex);
    if (state_->stopped) {
      return;
    }
    state_->stopped = true;
    state_->request_in_flight = false;
    state_->task_runner = nullptr;

    old_xcomponent = state_->ace_xcomponent;
    was_registered = state_->ace_frame_cb_registered;
    state_->ace_xcomponent = nullptr;
    state_->ace_ui_context = nullptr;
    ++state_->ace_generation;
    state_->ace_frame_cb_registered = false;
    state_->ace_post_frame_armed = false;

    native_vsync = std::move(state_->native_vsync);

    to_deliver = std::move(state_->ready_batons);
    state_->ready_batons.clear();
    if (!state_->pending_batons.empty()) {
      const uint64_t now = FlutterEngineGetCurrentTime();
      const uint64_t target = now + state_->period_nanos;
      for (intptr_t baton : state_->pending_batons) {
        to_deliver.push_back({baton, now, target});
      }
      state_->pending_batons.clear();
    }
  }

  if (old_xcomponent != nullptr) {
    if (was_registered) {
      OH_NativeXComponent_UnregisterOnFrameCallback(old_xcomponent);
    }
    AceTargetMap().erase(old_xcomponent);
  }

  // Destroy OH_NativeVSync outside the lock to avoid lock-order inversion with
  // the vsync receiver thread.
  native_vsync.reset();

  for (const ReadyBaton& item : to_deliver) {
    if (state_->on_vsync) {
      state_->on_vsync(item.baton, item.frame_start_nanos,
                       item.frame_target_nanos);
    }
  }
  state_->on_vsync = nullptr;
}

// static
void OhosVsync::ArmAceOnPlatformThread(const std::shared_ptr<State>& state,
                                       bool suppress_frame_cb_registration) {
  OH_NativeXComponent* xcomponent = nullptr;
  ArkUI_ContextHandle ui_context = nullptr;
  PostFrameCallbackFn post_frame_cb = nullptr;
  bool need_post_frame = false;
  bool need_register_frame_cb = false;
  uint64_t generation = 0;

  {
    std::lock_guard<std::mutex> lock(state->mutex);
    if (state->stopped || state->pending_batons.empty() ||
        !state->HasAceTargetLocked()) {
      return;
    }
    xcomponent = state->ace_xcomponent;
    ui_context = state->ace_ui_context;
    post_frame_cb = state->post_frame_cb;
    generation = state->ace_generation;
    if (!state->ace_post_frame_armed) {
      state->ace_post_frame_armed = true;
      need_post_frame = true;
    }
    if (!suppress_frame_cb_registration && !state->ace_frame_cb_registered) {
      state->ace_frame_cb_registered = true;
      need_register_frame_cb = true;
    }
  }

  if (need_post_frame) {
    auto* cb_data =
        new AceFrameCallbackData{state->weak_from_this(), generation};
    int32_t ret =
        post_frame_cb(ui_context, cb_data, &OhosVsync::OnAceFrameCallback);
    if (ret != 0) {
      delete cb_data;
      OHOS_LOG_ERROR("OH_ArkUI_PostFrameCallback failed: %{public}d", ret);
      {
        std::lock_guard<std::mutex> lock(state->mutex);
        if (state->ace_generation == generation) {
          state->ace_post_frame_armed = false;
          if (need_register_frame_cb) {
            state->ace_frame_cb_registered = false;
          }
        }
      }
      RequestNativeVsync(state);
      return;
    }
  }

  if (need_register_frame_cb) {
    int32_t ret = OH_NativeXComponent_RegisterOnFrameCallback(
        xcomponent, &OhosVsync::OnXComponentFrame);
    if (ret != OH_NATIVEXCOMPONENT_RESULT_SUCCESS) {
      OHOS_LOG_ERROR(
          "OH_NativeXComponent_RegisterOnFrameCallback failed: %{public}d",
          ret);
      {
        std::lock_guard<std::mutex> lock(state->mutex);
        if (state->ace_generation == generation) {
          state->ace_frame_cb_registered = false;
        }
      }
      RequestNativeVsync(state);
    }
  }
}

// static
void OhosVsync::RequestNativeVsync(const std::shared_ptr<State>& state) {
  OhosPlatformTaskRunner* task_runner = nullptr;
  bool should_post_delivery = false;

  {
    std::lock_guard<std::mutex> lock(state->mutex);
    if (state->stopped || state->pending_batons.empty()) {
      return;
    }
    if (state->native_vsync == nullptr) {
      const uint64_t now = FlutterEngineGetCurrentTime();
      const uint64_t target = now + state->period_nanos;
      for (intptr_t pending : state->pending_batons) {
        state->ready_batons.push_back({pending, now, target});
      }
      state->pending_batons.clear();
      task_runner = state->task_runner;
      should_post_delivery = task_runner != nullptr;
    } else if (!state->request_in_flight) {
      state->request_in_flight = true;
      int ret = OH_NativeVSync_RequestFrame(
          state->native_vsync.get(), &OhosVsync::OnNativeVsync, state.get());
      if (ret != 0) {
        OHOS_LOG_ERROR("OH_NativeVSync_RequestFrame failed: %{public}d", ret);
        state->request_in_flight = false;
        const uint64_t now = FlutterEngineGetCurrentTime();
        const uint64_t target = now + state->period_nanos;
        for (intptr_t pending : state->pending_batons) {
          state->ready_batons.push_back({pending, now, target});
        }
        state->pending_batons.clear();
        task_runner = state->task_runner;
        should_post_delivery = task_runner != nullptr;
      }
    }
  }

  if (should_post_delivery) {
    std::weak_ptr<State> weak_state = state;
    task_runner->PostCallback([weak_state]() {
      if (auto locked = weak_state.lock()) {
        DeliverReadyOnPlatformThread(locked);
      }
    });
  }
}

// static
void OhosVsync::OnXComponentFrame(OH_NativeXComponent* component,
                                  uint64_t timestamp,
                                  uint64_t target_timestamp) {
  auto it = AceTargetMap().find(component);
  if (it == AceTargetMap().end()) {
    return;
  }
  auto state = it->second.lock();
  if (!state) {
    AceTargetMap().erase(it);
    return;
  }

  bool should_unregister = false;
  bool should_arm_post_frame = false;

  {
    std::lock_guard<std::mutex> lock(state->mutex);
    if (state->stopped || state->ace_xcomponent != component) {
      return;
    }
    if (target_timestamp > timestamp) {
      const uint64_t delta = target_timestamp - timestamp;
      if (IsPlausiblePeriodNanos(delta)) {
        state->period_nanos = delta;
        state->ace_period_known = true;
      }
    }
    state->last_ace_frame_start_nanos = timestamp;
    state->last_ace_frame_target_nanos = target_timestamp;

    if (state->pending_batons.empty()) {
      if (state->ace_frame_cb_registered) {
        state->ace_frame_cb_registered = false;
        should_unregister = true;
      }
    } else if (!state->ace_post_frame_armed) {
      should_arm_post_frame = true;
    }
  }

  if (should_unregister) {
    OH_NativeXComponent_UnregisterOnFrameCallback(component);
  } else if (should_arm_post_frame) {
    ArmAceOnPlatformThread(state, /*suppress_frame_cb_registration=*/true);
  }
}

// static
void OhosVsync::OnAceFrameCallback(uint64_t nano_timestamp,
                                   uint32_t /* frame_count */,
                                   void* user_data) {
  std::unique_ptr<AceFrameCallbackData> cb_data(
      static_cast<AceFrameCallbackData*>(user_data));
  if (!cb_data) {
    return;
  }
  auto state = cb_data->state.lock();
  if (!state) {
    return;
  }

  const uint64_t now = FlutterEngineGetCurrentTime();
  std::vector<ReadyBaton> to_deliver;

  {
    std::lock_guard<std::mutex> lock(state->mutex);
    if (state->stopped || cb_data->generation != state->ace_generation) {
      return;
    }
    state->ace_post_frame_armed = false;

    uint64_t period = state->period_nanos;
    if (state->last_ace_frame_start_nanos == nano_timestamp &&
        state->last_ace_frame_target_nanos > nano_timestamp) {
      const uint64_t delta =
          state->last_ace_frame_target_nanos - nano_timestamp;
      if (IsPlausiblePeriodNanos(delta)) {
        period = delta;
        state->period_nanos = delta;
        state->ace_period_known = true;
      }
    }

    const uint64_t frame_start =
        ComputeFrameStartNanos(static_cast<long long>(nano_timestamp), now);
    const uint64_t frame_target = frame_start + period;

    to_deliver = std::move(state->ready_batons);
    state->ready_batons.clear();
    for (intptr_t baton : state->pending_batons) {
      to_deliver.push_back({baton, frame_start, frame_target});
    }
    state->pending_batons.clear();
    if (!to_deliver.empty()) {
      state->last_delivery_nanos = now;
    }
  }

  for (const ReadyBaton& item : to_deliver) {
    if (state->on_vsync) {
      state->on_vsync(item.baton, item.frame_start_nanos,
                      item.frame_target_nanos);
    }
  }
}

// static
void OhosVsync::OnNativeVsync(long long timestamp, void* data) {
  auto* raw_state = static_cast<State*>(data);
  if (raw_state == nullptr) {
    return;
  }

  const uint64_t now = FlutterEngineGetCurrentTime();
  OhosPlatformTaskRunner* task_runner = nullptr;
  std::weak_ptr<State> weak_state;

  {
    std::lock_guard<std::mutex> lock(raw_state->mutex);
    if (raw_state->stopped || raw_state->native_vsync == nullptr) {
      return;
    }
    raw_state->request_in_flight = false;

    long long period = 0;
    if (OH_NativeVSync_GetPeriod(raw_state->native_vsync.get(), &period) == 0 &&
        period > 0 && IsPlausiblePeriodNanos(static_cast<uint64_t>(period))) {
      raw_state->period_nanos = static_cast<uint64_t>(period);
    }

    // If ACE vsync became active while a fallback OH_NativeVSync request was
    // in flight, leave pending batons for ACE's OnAceFrameCallback.
    if (raw_state->HasAceTargetLocked() && raw_state->ace_post_frame_armed) {
      return;
    }

    const uint64_t frame_start = ComputeFrameStartNanos(timestamp, now);
    const uint64_t frame_target = frame_start + raw_state->period_nanos;

    if (raw_state->pending_batons.empty()) {
      return;
    }
    for (intptr_t baton : raw_state->pending_batons) {
      raw_state->ready_batons.push_back({baton, frame_start, frame_target});
    }
    raw_state->pending_batons.clear();
    task_runner = raw_state->task_runner;
    weak_state = raw_state->weak_from_this();
  }

  if (task_runner != nullptr) {
    task_runner->PostCallback([weak_state]() {
      if (auto state = weak_state.lock()) {
        DeliverReadyOnPlatformThread(state);
      }
    });
  }
}

// static
void OhosVsync::DeliverReadyOnPlatformThread(
    const std::shared_ptr<State>& state) {
  std::vector<ReadyBaton> to_deliver;
  {
    std::lock_guard<std::mutex> lock(state->mutex);
    if (state->stopped) {
      return;
    }
    to_deliver = std::move(state->ready_batons);
    state->ready_batons.clear();
    if (!to_deliver.empty()) {
      state->last_delivery_nanos = FlutterEngineGetCurrentTime();
    }
  }
  for (const ReadyBaton& item : to_deliver) {
    if (state->on_vsync) {
      state->on_vsync(item.baton, item.frame_start_nanos,
                      item.frame_target_nanos);
    }
  }
}

}  // namespace flutter
