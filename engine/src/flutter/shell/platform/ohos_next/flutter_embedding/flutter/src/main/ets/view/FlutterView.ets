// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import { NodeContent } from '@ohos.arkui.node';
import flutter from 'libflutter.so';
import FlutterEngine from '../embedding/engine/FlutterEngine';

/**
 * Bridges a Flutter rendering surface ({@link FlutterPage}) to a {@link FlutterEngine}.
 *
 * - Single-view apps ({@link FlutterAbility}): created and managed for you.
 * - Multi-view apps:
 *   1. Create `new FlutterView()`.
 *   2. Attach with `engine.addView(view)`.
 *   3. Pass to `FlutterPage({ flutterView: view })`.
 *   4. Clean up with `engine.removeView(view)`.
 */
export class FlutterView {
  private static nextAnonymousId: number = 1;
  private readonly id: string;
  private engine: FlutterEngine | null = null;
  private flutterViewId: number = -1;
  private content: NodeContent | null = null;
  private pixelRatio: number = 1.0;

  constructor(id?: string) {
    this.id = id ?? `flutter_view_explicit_${FlutterView.nextAnonymousId++}`;
  }

  getId(): string {
    return this.id;
  }

  getFlutterViewId(): number {
    return this.flutterViewId;
  }

  getAttachedFlutterEngine(): FlutterEngine | null {
    return this.engine;
  }

  /**
   * Legacy single-view API: attaches this view as the engine's implicit view
   * (view ID 0). For multi-view apps, use {@link FlutterEngine.addView} instead.
   */
  attachToFlutterEngine(engine: FlutterEngine): void {
    if (this.engine === engine) {
      return;
    }
    if (this.engine !== null) {
      this.detachFromFlutterEngine();
    }
    engine.attachImplicitView(this);
  }

  detachFromFlutterEngine(): void {
    if (this.engine === null) {
      return;
    }
    if (this.flutterViewId === 0) {
      this.engine.detachImplicitView(this);
    } else {
      this.engine.removeView(this);
    }
  }

  /** @internal Invoked by FlutterEngine when this view is attached. */
  onAttachedToEngine(engine: FlutterEngine, viewId: number): void {
    this.engine = engine;
    this.flutterViewId = viewId;
    const engineId = engine.getDartExecutor().getEngineId();
    if (engineId !== 0) {
      flutter.setPixelRatio(engineId, this.flutterViewId, this.pixelRatio);
      if (this.content !== null) {
        flutter.attachView(engineId, this.flutterViewId, this.content);
      }
    }
  }

  /** @internal Invoked by FlutterEngine when this view is detached. */
  onDetachedFromEngine(): void {
    const engine = this.engine;
    const viewId = this.flutterViewId;
    this.engine = null;
    this.flutterViewId = -1;
    if (engine === null) {
      return;
    }
    const engineId = engine.getDartExecutor().getEngineId();
    if (engineId !== 0 && this.content !== null && viewId >= 0) {
      flutter.detachView(engineId, viewId);
    }
  }

  /** @internal Invoked by FlutterEngine once the native engine has started. */
  onEngineStarted(engineId: number): void {
    if (this.flutterViewId < 0) {
      return;
    }
    flutter.setPixelRatio(engineId, this.flutterViewId, this.pixelRatio);
    if (this.content !== null) {
      flutter.attachView(engineId, this.flutterViewId, this.content);
    }
  }

  /** @internal Invoked by FlutterPage when its display density is initialized or changes. */
  setPixelRatio(pixelRatio: number): void {
    if (pixelRatio <= 0) {
      return;
    }
    this.pixelRatio = pixelRatio;
    if (this.engine === null || this.flutterViewId < 0) {
      return;
    }
    const engineId = this.engine.getDartExecutor().getEngineId();
    if (engineId !== 0) {
      flutter.setPixelRatio(engineId, this.flutterViewId, this.pixelRatio);
    }
  }

  /** @internal Invoked by FlutterPage when its ContentSlot mounts. */
  attachNodeContent(content: NodeContent): void {
    this.content = content;
    if (this.engine === null || this.flutterViewId < 0) {
      return;
    }
    const engineId = this.engine.getDartExecutor().getEngineId();
    if (engineId !== 0) {
      flutter.setPixelRatio(engineId, this.flutterViewId, this.pixelRatio);
      flutter.attachView(engineId, this.flutterViewId, content);
    }
  }

  /** @internal Invoked by FlutterPage when its ContentSlot unmounts. */
  detachNodeContent(): void {
    const hadContent = this.content !== null;
    this.content = null;
    if (!hadContent || this.engine === null || this.flutterViewId < 0) {
      return;
    }
    const engineId = this.engine.getDartExecutor().getEngineId();
    if (engineId !== 0) {
      flutter.detachView(engineId, this.flutterViewId);
    }
  }

  destroy(): void {
    this.detachFromFlutterEngine();
    this.content = null;
  }
}
