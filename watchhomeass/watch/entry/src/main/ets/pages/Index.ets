import { PairView } from '../views/PairView';
import { DashboardView } from '../views/DashboardView';
import { SettingsView } from '../views/SettingsView';

@Entry
@Component
struct Index {
  @StorageProp('stage') stage: string = 'loading';

  build() {
    Stack() {
      if (this.stage === 'loading') {
        Column({ space: 10 }) {
          LoadingProgress()
            .width(36)
            .height(36)
            .color('#1CC9A0')
          Text('腕上智控')
            .fontSize(15)
            .fontWeight(FontWeight.Medium)
            .fontColor('#E2E8F0')
          Text('加载中…')
            .fontSize(12)
            .fontColor('#94A3B8')
        }
        .width('100%')
        .height('100%')
        .justifyContent(FlexAlign.Center)
        .alignItems(HorizontalAlign.Center)
      } else if (this.stage === 'pair') {
        PairView()
      } else if (this.stage === 'settings') {
        SettingsView()
      } else {
        DashboardView()
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor('#000000')
  }
}
