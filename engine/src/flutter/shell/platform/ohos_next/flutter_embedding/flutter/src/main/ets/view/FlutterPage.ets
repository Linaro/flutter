// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import { NodeContent } from '@ohos.arkui.node';
import uiObserver from '@ohos.arkui.observer';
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

  private nodeContent: NodeContent = new NodeContent();
  private resolvedView: FlutterView | null = null;
  private readonly onDensityUpdate = (info: uiObserver.DensityInfo): void => {
    const density = info.density > 0 ? info.density : info.context.vp2px(1);
    if (density > 0) {
      this.resolvedView?.setPixelRatio(density);
    }
  };

  aboutToAppear(): void {
    const view = this.flutterView ??
      (this.viewId.length > 0
        ? (FlutterManager.getInstance().getFlutterView(this.viewId) ?? null)
        : null);
    if (view === null) {
      Log.e(TAG, `aboutToAppear: no FlutterView (viewId=${this.viewId})`);
      return;
    }
    this.resolvedView = view;
    const uiContext = this.getUIContext();
    const ratio = uiContext.vp2px(1);
    view.setPixelRatio(ratio > 0 ? ratio : 1.0);
    view.attachNodeContent(this.nodeContent);
    uiContext.getUIObserver().on('densityUpdate', this.onDensityUpdate);
  }

  aboutToDisappear(): void {
    this.getUIContext().getUIObserver().off('densityUpdate', this.onDensityUpdate);
    if (this.resolvedView !== null) {
      this.resolvedView.detachNodeContent();
      this.resolvedView = null;
    }
  }

  build() {
    Stack() {
      ContentSlot(this.nodeContent)
    }
      .width('100%')
      .height('100%')
  }
}
