// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import { FlutterView } from '../../view/FlutterView';

export default class FlutterManager {
  private static instance: FlutterManager | null = null;
  private nextViewId: number = 1;
  private flutterViews: Map<string, FlutterView> = new Map();

  static getInstance(): FlutterManager {
    if (FlutterManager.instance === null) {
      FlutterManager.instance = new FlutterManager();
    }
    return FlutterManager.instance;
  }

  createFlutterView(): FlutterView {
    const viewId = `flutter_view_${this.nextViewId++}`;
    const view = new FlutterView(viewId);
    this.flutterViews.set(viewId, view);
    return view;
  }

  putFlutterView(viewId: string, flutterView: FlutterView): void {
    this.flutterViews.set(viewId, flutterView);
  }

  getFlutterView(viewId: string): FlutterView | undefined {
    return this.flutterViews.get(viewId);
  }

  deleteFlutterView(viewId: string): void {
    this.flutterViews.delete(viewId);
  }
}
