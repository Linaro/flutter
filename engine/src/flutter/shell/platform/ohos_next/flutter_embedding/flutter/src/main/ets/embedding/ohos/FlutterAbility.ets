// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import AbilityConstant from '@ohos.app.ability.AbilityConstant';
import UIAbility from '@ohos.app.ability.UIAbility';
import Want from '@ohos.app.ability.Want';
import window from '@ohos.window';
import flutter from 'libflutter.so';
import { DartEntrypoint } from '../engine/dart/DartExecutor';
import FlutterEngine from '../engine/FlutterEngine';
import FlutterManager from './FlutterManager';
import { FlutterView } from '../../view/FlutterView';
import Log from '../../util/Log';

const TAG = 'FlutterAbility';

/**
 * Convenience UIAbility for single-view Flutter apps (legacy implicit view 0).
 * For multi-view apps, subclass UIAbility directly, own FlutterEngine in
 * AbilityStage (multi-window) or UIAbility (multi-pane), and attach explicit
 * FlutterViews via FlutterEngine.addView().
 */
export class FlutterAbility extends UIAbility {
  private flutterEngine: FlutterEngine | null = null;
  private flutterView: FlutterView | null = null;

  pagePath(): string {
    return 'pages/Index';
  }

  onCreate(want: Want, _launchParam: AbilityConstant.LaunchParam): void {
    const engine = new FlutterEngine(this.context);
    engine.init(this.context, null, false);
    this.flutterEngine = engine;

    const view = FlutterManager.getInstance().createFlutterView();
    view.attachToFlutterEngine(engine);
    this.flutterView = view;

    this.configureFlutterEngine(engine);
    this.startEngine(engine, want.parameters?.['waitForDebugger'] === true);
  }

  private async startEngine(engine: FlutterEngine, waitForDebugger: boolean): Promise<void> {
    if (waitForDebugger && !flutter.isDebuggerAttached()) {
      Log.i(TAG, 'Waiting for native debugger to attach...');
      while (!flutter.isDebuggerAttached()) {
        await new Promise<void>((resolve) => {
          setTimeout(resolve, 50);
        });
        if (this.flutterEngine !== engine) {
          return;
        }
      }
      Log.i(TAG, 'Native debugger attached; starting Dart entrypoint.');
    }
    engine.getDartExecutor().executeDartEntrypoint(DartEntrypoint.createDefault());
  }

  onWindowStageCreate(windowStage: window.WindowStage): void {
    try {
      const storage = new LocalStorage();
      storage.setOrCreate('viewId', this.flutterView?.getId() ?? '');
      windowStage.loadContent(this.pagePath(), storage);
    } catch (err) {
      Log.e(TAG, 'Failed to load content', err as Object);
    }
  }

  onDestroy(): void {
    if (this.flutterEngine !== null) {
      this.flutterEngine.destroy();
      this.flutterEngine = null;
    }
    if (this.flutterView !== null) {
      FlutterManager.getInstance().deleteFlutterView(this.flutterView.getId());
      this.flutterView.destroy();
      this.flutterView = null;
    }
  }

  getFlutterEngine(): FlutterEngine | null {
    return this.flutterEngine;
  }

  getFlutterView(): FlutterView | null {
    return this.flutterView;
  }

  configureFlutterEngine(_flutterEngine: FlutterEngine): void {
    // Subclasses can override to configure the engine before Dart executes.
  }
}
