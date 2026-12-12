// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef FLUTTER_SHELL_PLATFORM_OHOS_NEXT_OHOS_LOGGING_H_
#define FLUTTER_SHELL_PLATFORM_OHOS_NEXT_OHOS_LOGGING_H_

#include <hilog/log.h>

#undef LOG_DOMAIN
#undef LOG_TAG
#define LOG_DOMAIN 0x0F1E
#define LOG_TAG "FlutterOhos"

#define OHOS_LOG_INFO(fmt, ...) OH_LOG_INFO(LOG_APP, fmt, ##__VA_ARGS__)
#define OHOS_LOG_WARN(fmt, ...) OH_LOG_WARN(LOG_APP, fmt, ##__VA_ARGS__)
#define OHOS_LOG_ERROR(fmt, ...) OH_LOG_ERROR(LOG_APP, fmt, ##__VA_ARGS__)

#endif  // FLUTTER_SHELL_PLATFORM_OHOS_NEXT_OHOS_LOGGING_H_
