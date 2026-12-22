// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "flutter/shell/platform/ohos_next/ohos_platform_task_runner.h"

#include <algorithm>
#include <cassert>
#include <chrono>
#include <optional>
#include <utility>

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

uint64_t OhosPlatformTaskRunner::TaskHeap::NextTargetTimeNanos() const {
  assert(!heap_.empty());
  return heap_.front().target_time_nanos;
}

bool OhosPlatformTaskRunner::TaskHeap::HasDue(uint64_t now_nanos) const {
  return !heap_.empty() && heap_.front().target_time_nanos <= now_nanos;
}

void OhosPlatformTaskRunner::TaskHeap::Push(uint64_t target_time_nanos,
                                            TaskAction action) {
  heap_.push_back({target_time_nanos, next_order_++, std::move(action)});
  std::push_heap(heap_.begin(), heap_.end(), LaterFirst{});
}

OhosPlatformTaskRunner::PendingTask OhosPlatformTaskRunner::TaskHeap::Pop() {
  assert(!heap_.empty());
  std::pop_heap(heap_.begin(), heap_.end(), LaterFirst{});
  PendingTask item = std::move(heap_.back());
  heap_.pop_back();
  return item;
}

OhosPlatformTaskRunner::OhosPlatformTaskRunner(uv_loop_t* loop,
                                               TaskExecutor run_task)
    : thread_id_(std::this_thread::get_id()), run_task_(std::move(run_task)) {
  assert(run_task_ && "OhosPlatformTaskRunner requires a task executor");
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
  assert(run_depth_ == 0 &&
         "OhosPlatformTaskRunner destroyed while running tasks");
  uv_timer_stop(timer_);
  CloseAndDelete(timer_);
  CloseAndDelete(async_);
}

void OhosPlatformTaskRunner::PostCallback(
    MoveOnlyFunction<void() &&> callback) {
  const uint64_t now = FlutterEngineGetCurrentTime();
  {
    std::scoped_lock lock(mutex_);
    tasks_.Push(now, std::move(callback));
  }
  cond_.notify_all();
  uv_async_send(async_);
}

bool OhosPlatformTaskRunner::PollOnce(std::chrono::nanoseconds timeout) {
  std::optional<PendingTask> due_task;
  {
    std::unique_lock lock(mutex_);
    const uint64_t now = FlutterEngineGetCurrentTime();
    if (!tasks_.HasDue(now) && timeout > std::chrono::nanoseconds::zero()) {
      std::chrono::nanoseconds wait_duration = timeout;
      if (!tasks_.Empty()) {
        const auto next_delay =
            std::chrono::nanoseconds(tasks_.NextTargetTimeNanos() - now);
        if (next_delay < wait_duration) {
          wait_duration = next_delay;
        }
      }
      cond_.wait_for(lock, wait_duration);
    }

    if (tasks_.HasDue(FlutterEngineGetCurrentTime())) {
      due_task = tasks_.Pop();
    }
  }

  if (due_task) {
    RunTask(std::move(*due_task));
  }
  UpdateTimer();
  return due_task.has_value();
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
    self->tasks_.Push(target_time_nanos, task);
  }
  self->cond_.notify_all();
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
  std::vector<PendingTask> expired;
  {
    std::scoped_lock lock(mutex_);
    const uint64_t now = FlutterEngineGetCurrentTime();
    while (tasks_.HasDue(now)) {
      expired.push_back(tasks_.Pop());
    }
  }

  for (PendingTask& item : expired) {
    RunTask(std::move(item));
  }
  UpdateTimer();
}

void OhosPlatformTaskRunner::RunTask(PendingTask item) {
  ++run_depth_;
  if (auto* flutter_task = std::get_if<FlutterTask>(&item.action)) {
    run_task_(*flutter_task);
  } else if (auto* callback =
                 std::get_if<MoveOnlyFunction<void() &&>>(&item.action)) {
    std::move (*callback)();
  }
  --run_depth_;
}

void OhosPlatformTaskRunner::UpdateTimer() {
  std::optional<uint64_t> next_target;
  {
    std::scoped_lock lock(mutex_);
    if (!tasks_.Empty()) {
      next_target = tasks_.NextTargetTimeNanos();
    }
  }

  uv_timer_stop(timer_);
  if (next_target) {
    const uint64_t now = FlutterEngineGetCurrentTime();
    const uint64_t delay_ms =
        *next_target > now
            ? (*next_target - now + kNanosPerMilli - 1) / kNanosPerMilli
            : 0;
    uv_timer_start(timer_, &OhosPlatformTaskRunner::OnTimer, delay_ms, 0);
  }
}

}  // namespace flutter
