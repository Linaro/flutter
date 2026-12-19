// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef FLUTTER_SHELL_PLATFORM_OHOS_NEXT_OHOS_FUNCTION_H_
#define FLUTTER_SHELL_PLATFORM_OHOS_NEXT_OHOS_FUNCTION_H_

#include "third_party/abseil-cpp/absl/functional/any_invocable.h"

namespace flutter {

// Move-only polymorphic callable wrapper (C++20 substitute for
// std::move_only_function). Prefer this over std::function throughout the
// embedder to prevent accidental copies of captured state.
template <typename Signature>
using MoveOnlyFunction = absl::AnyInvocable<Signature>;

}  // namespace flutter

#endif  // FLUTTER_SHELL_PLATFORM_OHOS_NEXT_OHOS_FUNCTION_H_
