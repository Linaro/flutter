// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import common from '@ohos.app.ability.common';
import DartExecutor from './dart/DartExecutor';

export default class FlutterEngine {
  dartExecutor: DartExecutor;

  constructor(context: common.Context) {
    this.dartExecutor = new DartExecutor(context);
  }

  init(
    _context: common.Context,
    _dartVmArgs: Array<string> | null,
    _waitForRestorationData: boolean,
  ): void {
    // Initialization hook matching the OpenHarmony FlutterEngine lifecycle.
  }

  getDartExecutor(): DartExecutor {
    return this.dartExecutor;
  }

  destroy(): void {
    this.dartExecutor.destroy();
  }
}
