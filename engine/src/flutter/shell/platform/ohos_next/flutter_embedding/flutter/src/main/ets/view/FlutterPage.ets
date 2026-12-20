// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import { UIContext } from '@ohos.arkui.UIContext';
import FlutterManager from '../embedding/ohos/FlutterManager';
import { FlutterView } from './FlutterView';
import Log from '../util/Log';

const TAG = 'FlutterPage';

/**
 * ArkUI component that hosts the rendering surface for a {@link FlutterView}.
 *
 * - Single-view ({@link FlutterAbility}):
 *   1. Bind `@LocalStorageLink('viewId')` (set by `FlutterAbility` for {@link FlutterManager} lookup).
 *   2. Render `FlutterPage({ viewId: this.viewId })`.
 * - Multi-view: pass your view directly with `FlutterPage({ flutterView: view })`.
 */
@Component
export struct FlutterPage {
  /** Direct reference to the backing FlutterView (multi-view). */
  flutterView: FlutterView | null = null;

  /** View ID looked up in {@link FlutterManager} (legacy {@link FlutterAbility}). */
  @Prop viewId: string = '';

  private resolvedViewId: string = 'flutter_xcomponent';
  private controller: FlutterXComponentController | null = null;

  aboutToAppear(): void {
    const view = this.flutterView ??
      (this.viewId.length > 0
        ? (FlutterManager.getInstance().getFlutterView(this.viewId) ?? null)
        : null);
    if (view === null) {
      Log.e(TAG, `aboutToAppear: no FlutterView (viewId=${this.viewId})`);
    } else {
      this.resolvedViewId = view.getId();
    }
    this.controller = new FlutterXComponentController(view, this.getUIContext());
  }

  build() {
    XComponent({
      id: this.resolvedViewId,
      type: XComponentType.SURFACE,
      controller: this.controller!,
    })
      .width('100%')
      .height('100%')
  }
}


class FlutterXComponentController extends XComponentController {
  private readonly view: FlutterView | null;
  private readonly uiContext: UIContext;

  constructor(view: FlutterView | null, uiContext: UIContext) {
    super();
    this.view = view;
    this.uiContext = uiContext;
  }

  private getPixelRatio(): number {
    const ratio = this.uiContext.vp2px(1);
    return ratio > 0 ? ratio : 1.0;
  }

  onSurfaceCreated(surfaceId: string): void {
    if (this.view === null) {
      Log.e(TAG, 'onSurfaceCreated: FlutterView is null');
      return;
    }
    const rect = this.getXComponentSurfaceRect();
    this.view.onSurfaceCreated(
      surfaceId,
      rect.surfaceWidth,
      rect.surfaceHeight,
      this.getPixelRatio(),
    );
  }

  onSurfaceChanged(_surfaceId: string, rect: SurfaceRect): void {
    if (this.view === null) {
      return;
    }
    this.view.onSurfaceChanged(
      rect.surfaceWidth,
      rect.surfaceHeight,
      this.getPixelRatio(),
    );
  }

  onSurfaceDestroyed(_surfaceId: string): void {
    if (this.view === null) {
      return;
    }
    this.view.onSurfaceDestroyed();
  }
}