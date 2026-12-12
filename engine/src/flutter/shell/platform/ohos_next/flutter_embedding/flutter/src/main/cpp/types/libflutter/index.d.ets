// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import resourceManager from '@ohos.resourceManager';

export interface FlutterStartOptions {
  resourceManager?: resourceManager.ResourceManager;
  filesDir?: string;
  assetsPath?: string;
  icuDataPath?: string;
  aotLibrary?: string;
  entrypoint?: string;
  dartArgs?: Array<string>;
}

export const start: (options: FlutterStartOptions) => number;
export const stop: (engineId: number) => boolean;
export const isRunning: (engineId: number) => boolean;
