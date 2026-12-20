// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import common from '@ohos.app.ability.common';
import flutter from 'libflutter.so';

export class DartEntrypoint {
  /** Path within rawfile/assets where the Flutter asset bundle lives. */
  pathToBundle: string;
  /** Library URI containing the entrypoint function, or empty for the default library. */
  dartEntrypointLibrary: string;
  /** Name of the top-level Dart function to execute (e.g. "main"). */
  dartEntrypointFunctionName: string;

  constructor(
    pathToBundle: string,
    dartEntrypointLibrary: string,
    dartEntrypointFunctionName: string,
  ) {
    this.pathToBundle = pathToBundle;
    this.dartEntrypointLibrary = dartEntrypointLibrary;
    this.dartEntrypointFunctionName = dartEntrypointFunctionName;
  }

  static createDefault(): DartEntrypoint {
    return new DartEntrypoint('flutter_assets', '', 'main');
  }
}

export default class DartExecutor {
  private context: common.Context;
  private engineId: number = 0;
  private onStarted: ((engineId: number) => void) | null = null;

  constructor(context: common.Context, onStarted?: (engineId: number) => void) {
    this.context = context;
    this.onStarted = onStarted ?? null;
  }

  getEngineId(): number {
    return this.engineId;
  }

  isExecutingDart(): boolean {
    return this.engineId !== 0 && flutter.isRunning(this.engineId);
  }

  executeDartEntrypoint(
    dartEntrypoint: DartEntrypoint,
    dartEntrypointArgs?: Array<string>,
  ): void {
    if (this.engineId !== 0) {
      return;
    }
    this.engineId = flutter.start({
      resourceManager: this.context.resourceManager,
      entrypoint: dartEntrypoint.dartEntrypointFunctionName,
      dartArgs: dartEntrypointArgs,
    });
    if (this.engineId !== 0 && this.onStarted !== null) {
      this.onStarted(this.engineId);
    }
  }

  destroy(): void {
    if (this.engineId !== 0) {
      flutter.stop(this.engineId);
      this.engineId = 0;
    }
  }
}
