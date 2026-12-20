// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import common from '@ohos.app.ability.common';
import DartExecutor from './dart/DartExecutor';
import { FlutterView } from '../../view/FlutterView';

const IMPLICIT_VIEW_ID: number = 0;

export default class FlutterEngine {
  dartExecutor: DartExecutor;
  private viewMode: 'none' | 'implicit' | 'explicit' = 'none';
  private implicitView: FlutterView | null = null;
  private explicitViews: Set<FlutterView> = new Set();
  private nextExplicitViewId: number = 1;

  constructor(context: common.Context) {
    this.dartExecutor = new DartExecutor(context, (engineId: number) => {
      if (this.implicitView !== null) {
        this.implicitView.onEngineStarted(engineId);
      }
      this.explicitViews.forEach((view: FlutterView) => {
        view.onEngineStarted(engineId);
      });
    });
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

  /**
   * @internal Called by {@link FlutterView.attachToFlutterEngine} to attach the
   * legacy single implicit view (view ID 0). Cannot be mixed with explicit views.
   */
  attachImplicitView(view: FlutterView): void {
    if (this.viewMode === 'explicit') {
      throw new Error(
        'Cannot attach the implicit view to a FlutterEngine using explicit views.',
      );
    }
    if (this.implicitView === view) {
      return;
    }
    if (this.implicitView !== null) {
      throw new Error('FlutterEngine already has an implicit view attached.');
    }
    if (view.getAttachedFlutterEngine() !== null) {
      view.detachFromFlutterEngine();
    }
    this.viewMode = 'implicit';
    this.implicitView = view;
    view.onAttachedToEngine(this, IMPLICIT_VIEW_ID);
  }

  /**
   * @internal Called by {@link FlutterView.detachFromFlutterEngine} to detach
   * the legacy implicit view.
   */
  detachImplicitView(view: FlutterView): void {
    if (this.implicitView !== view) {
      return;
    }
    this.implicitView = null;
    view.onDetachedFromEngine();
  }

  /**
   * Adds an explicit view (view ID >= 1) for multi-view applications.
   * Cannot be mixed with the legacy implicit view on the same FlutterEngine.
   */
  addView(view: FlutterView): number {
    if (this.viewMode === 'implicit') {
      throw new Error(
        'Cannot add explicit views to a FlutterEngine using the implicit view.',
      );
    }
    if (this.explicitViews.has(view)) {
      return view.getFlutterViewId();
    }
    if (view.getAttachedFlutterEngine() !== null) {
      view.detachFromFlutterEngine();
    }
    this.viewMode = 'explicit';
    const viewId = this.nextExplicitViewId++;
    this.explicitViews.add(view);
    view.onAttachedToEngine(this, viewId);
    return viewId;
  }

  /** Removes a previously added explicit view. */
  removeView(view: FlutterView): void {
    if (!this.explicitViews.has(view)) {
      return;
    }
    this.explicitViews.delete(view);
    view.onDetachedFromEngine();
  }

  destroy(): void {
    const attached = Array.from(this.explicitViews);
    attached.forEach((view: FlutterView) => {
      this.removeView(view);
    });
    // Shut down the native engine before detaching the legacy implicit view so
    // FlutterEngineShutdown joins the raster thread before view 0's swapchain
    // is destroyed.
    this.dartExecutor.destroy();
    if (this.implicitView !== null) {
      this.detachImplicitView(this.implicitView);
    }
  }
}
