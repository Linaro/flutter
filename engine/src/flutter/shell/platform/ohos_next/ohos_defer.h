// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef FLUTTER_SHELL_PLATFORM_OHOS_NEXT_OHOS_DEFER_H_
#define FLUTTER_SHELL_PLATFORM_OHOS_NEXT_OHOS_DEFER_H_

#include <utility>

namespace flutter {

// Zero-allocation RAII scope guard that invokes a callable on scope exit.
//
// Example:
//   Defer close_file([&] { OH_ResourceManager_CloseRawFile64(file); });
template <typename F>
class Defer {
 public:
  explicit Defer(F&& fn) : fn_(std::forward<F>(fn)) {}
  ~Defer() { fn_(); }

  Defer(const Defer&) = delete;
  Defer& operator=(const Defer&) = delete;

 private:
  F fn_;
};

template <typename F>
Defer(F) -> Defer<F>;

}  // namespace flutter

#endif  // FLUTTER_SHELL_PLATFORM_OHOS_NEXT_OHOS_DEFER_H_
