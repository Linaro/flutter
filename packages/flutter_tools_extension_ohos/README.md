# flutter_tools_extension_ohos

OpenHarmony (OHOS) support for the Flutter tool, without OHOS code in the tool
itself. It is a [tool extension](https://github.com/flutter/rfc/pull/40): an app
lists this package in its `dev_dependencies`, and the normal `flutter` commands
then work with OpenHarmony devices.

> [!WARNING]
> Experimental and a moving target. The embedder and Flutter's extension API
> both still change, there are no prebuilt engines yet, and this branch can be
> rebased at any time. Don't use it in production.

[Using the Flutter tool extension for OHOS](docs/using-the-extension.md) shows
everything from the source to a running app.

## What works

| Command | |
|---|---|
| `flutter devices`, `flutter doctor` | yes |
| `flutter create --platforms=ohos .` | yes, for apps |
| `flutter run` | debug, profile and release, with hot reload and hot restart |
| `flutter attach`, `logs`, `install`, `screenshot` | yes |
| `flutter build hap` | yes, with `--obfuscate` and `--split-debug-info` |
| `flutter test integration_test` | yes |

Not yet: plugins with native code, plugin templates, flavors, icon tree shaking,
and options of `flutter run` that the embedder must act on, such as `--route`
and `--start-paused` (you get a warning). Local packages of the `ohos/` project
must be inside that folder, because a build works on a copy of it.

## Settings

All settings are environment variables. Only `DEVECO` is needed on most
machines, because the extension finds `hdc`, `hvigor`, `ohpm`, Java and the SDK
in it. Flutter itself needs `FLUTTER_TOOL_EXTENSIONS=true`, because tool
extensions are off by default.

| Variable | |
|---|---|
| `DEVECO` | `Contents` folder of DevEco Studio, in a path without spaces |
| `HDC`, `HVIGORW`, `OHPM`, `JAVA_HOME`, `NODE_HOME`, `OHOS_SDK`, `OHOS_NDK` | one tool or folder, instead of the one in `DEVECO` |
| `OHOS_HOST_ENGINE` | name of the host engine, if it isn't `host_debug_unopt` |
| `OHOS_EXT_BUNDLE_NAME` | bundle name to use instead of the app's own |
| `OHOS_OWN_SIGNATURE` | `true` for devices that only install apps signed with your own certificate |

Apps are signed with the test keys of the SDK. With `OHOS_OWN_SIGNATURE=true`,
set `OHOS_SIGN_KEYSTORE`, `OHOS_SIGN_KEYSTORE_PASSWORD`, `OHOS_SIGN_KEY_ALIAS`,
`OHOS_SIGN_KEY_PASSWORD`, `OHOS_SIGN_CERT` and `OHOS_SIGN_PROVISION`.

## Changes in this branch

The branch is based on `ohos-work-tool`, which is on Flutter main of 28 December
2026. Next to this package it changes:

| Where | What | Without it |
|---|---|---|
| Engine | load the combined AOT snapshot, and pass the AOT library to the engine | Release apps don't start |
| Engine | build the VM service snapshot | A profile engine doesn't configure |
| Engine | save the VM service's address in the app's cache folder, not in release builds | `flutter attach` only finds an app until the device's log drops the address, often after a minute or two |
| Framework | map Dart's `ohos` to `TargetPlatform.android` | Debug apps fail at start |
| `flutter_tools` | remove the built-in OHOS support | OHOS support twice, in the tool and in the extension |
| `flutter_tools` | Google's draft for plugins, [flutter#197624](https://github.com/flutter/flutter/pull/197624) | No plugins with an extension |
| `flutter_tools` | stop the app on Ctrl+C | The app keeps running on the device |
| `flutter_tools` | attach through the extension, and keep the `--debug-url` port | `flutter attach` can't reach the app |
| `flutter_tools` | keep the platform name on hot reload and restart | A hot restart registers the wrong plugins |
| `flutter_tools` | `flutter create` with an extension | No `flutter create --platforms=ohos` |
| `flutter_tools` | extensions in the daemon | IDEs don't show the devices |

## The code

| File in `lib/src` | |
|---|---|
| `device_service.dart` | devices, install, start, stop, logs, screenshots |
| `vm_service.dart` | finds a running app for hot reload and `flutter attach` |
| `build_service.dart` | the `hap` build target |
| `hap_builder.dart` | the steps of a build |
| `host_project.dart` | the app's `ohos/` project, and what a build changes in it |
| `engine_build.dart` | files of an engine |
| `signing.dart` | signs a HAP |
| `diagnostics.dart`, `template_service.dart` | `flutter doctor` and `flutter create` |
| `environment.dart` | all settings |
| `hdc.dart`, `hilog.dart`, `process_runner.dart`, `bundle.dart`, `json5.dart` | helpers |

Before a commit:

```bash
dart format . && dart analyze --fatal-infos && dart test
```
