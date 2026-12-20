// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef FLUTTER_SHELL_PLATFORM_OHOS_NEXT_OHOS_NAPI_UTIL_H_
#define FLUTTER_SHELL_PLATFORM_OHOS_NEXT_OHOS_NAPI_UTIL_H_

#include <arkui/native_node_napi.h>
#include <napi/native_api.h>
#include <rawfile/raw_file_manager.h>

#include <array>
#include <cstdint>
#include <cstdlib>
#include <memory>
#include <optional>
#include <string>
#include <tuple>
#include <type_traits>
#include <utility>
#include <vector>

#include "flutter/shell/platform/ohos_next/ohos_logging.h"

namespace flutter {

namespace detail {

struct NapiCallContext {
  const char* method = nullptr;
  int arg_index = -1;
};

inline NapiCallContext& CurrentNapiContext() {
  static thread_local NapiCallContext ctx;
  return ctx;
}

struct ScopedNapiCall {
  NapiCallContext previous;
  explicit ScopedNapiCall(const char* method) : previous(CurrentNapiContext()) {
    CurrentNapiContext() = {method, -1};
  }
  ~ScopedNapiCall() { CurrentNapiContext() = previous; }
};

}  // namespace detail

[[noreturn]] inline void NapiFatal(const char* file,
                                   int line,
                                   const char* message) {
  const detail::NapiCallContext& ctx = detail::CurrentNapiContext();
  if (ctx.method != nullptr && ctx.arg_index >= 0) {
    OHOS_LOG_ERROR(
        "Fatal N-API error in %{public}s (arg %{public}d) at "
        "%{public}s:%{public}d: %{public}s",
        ctx.method, ctx.arg_index, file, line, message);
  } else if (ctx.method != nullptr) {
    OHOS_LOG_ERROR(
        "Fatal N-API error in %{public}s at %{public}s:%{public}d: %{public}s",
        ctx.method, file, line, message);
  } else {
    OHOS_LOG_ERROR("Fatal N-API error at %{public}s:%{public}d: %{public}s",
                   file, line, message);
  }
  std::abort();
}

#define NAPI_CHECK(cond, msg)                          \
  do {                                                 \
    if (!(cond)) {                                     \
      ::flutter::NapiFatal(__FILE__, __LINE__, (msg)); \
    }                                                  \
  } while (0)

#define NAPI_OK(expr) NAPI_CHECK((expr) == napi_ok, #expr)

// Specialize NapiTraits<T> to add custom N-API conversions.
template <typename T>
struct NapiTraits;

template <>
struct NapiTraits<bool> {
  static bool From(napi_env env, napi_value value) {
    bool out = false;
    NAPI_OK(napi_get_value_bool(env, value, &out));
    return out;
  }
  static napi_value To(napi_env env, bool value) {
    napi_value out = nullptr;
    NAPI_OK(napi_get_boolean(env, value, &out));
    return out;
  }
};

template <>
struct NapiTraits<int64_t> {
  static int64_t From(napi_env env, napi_value value) {
    int64_t out = 0;
    NAPI_OK(napi_get_value_int64(env, value, &out));
    return out;
  }
  static napi_value To(napi_env env, int64_t value) {
    napi_value out = nullptr;
    NAPI_OK(napi_create_int64(env, value, &out));
    return out;
  }
};

template <>
struct NapiTraits<double> {
  static double From(napi_env env, napi_value value) {
    double out = 0.0;
    NAPI_OK(napi_get_value_double(env, value, &out));
    return out;
  }
  static napi_value To(napi_env env, double value) {
    napi_value out = nullptr;
    NAPI_OK(napi_create_double(env, value, &out));
    return out;
  }
};

template <>
struct NapiTraits<std::string> {
  static std::string From(napi_env env, napi_value value) {
    size_t length = 0;
    NAPI_OK(napi_get_value_string_utf8(env, value, nullptr, 0, &length));
    std::string out(length, '\0');
    NAPI_OK(napi_get_value_string_utf8(env, value, out.data(), length + 1,
                                       &length));
    return out;
  }
  static napi_value To(napi_env env, const std::string& value) {
    napi_value out = nullptr;
    NAPI_OK(napi_create_string_utf8(env, value.data(), value.size(), &out));
    return out;
  }
};

template <typename T>
struct NapiTraits<std::vector<T>> {
  static std::vector<T> From(napi_env env, napi_value value) {
    bool is_array = false;
    NAPI_OK(napi_is_array(env, value, &is_array));
    NAPI_CHECK(is_array, "Expected array N-API value");
    uint32_t length = 0;
    NAPI_OK(napi_get_array_length(env, value, &length));
    std::vector<T> items;
    items.reserve(length);
    for (uint32_t i = 0; i < length; ++i) {
      napi_value elem = nullptr;
      NAPI_OK(napi_get_element(env, value, i, &elem));
      items.push_back(NapiTraits<T>::From(env, elem));
    }
    return items;
  }
};

template <typename T>
struct NapiTraits<std::optional<T>> {
  static std::optional<T> From(napi_env env, napi_value value) {
    napi_valuetype type = napi_undefined;
    NAPI_OK(napi_typeof(env, value, &type));
    if (type == napi_undefined || type == napi_null) {
      return std::nullopt;
    }
    return NapiTraits<T>::From(env, value);
  }
};

template <>
struct NapiTraits<ArkUI_NodeContentHandle> {
  static ArkUI_NodeContentHandle From(napi_env env, napi_value value) {
    ArkUI_NodeContentHandle content = nullptr;
    int32_t ret = OH_ArkUI_GetNodeContentFromNapiValue(env, value, &content);
    NAPI_CHECK(ret == ARKUI_ERROR_CODE_NO_ERROR && content != nullptr,
               "Expected valid NodeContent N-API value");
    return content;
  }
};

template <>
struct NapiTraits<std::shared_ptr<NativeResourceManager>> {
  static std::shared_ptr<NativeResourceManager> From(napi_env env,
                                                     napi_value value) {
    NativeResourceManager* raw_mgr =
        OH_ResourceManager_InitNativeResourceManager(env, value);
    NAPI_CHECK(raw_mgr != nullptr,
               "Expected valid ResourceManager N-API value");
    return std::shared_ptr<NativeResourceManager>(
        raw_mgr, &OH_ResourceManager_ReleaseNativeResourceManager);
  }
};

template <typename T>
std::decay_t<T> FromNapi(napi_env env, napi_value value) {
  return NapiTraits<std::decay_t<T>>::From(env, value);
}

template <typename T>
napi_value ToNapi(napi_env env, const T& value) {
  return NapiTraits<std::decay_t<T>>::To(env, value);
}

namespace detail {

template <typename T>
struct IsOptional : std::false_type {};

template <typename T>
struct IsOptional<std::optional<T>> : std::true_type {};

template <typename T>
std::decay_t<T> ExtractArg(napi_env env,
                           const napi_value* argv,
                           size_t argc,
                           size_t index) {
  CurrentNapiContext().arg_index = static_cast<int>(index);
  if (index < argc) {
    return FromNapi<T>(env, argv[index]);
  }
  if constexpr (IsOptional<std::decay_t<T>>::value) {
    return std::nullopt;
  } else {
    NapiFatal(__FILE__, __LINE__, "Missing required N-API argument");
  }
}

template <typename FnType>
struct NapiInvoker;

template <typename Ret, typename... Args>
struct NapiInvoker<Ret (*)(Args...)> {
  template <auto Fn, size_t... I>
  static napi_value InvokeWithIndices(napi_env env,
                                      napi_callback_info info,
                                      std::index_sequence<I...>) {
    constexpr size_t kArgCount = sizeof...(Args);
    std::array<napi_value, kArgCount> argv = {};
    size_t argc = kArgCount;
    void* data = nullptr;
    NAPI_OK(napi_get_cb_info(env, info, &argc,
                             kArgCount > 0 ? argv.data() : nullptr, nullptr,
                             &data));
    ScopedNapiCall call(static_cast<const char*>(data));
    NAPI_CHECK(argc <= kArgCount, "Too many N-API arguments");

    std::tuple<std::decay_t<Args>...> args{
        ExtractArg<Args>(env, argv.data(), argc, I)...};
    CurrentNapiContext().arg_index = -1;

    if constexpr (std::is_void_v<Ret>) {
      std::apply(Fn, std::move(args));
      napi_value undef = nullptr;
      NAPI_OK(napi_get_undefined(env, &undef));
      return undef;
    } else {
      return ToNapi(env, std::apply(Fn, std::move(args)));
    }
  }

  template <auto Fn>
  static napi_value Invoke(napi_env env, napi_callback_info info) {
    return InvokeWithIndices<Fn>(env, info, std::index_sequence_for<Args...>{});
  }
};

}  // namespace detail

template <auto Fn>
napi_property_descriptor NapiMethod(const char* name) {
  return napi_property_descriptor{
      /*utf8name=*/name,
      /*name=*/nullptr,
      /*method=*/&detail::NapiInvoker<decltype(Fn)>::template Invoke<Fn>,
      /*getter=*/nullptr,
      /*setter=*/nullptr,
      /*value=*/nullptr,
      /*attributes=*/napi_default,
      /*data=*/const_cast<char*>(name),
  };
}

}  // namespace flutter

#endif  // FLUTTER_SHELL_PLATFORM_OHOS_NEXT_OHOS_NAPI_UTIL_H_
