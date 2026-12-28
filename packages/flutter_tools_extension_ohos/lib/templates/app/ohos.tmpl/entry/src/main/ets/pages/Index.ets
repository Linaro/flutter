import { FlutterPage } from '@ohos/flutter_ohos';

// FlutterAbility passes the ID of its Flutter view in the page's LocalStorage.
@Entry({ useSharedStorage: true })
@Component
struct Index {
  @LocalStorageLink('viewId') viewId: string = '';

  build() {
    Stack() {
      FlutterPage({ viewId: this.viewId })
    }
    .width('100%')
    .height('100%')
  }
}
