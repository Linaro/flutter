// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

@Component
export struct FlutterPage {
  @Prop viewId: string = '';

  build() {
    Column()
      .width('100%')
      .height('100%')
  }
}
