@Entry
@Component
struct Index {
  build() {
    Column({ space: 8 }) {
      Text('Watch6Bridge')
        .fontSize(20)
        .fontWeight(FontWeight.Bold)
        .fontColor('#F5F8F6')
        .textAlign(TextAlign.Center)
      Text('v0.1.0-dev')
        .fontSize(14)
        .fontColor('#B6C3BE')
      Text('M0 · 首页已加载')
        .fontSize(14)
        .fontColor('#47D7A5')
      Text('尚未连接手机')
        .fontSize(12)
        .fontColor('#B6C3BE')
    }
    .width('100%')
    .height('100%')
    .padding({ left: 18, right: 18 })
    .justifyContent(FlexAlign.Center)
    .alignItems(HorizontalAlign.Center)
    .backgroundColor('#101512')
  }
}
