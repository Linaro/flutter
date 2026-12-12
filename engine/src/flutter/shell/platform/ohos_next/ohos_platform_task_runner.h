// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef FLUTTER_SHELL_PLATFORM_OHOS_NEXT_OHOS_PLATFORM_TASK_RUNNER_H_
#define FLUTTER_SHELL_PLATFORM_OHOS_NEXT_OHOS_PLATFORM_TASK_RUNNER_H_

#include <uv.h>

#include <cstdint>
#include <memory>
#include <mutex>
#include <queue>
#include <thread>
#include <vector>

#include "flutter/shell/platform/embedder/embedder.h"

namespace flutter {

// Runs the engine's platform tasks on the ArkUI main thread by scheduling them
// on its libuv loop (obtained from napi_get_uv_event_loop).
//
// Must be created, used, and destroyed on the thread running |loop|, except
// for PostTask(), which the engine may invoke from any thread.
class OhosPlatformTaskRunner {
 public:
  explicit OhosPlatformTaskRunner(uv_loop_t* loop);
  ~OhosPlatformTaskRunner();

  OhosPlatformTaskRunner(const OhosPlatformTaskRunner&) = delete;
  OhosPlatformTaskRunner& operator=(const OhosPlatformTaskRunner&) = delete;

  // Tasks posted before the engine handle is known are queued until this is
  // called.
  void SetEngine(FlutterEngine engine);

  const FlutterTaskRunnerDescription* GetDescription() const {
    return &description_;
  }

 private:
  struct PendingTask {
    uint64_t target_time_nanos;
    uint64_t order;
    FlutterTask task;
  };

  struct LaterFirst {
    bool operator()(const PendingTask& a, const PendingTask& b) const {
      if (a.target_time_nanos != b.target_time_nanos) {
        return a.target_time_nanos > b.target_time_nanos;
      }
      return a.order > b.order;
    }
  };

  static bool RunsTaskOnCurrentThread(void* user_data);
  static void PostTask(FlutterTask task,
                       uint64_t target_time_nanos,
                       void* user_data);
  static void OnAsync(uv_async_t* handle);
  static void OnTimer(uv_timer_t* handle);

  void ProcessTasks();

  const std::thread::id thread_id_;
  std::shared_ptr<bool> alive_ = std::make_shared<bool>(true);
  uv_async_t* async_ = nullptr;
  uv_timer_t* timer_ = nullptr;
  FlutterTaskRunnerDescription description_ = {};

  std::mutex mutex_;
  std::priority_queue<PendingTask, std::vector<PendingTask>, LaterFirst> tasks_;
  uint64_t next_order_ = 0;
  FlutterEngine engine_ = nullptr;
};

}  // namespace flutter

#endif  // FLUTTER_SHELL_PLATFORM_OHOS_NEXT_OHOS_PLATFORM_TASK_RUNNER_H_
