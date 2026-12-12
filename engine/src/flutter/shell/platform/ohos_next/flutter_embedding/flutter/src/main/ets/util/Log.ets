// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import hilog from '@ohos.hilog';

const DOMAIN = 0x0000;

export default class Log {
  static d(tag: string, message: string): void {
    hilog.debug(DOMAIN, tag, '%{public}s', message);
  }

  static i(tag: string, message: string): void {
    hilog.info(DOMAIN, tag, '%{public}s', message);
  }

  static w(tag: string, message: string): void {
    hilog.warn(DOMAIN, tag, '%{public}s', message);
  }

  static e(tag: string, message: string, err?: Object): void {
    if (err !== undefined) {
      hilog.error(DOMAIN, tag, '%{public}s %{public}s', message, String(err));
    } else {
      hilog.error(DOMAIN, tag, '%{public}s', message);
    }
  }
}
