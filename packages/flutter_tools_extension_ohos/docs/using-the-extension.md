# Using the Flutter tool extension for OHOS

This is still experimental and a moving target, so don't use it in production.
Tested on 29 December 2026 with one phone (API 24) and an Apple silicon Mac.
Linux isn't tested yet.

With this tool extension, you can use the normal `flutter` commands with OHOS
devices. This branch has everything you need: the embedder, the extension, and a
few changes to the engine and to `flutter_tools`.

This guide only shows how to use it. How extensions work is in [Flutter's
RFC](https://github.com/flutter/rfc/pull/40).

## 1. Set up

### What you need

- 35 GB or more free disk space
- Xcode and DevEco Studio 26
- An arm64 device with OpenHarmony 5.0 (API 12) or later, or API 17 or later if
  it only installs apps signed with your own certificate. It needs a Vulkan
  driver, and USB debugging must be on. The Oniro emulator has no Vulkan driver,
  so it needs extra setup that this guide doesn't cover yet.

Get `depot_tools`, Google's scripts that download the engine's dependencies, and
link DevEco Studio to `~/deveco`, which the next steps use:

```bash
git clone https://chromium.googlesource.com/chromium/tools/depot_tools.git ~/depot_tools
ln -s "/Applications/DevEco-Studio.app/Contents" ~/deveco
```

Make sure that the DevEco Studio path is correct based on where it is on your
system.

### Get the source

```bash
git clone --branch flutter_tools_extension_ohos_experiment https://github.com/Linaro/flutter.git ~/flutter-ohos
cd ~/flutter-ohos
git fetch https://github.com/flutter/flutter.git 'refs/tags/3.*:refs/tags/3.*'
```

The last line adds Flutter's version tags, because the fork has none and new
apps fail without them. Don't clone with `--depth`, because Flutter needs the
history to find its version.

Create `~/flutter-ohos/.gclient`:

```python
solutions = [
  {
    "name": ".",
    "url": "https://github.com/Linaro/flutter.git",
    "deps_file": "DEPS",
    "managed": False,
    "custom_deps": {},
    "custom_vars": {
      "download_android_deps": False,
      "download_fuchsia_deps": False,
      "download_esbuild": False,
      "setup_githooks": False,
    },
    "safesync_url": "",
  },
]
```

Download the dependencies:

```bash
export PATH=~/depot_tools:$PATH
gclient sync --no-history
```

### Build the engines

There are no prebuilt engines yet. You need a debug engine, a release engine,
and the tools that compile your app on your Mac.

```bash
cd ~/flutter-ohos/engine/src
export PATH=$PWD/flutter/third_party/depot_tools:$PATH
NDK=~/deveco/sdk/default/openharmony/native
NINJA=~/flutter-ohos/third_party/ninja/ninja

flutter/tools/gn --ohos --ohos-cpu arm64 --ohos-ndk $NDK --runtime-mode debug --unoptimized --target-dir ohos_debug
$NINJA -C out/ohos_debug flutter/shell/platform/ohos_next:flutter_har_zip

flutter/tools/gn --runtime-mode debug --unoptimized --target-dir host_debug_unopt
$NINJA -C out/host_debug_unopt flutter/build/dart:dart_sdk flutter/flutter_frontend_server:frontend_server flutter/lib/snapshot:strong_platform

flutter/tools/gn --ohos --ohos-cpu arm64 --ohos-ndk $NDK --runtime-mode release --target-dir ohos_release
$NINJA -C out/ohos_release flutter/shell/platform/ohos_next:flutter_har_zip flutter/shell/platform/ohos_next:gen_snapshot flutter/lib/snapshot:strong_platform
```

### Create a settings file

Some phones only install apps signed with your own certificate. For those you
need a key store (`.p12`), a debug certificate (`.cer`) and a debug profile
(`.p7b`) that lists your phone. Debug certificates and profiles expire after 14
days. Other devices don't need them, so leave out everything from "# Signing"
on.

Put your settings in `~/flutter-ohos-env.sh`:

```bash
export PATH=~/flutter-ohos/bin:$PATH
export DEVECO=~/deveco
export FLUTTER_TOOL_EXTENSIONS=true

# Signing
export OHOS_OWN_SIGNATURE=true
export OHOS_EXT_BUNDLE_NAME=<the bundle name of your profile>
export OHOS_SIGN_KEYSTORE=<your .p12 file>
export OHOS_SIGN_KEY_ALIAS=<key alias>
export OHOS_SIGN_CERT=<your .cer file>
export OHOS_SIGN_PROVISION=<your .p7b file>

# Asks for the passwords, so they aren't stored in this file
echo "Keystore password:"; read -rs OHOS_SIGN_KEYSTORE_PASSWORD
echo "Key password:"; read -rs OHOS_SIGN_KEY_PASSWORD
export OHOS_SIGN_KEYSTORE_PASSWORD OHOS_SIGN_KEY_PASSWORD
```

Load it in each terminal where you work on OHOS. Your other terminals keep your
normal Flutter.

```bash
source ~/flutter-ohos-env.sh
```

### Create an app

In the same terminal, create the app, add the extension, then add the `ohos`
project:

```bash
cd ~
flutter create my_app
cd my_app
flutter pub add "dev:flutter_tools_extension_ohos:{path: $HOME/flutter-ohos/packages/flutter_tools_extension_ohos}"
flutter create --platforms=ohos .
```

## 2. What you can do

Run the commands in your app's folder, in a terminal with the settings. This
starts the app in debug:

```bash
flutter run --local-engine ohos_debug --local-engine-host host_debug_unopt
```

Press `r` for hot reload, `R` for hot restart and `q` to quit.

For release:

```bash
flutter run --release --local-engine ohos_release --local-engine-host host_debug_unopt
```

If other devices are connected too, add `-d OpenHarmony`, so that the app
doesn't start on one of them.

These commands work too. The last column says which engine options from above
they need.

| Command | What it does | Engine options |
|---|---|---|
| `flutter devices` | Lists the phone | None |
| `flutter doctor` | Checks your OHOS setup | None |
| `flutter attach` | Connects to a debug app that is already running | Debug |
| `flutter build hap` | Builds a signed release HAP, or a debug one with `--debug` | Release, or debug with `--debug` |
| `flutter install` | Installs the last release HAP, or the debug one with `--debug` | None |
| `flutter logs` | Shows the app's log | None |
| `flutter screenshot` | Saves a screenshot of the phone | None |
| `flutter test integration_test` | Runs your [integration tests](https://docs.flutter.dev/testing/integration-tests) on the phone | Debug |
| `flutter clean` | Deletes the build files. Run `flutter pub get` after it, otherwise the phone isn't listed | None |

## 3. VS Code (experimental)

This needs the [Flutter
extension](https://marketplace.visualstudio.com/items?itemName=Dart-Code.flutter)
for VS Code. Tested with version 3.150.

Create two files in your app's `.vscode` folder. `settings.json` selects the
Flutter from this guide:

```json
{
  "dart.flutterSdkPath": "~/flutter-ohos"
}
```

`launch.json` adds the engine options:

```json
{
  "version": "0.2.0",
  "configurations": [
    {
      "name": "OHOS debug",
      "type": "dart",
      "request": "launch",
      "program": "lib/main.dart",
      "toolArgs": ["--local-engine", "ohos_debug", "--local-engine-host", "host_debug_unopt"]
    }
  ]
}
```

VS Code takes the other settings from the terminal, so open the app from there.
If the app is already open in VS Code, close that window first.

```bash
code .
```

Pick the phone in the status bar. Its name starts with **OpenHarmony**. Then
press F5. Breakpoints, hot reload and hot restart work.

## 4. If something goes wrong

Run `flutter doctor` in your app's folder first. Its OpenHarmony section says
what is missing. Warnings about the channel, the Android SDK or CocoaPods don't
matter here.

| Problem | Fix |
|---|---|
| `could not find package sky_engine` | Run `flutter precache --universal` once, without the engine options |
| The phone isn't listed | Unlock it and allow USB debugging. After `flutter clean`, run `flutter pub get` |
| `It appears that the downloaded file is corrupt` | VS Code's GitHub Pull Requests extension may have added a git remote called `upstream`, and Flutter then looks for the wrong version. Run `git fetch upstream master` in `~/flutter-ohos` |
| The install fails with a signature error | Check that the profile lists this phone and hasn't expired |

## 5. What doesn't work yet

- Plugins with native code, because the embedder has no platform channels yet
- Profile mode with this guide, because it needs one more engine
- Flavors
- `flutter run` options such as `--route` and `--start-paused`
