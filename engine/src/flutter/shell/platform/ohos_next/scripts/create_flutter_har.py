#!/usr/bin/env python3
# Copyright 2013 The Flutter Authors. All rights reserved.
# Use of this source code is governed by a BSD-style license that can be
# found in the LICENSE file.

"""Creates an OpenHarmony HAR archive for the Flutter embedding / engine."""

import argparse
import json
import os
import re
import shutil
import subprocess
import sys


def get_short_git_sha(repo_dir):
  result = subprocess.run(
      ["git", "-C", repo_dir, "rev-parse", "--short", "HEAD"],
      capture_output=True,
      text=True,
      check=False,
  )
  if result.returncode != 0:
    return None
  return result.stdout.strip()


def update_package_json5(options):
  pkg_path = os.path.join(options.build_dir, options.har_name, "oh-package.json5")
  with open(pkg_path, "r", encoding="utf-8") as fp:
    config = json.load(fp)

  sha = get_short_git_sha(os.path.dirname(os.path.abspath(__file__)))
  if sha:
    matches = re.findall(r"\d+(?:\.\d+)*", config.get("version", "1.0.0"))
    if matches:
      config["version"] = f"{matches[0]}-{sha}"

  if options.append_abi:
    abi_suffix = options.ohos_abi.replace("-", "_")
    config["name"] = f"{config['name']}_{abi_suffix}"

  with open(pkg_path, "w", encoding="utf-8") as fp:
    json.dump(config, fp, indent=2)
    fp.write("\n")


def find_hvigor_env(options):
  env = os.environ.copy()
  hvigorw = options.hvigorw or shutil.which("hvigorw")

  # Derive DevEco Studio paths from ohos_ndk_root when available, e.g.:
  #   <DevEco>/Contents/sdk/default/openharmony/native
  if options.ohos_ndk_root:
    ndk_abs = os.path.abspath(options.ohos_ndk_root)
    # sdk/default/openharmony/native -> sdk
    sdk_dir = os.path.normpath(os.path.join(ndk_abs, "..", "..", ".."))
    contents_dir = os.path.normpath(os.path.join(sdk_dir, ".."))
    if os.path.isdir(sdk_dir) and "DEVECO_SDK_HOME" not in env:
      env["DEVECO_SDK_HOME"] = sdk_dir
    node_bin = os.path.join(contents_dir, "tools", "node", "bin")
    if os.path.isdir(node_bin):
      env["PATH"] = node_bin + os.pathsep + env.get("PATH", "")
    if not hvigorw:
      candidate = os.path.join(contents_dir, "tools", "hvigor", "bin", "hvigorw")
      if os.path.isfile(candidate):
        hvigorw = candidate

  if not hvigorw:
    raise RuntimeError(
        "Could not locate hvigorw. Add hvigorw to PATH or pass --hvigorw / --ohos_ndk_root."
    )
  return hvigorw, env


def main():
  parser = argparse.ArgumentParser()
  parser.add_argument("--embedding_src", required=True)
  parser.add_argument("--build_dir", required=True)
  parser.add_argument(
      "--build_type",
      choices=["debug", "release", "profile"],
      required=True,
  )
  parser.add_argument("--output", required=True)
  parser.add_argument("--native_lib", action="append", default=[])
  parser.add_argument("--rawfile", action="append", default=[])
  parser.add_argument("--ohos_abi", required=True)
  parser.add_argument("--har_name", default="flutter")
  parser.add_argument("--append_abi", action="store_true", default=False)
  parser.add_argument("--ohos_ndk_root", default="")
  parser.add_argument("--hvigorw", default="")
  options = parser.parse_args()

  build_dir = os.path.abspath(options.build_dir)
  if os.path.exists(build_dir):
    shutil.rmtree(build_dir)
  shutil.copytree(
      options.embedding_src,
      build_dir,
      ignore=shutil.ignore_patterns(
          ".hvigor", "build", "oh_modules", "oh-package-lock.json5"
      ),
  )

  for lib_path in options.native_lib:
    target_dir = os.path.join(build_dir, options.har_name, "libs", options.ohos_abi)
    os.makedirs(target_dir, exist_ok=True)
    shutil.copyfile(lib_path, os.path.join(target_dir, os.path.basename(lib_path)))

  for raw_path in options.rawfile:
    raw_dir = os.path.join(
        build_dir, options.har_name, "src", "main", "resources", "rawfile"
    )
    os.makedirs(raw_dir, exist_ok=True)
    shutil.copyfile(raw_path, os.path.join(raw_dir, os.path.basename(raw_path)))

  options.build_dir = build_dir
  update_package_json5(options)

  hvigorw, env = find_hvigor_env(options)
  cmd = [
      hvigorw,
      "clean",
      "--mode",
      "module",
      "-p",
      f"module={options.har_name}@default",
      "-p",
      "product=default",
      "-p",
      f"buildMode={options.build_type}",
      "assembleHar",
      "--no-daemon",
  ]
  subprocess.run(cmd, cwd=build_dir, env=env, check=True)

  built_har = os.path.join(
      build_dir,
      options.har_name,
      "build",
      "default",
      "outputs",
      "default",
      f"{options.har_name}.har",
  )
  os.makedirs(os.path.dirname(os.path.abspath(options.output)), exist_ok=True)
  shutil.copyfile(built_har, options.output)
  return 0


if __name__ == "__main__":
  sys.exit(main())
