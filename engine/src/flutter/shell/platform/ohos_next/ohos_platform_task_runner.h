// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef FLUTTER_SHELL_PLATFORM_OHOS_NEXT_OHOS_PLATFORM_TASK_RUNNER_H_
#define FLUTTER_SHELL_PLATFORM_OHOS_NEXT_OHOS_PLATFORM_TASK_RUNNER_H_

#include <uv.h>

#include <chrono>
#include <condition_variable>
#include <cstdint>
#include <mutex>
#include <thread>
#include <variant>
#include <vector>

#include "flutter/shell/platform/embedder/embedder.h"
#include "flutter/shell/platform/ohos_next/ohos_function.h"

namespace flutter {

// Runs the engine's platform tasks on the ArkUI main thread by scheduling them
// on its libuv loop (obtained from napi_get_uv_event_loop).
//
// Must be created, used, and destroyed on the thread running |loop|, except
// for PostTask(), which the engine may invoke from any thread.
class OhosPlatformTaskRunner {
 public:
  using TaskExecutor = MoveOnlyFunction<void(const FlutterTask&)>;

  OhosPlatformTaskRunner(uv_loop_t* loop, TaskExecutor run_task);
  ~OhosPlatformTaskRunner();

  OhosPlatformTaskRunner(const OhosPlatformTaskRunner&) = delete;
  OhosPlatformTaskRunner& operator=(const OhosPlatformTaskRunner&) = delete;

  // Schedules |callback| to run on the thread running |loop|. Safe to call from
  // any thread while this task runner is alive.
  void PostCallback(MoveOnlyFunction<void() &&> callback);

  // Runs a single poll iteration, waiting up to |timeout| for a scheduled
  // FlutterTask or callback to become due, executing at most one due item, and
  // returning true if an item was executed. Does not re-enter |loop|. Must only
  // be called on the thread running |loop|.
  bool PollOnce(
      std::chrono::nanoseconds timeout = std::chrono::milliseconds(100));

  const FlutterTaskRunnerDescription* GetDescription() const {
    return &description_;
  }

 private:
  using TaskAction = std::variant<FlutterTask, MoveOnlyFunction<void() &&>>;

  struct PendingTask {
    uint64_t target_time_nanos;
    uint64_t order;
    TaskAction action;
  };

  // Min-heap of PendingTasks ordered by (target_time_nanos, insertion order).
  // Encapsulates the std::push_heap/std::pop_heap and monotonic order
  // invariants while supporting move-only tasks.
  class TaskHeap {
   public:
    bool Empty() const { return heap_.empty(); }
    uint64_t NextTargetTimeNanos() const;
    bool HasDue(uint64_t now_nanos) const;
    void Push(uint64_t target_time_nanos, TaskAction action);
    PendingTask Pop();

   private:
    struct LaterFirst {
      bool operator()(const PendingTask& a, const PendingTask& b) const {
        if (a.target_time_nanos != b.target_time_nanos) {
          return a.target_time_nanos > b.target_time_nanos;
        }
        return a.order > b.order;
      }
    };

    std::vector<PendingTask> heap_;
    uint64_t next_order_ = 0;
  };

  static bool RunsTaskOnCurrentThread(void* user_data);
  static void PostTask(FlutterTask task,
                       uint64_t target_time_nanos,
                       void* user_data);
  static void OnAsync(uv_async_t* handle);
  static void OnTimer(uv_timer_t* handle);

  void ProcessTasks();
  void RunTask(PendingTask item);
  void UpdateTimer();

  const std::thread::id thread_id_;
  TaskExecutor run_task_;
  int run_depth_ = 0;
  uv_async_t* async_ = nullptr;
  uv_timer_t* timer_ = nullptr;
  FlutterTaskRunnerDescription description_ = {};

  std::mutex mutex_;
  std::condition_variable cond_;
  TaskHeap tasks_;
};

}  // namespace flutter

#endif  // FLUTTER_SHELL_PLATFORM_OHOS_NEXT_OHOS_PLATFORM_TASK_RUNNER_H_
