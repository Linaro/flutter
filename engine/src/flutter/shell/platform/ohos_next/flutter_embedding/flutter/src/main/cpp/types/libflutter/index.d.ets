// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import { NodeContent } from '@ohos.arkui.node';
import resourceManager from '@ohos.resourceManager';

export const start: (
  resourceManager: resourceManager.ResourceManager,
  entrypoint?: string,
  dartArgs?: Array<string>,
  aotLibrary?: string,
) => number /* engineId */;
export const stop: (engineId: number) => void;
export const isRunning: (engineId: number) => boolean;
export const attachView: (
  engineId: number,
  viewId: number,
  nodeContent: NodeContent,
) => void;
export const detachView: (engineId: number, viewId: number) => void;
export const setPixelRatio: (
  engineId: number,
  viewId: number,
  pixelRatio: number,
) => void;
export const isDebuggerAttached: () => boolean;
