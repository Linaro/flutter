// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "flutter/shell/platform/ohos_next/ohos_platform_task_runner.h"

#include <optional>

#include "flutter/shell/platform/ohos_next/ohos_logging.h"

namespace flutter {

namespace {

constexpr uint64_t kNanosPerMilli = 1000000;

template <typename T>
void CloseAndDelete(T* handle) {
  handle->data = nullptr;
  uv_close(reinterpret_cast<uv_handle_t*>(handle),
           [](uv_handle_t* closed) { delete reinterpret_cast<T*>(closed); });
}

}  // namespace

OhosPlatformTaskRunner::OhosPlatformTaskRunner(uv_loop_t* loop)
    : thread_id_(std::this_thread::get_id()) {
  async_ = new uv_async_t();
  async_->data = this;
  uv_async_init(loop, async_, &OhosPlatformTaskRunner::OnAsync);

  timer_ = new uv_timer_t();
  timer_->data = this;
  uv_timer_init(loop, timer_);

  description_.struct_size = sizeof(FlutterTaskRunnerDescription);
  description_.user_data = this;
  description_.runs_task_on_current_thread_callback =
      &OhosPlatformTaskRunner::RunsTaskOnCurrentThread;
  description_.post_task_callback = &OhosPlatformTaskRunner::PostTask;
  description_.identifier = reinterpret_cast<size_t>(loop);
}

OhosPlatformTaskRunner::~OhosPlatformTaskRunner() {
  *alive_ = false;
  uv_timer_stop(timer_);
  CloseAndDelete(timer_);
  CloseAndDelete(async_);
}

void OhosPlatformTaskRunner::SetEngine(FlutterEngine engine) {
  {
    std::scoped_lock lock(mutex_);
    engine_ = engine;
  }
  uv_async_send(async_);
}

bool OhosPlatformTaskRunner::RunsTaskOnCurrentThread(void* user_data) {
  auto* self = static_cast<OhosPlatformTaskRunner*>(user_data);
  return std::this_thread::get_id() == self->thread_id_;
}

void OhosPlatformTaskRunner::PostTask(FlutterTask task,
                                      uint64_t target_time_nanos,
                                      void* user_data) {
  auto* self = static_cast<OhosPlatformTaskRunner*>(user_data);
  {
    std::scoped_lock lock(self->mutex_);
    self->tasks_.push({target_time_nanos, self->next_order_++, task});
  }
  uv_async_send(self->async_);
}

void OhosPlatformTaskRunner::OnAsync(uv_async_t* handle) {
  if (auto* self = static_cast<OhosPlatformTaskRunner*>(handle->data)) {
    self->ProcessTasks();
  }
}

void OhosPlatformTaskRunner::OnTimer(uv_timer_t* handle) {
  if (auto* self = static_cast<OhosPlatformTaskRunner*>(handle->data)) {
    self->ProcessTasks();
  }
}

void OhosPlatformTaskRunner::ProcessTasks() {
  const std::shared_ptr<bool> alive = alive_;
  std::vector<FlutterTask> expired;
  FlutterEngine engine = nullptr;
  {
    std::scoped_lock lock(mutex_);
    engine = engine_;
    if (engine == nullptr) {
      return;
    }
    const uint64_t now = FlutterEngineGetCurrentTime();
    while (!tasks_.empty() && tasks_.top().target_time_nanos <= now) {
      expired.push_back(tasks_.top().task);
      tasks_.pop();
    }
  }

  for (const FlutterTask& task : expired) {
    if (!*alive) {
      return;
    }
    if (FlutterEngineRunTask(engine, &task) != kSuccess) {
      OHOS_LOG_ERROR("FlutterEngineRunTask failed");
    }
  }

  if (!*alive) {
    return;
  }

  std::optional<uint64_t> next_target;
  {
    std::scoped_lock lock(mutex_);
    if (!tasks_.empty()) {
      next_target = tasks_.top().target_time_nanos;
    }
  }

  uv_timer_stop(timer_);
  if (next_target.has_value()) {
    const uint64_t now = FlutterEngineGetCurrentTime();
    const uint64_t delay_ms =
        *next_target > now
            ? (*next_target - now + kNanosPerMilli - 1) / kNanosPerMilli
            : 0;
    uv_timer_start(timer_, &OhosPlatformTaskRunner::OnTimer, delay_ms, 0);
  }
}

}  // namespace flutter
