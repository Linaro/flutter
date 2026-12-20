// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import flutter from 'libflutter.so';
import FlutterEngine from '../embedding/engine/FlutterEngine';

interface SurfaceState {
  surfaceId: string;
  width: number;
  height: number;
  pixelRatio: number;
}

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
  private surface: SurfaceState | null = null;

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
    if (engineId !== 0 && this.surface !== null) {
      flutter.attachSurface(
        engineId,
        this.flutterViewId,
        this.surface.surfaceId,
        this.surface.width,
        this.surface.height,
        this.surface.pixelRatio,
      );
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
    if (engineId !== 0 && this.surface !== null && viewId >= 0) {
      flutter.detachSurface(engineId, viewId);
    }
  }

  /** @internal Invoked by FlutterEngine once the native engine has started. */
  onEngineStarted(engineId: number): void {
    if (this.surface !== null && this.flutterViewId >= 0) {
      flutter.attachSurface(
        engineId,
        this.flutterViewId,
        this.surface.surfaceId,
        this.surface.width,
        this.surface.height,
        this.surface.pixelRatio,
      );
    }
  }

  onSurfaceCreated(
    surfaceId: string,
    width: number,
    height: number,
    pixelRatio: number,
  ): void {
    this.surface = { surfaceId, width, height, pixelRatio };
    if (this.engine === null || this.flutterViewId < 0) {
      return;
    }
    const engineId = this.engine.getDartExecutor().getEngineId();
    if (engineId !== 0) {
      flutter.attachSurface(
        engineId,
        this.flutterViewId,
        surfaceId,
        width,
        height,
        pixelRatio,
      );
    }
  }

  onSurfaceChanged(width: number, height: number, pixelRatio: number): void {
    if (this.surface !== null) {
      this.surface.width = width;
      this.surface.height = height;
      this.surface.pixelRatio = pixelRatio;
    }
    if (this.engine === null || this.flutterViewId < 0) {
      return;
    }
    const engineId = this.engine.getDartExecutor().getEngineId();
    if (engineId !== 0) {
      flutter.resizeSurface(
        engineId,
        this.flutterViewId,
        width,
        height,
        pixelRatio,
      );
    }
  }

  onSurfaceDestroyed(): void {
    this.surface = null;
    if (this.engine === null || this.flutterViewId < 0) {
      return;
    }
    const engineId = this.engine.getDartExecutor().getEngineId();
    if (engineId !== 0) {
      flutter.detachSurface(engineId, this.flutterViewId);
    }
  }

  destroy(): void {
    this.detachFromFlutterEngine();
    this.surface = null;
  }
}
