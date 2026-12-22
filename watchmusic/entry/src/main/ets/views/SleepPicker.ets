import { SLEEP_OPTIONS, sleepOptionLabel } from '../common/SleepTimer';

@Component
export struct SleepPicker {
  @Prop mode: number = 0;
  onSelect: (mode: number) => void = () => {};
  onClose: () => void = () => {};

  build() {
    Scroll() {
      Column({ space: 6 }) {
        Text('睡眠定时').fontSize(14).fontWeight(FontWeight.Bold).fontColor(Color.White)
        ForEach(SLEEP_OPTIONS, (option: number) => {
          Button(sleepOptionLabel(option))
            .width('94%').height(29).fontSize(12)
            .backgroundColor(option === this.mode ? '#276D4B' : '#323232')
            .onClick((): void => { this.onSelect(option); })
        }, (option: number): string => String(option))
        Button('返回').height(29).fontSize(12).backgroundColor('#323232')
          .onClick((): void => { this.onClose(); })
      }.width('100%').padding({ top: 8, bottom: 8 })
    }.width('78%').constraintSize({ maxHeight: 180 })
  }
}
