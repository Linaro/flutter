// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import resourceManager from '@ohos.resourceManager';

export interface FlutterStartOptions {
  resourceManager: resourceManager.ResourceManager;
  aotLibrary?: string;
  entrypoint?: string;
  dartArgs?: Array<string>;
}

export const start: (options: FlutterStartOptions) => number /* engineId */;
export const stop: (engineId: number) => boolean;
export const isRunning: (engineId: number) => boolean;
export const attachSurface: (
  engineId: number,
  viewId: number,
  surfaceId: string,
  width: number,
  height: number,
  pixelRatio: number,
) => boolean;
export const resizeSurface: (
  engineId: number,
  viewId: number,
  width: number,
  height: number,
  pixelRatio: number,
) => boolean;
export const detachSurface: (engineId: number, viewId: number) => boolean;
export const isDebuggerAttached: () => boolean;
