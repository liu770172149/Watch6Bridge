import { appController, HealthCheckOutcome } from '../common/AppController';

@Component
export struct PairView {
  @StorageProp('lastServerUrl') lastServerUrl: string = 'https://';
  @StorageProp('bannerText') bannerText: string = '';
  @StorageProp('networkOnline') networkOnline: boolean = true;
  @State serverUrl: string = 'https://';
  @State pairCode: string = '';
  @State testing: boolean = false;
  @State pairing: boolean = false;
  @State statusMsg: string = '';
  @State statusOk: boolean = false;
  private scroller: Scroller = new Scroller();
  private crownAccum: number = 0;

  aboutToAppear(): void {
    this.serverUrl = this.lastServerUrl.length > 0 ? this.lastServerUrl : 'https://';
    this.statusMsg = '';
    this.statusOk = false;
  }

  private async runHealthTest(): Promise<void> {
    if (this.testing || this.pairing) {
      return;
    }
    this.testing = true;
    this.statusMsg = '正在测试连接…';
    this.statusOk = false;
    try {
      const res: HealthCheckOutcome = await appController.testConnection(this.serverUrl);
      this.statusOk = res.ok;
      this.statusMsg = res.message;
    } catch (_) {
      this.statusMsg = '测试失败，请稍后重试';
    } finally {
      this.testing = false;
    }
  }

  private async runPair(): Promise<void> {
    if (this.testing || this.pairing) {
      return;
    }
    this.pairing = true;
    this.statusMsg = '正在配对…';
    this.statusOk = false;
    try {
      const errMsg: string = await appController.pairWithGateway(this.serverUrl, this.pairCode);
      if (errMsg.length > 0) {
        this.statusOk = false;
        this.statusMsg = errMsg;
      } else {
        this.pairCode = '';
      }
    } catch (_) {
      this.statusMsg = '配对失败，请检查网关并重新生成配对码';
    } finally {
      this.pairing = false;
    }
  }

  build() {
    Column() {
      Scroll(this.scroller) {
        Column({ space: 8 }) {
          Row({ space: 6 }) {
            Row()
              .width(7)
              .height(7)
              .borderRadius(4)
              .backgroundColor(this.networkOnline ? '#1CC9A0' : '#EF4444')
            Text('腕上智控 · 配对')
              .fontSize(15)
              .fontWeight(FontWeight.Bold)
              .fontColor('#F8FAFC')
          }
          .justifyContent(FlexAlign.Center)

          if (this.bannerText.length > 0) {
            Text(this.bannerText)
              .fontSize(11)
              .fontColor('#FBBF24')
              .textAlign(TextAlign.Center)
              .width('100%')
          }

          Text('公网 HTTPS 网关地址')
            .fontSize(11)
            .fontColor('#94A3B8')
            .width('100%')

          TextInput({ placeholder: 'https://gateway.example.com:8443', text: this.serverUrl })
            .fontSize(13)
            .fontColor('#F8FAFC')
            .placeholderColor('#64748B')
            .backgroundColor('#181B20')
            .borderRadius(12)
            .height(38)
            .enabled(!this.testing && !this.pairing)
            .onChange((val: string): void => {
              this.serverUrl = val;
              this.statusMsg = '';
            })

          Text('6 位配对码（飞牛网关生成）')
            .fontSize(11)
            .fontColor('#94A3B8')
            .width('100%')

          TextInput({ placeholder: '输入 6 位数字', text: this.pairCode })
            .type(InputType.Number)
            .maxLength(6)
            .fontSize(14)
            .fontColor('#F8FAFC')
            .placeholderColor('#64748B')
            .backgroundColor('#181B20')
            .borderRadius(12)
            .height(38)
            .enabled(!this.testing && !this.pairing)
            .onChange((val: string): void => {
              this.pairCode = val;
              this.statusMsg = '';
            })

          if (this.statusMsg.length > 0) {
            Text(this.statusMsg)
              .fontSize(11)
              .fontColor(this.statusOk ? '#1CC9A0' : '#F87171')
              .textAlign(TextAlign.Center)
              .width('100%')
          }

          Row({ space: 8 }) {
            Button(this.testing ? '测试中' : '测试连接')
              .fontSize(12)
              .fontColor('#E2E8F0')
              .backgroundColor('#272C35')
              .height(34)
              .layoutWeight(1)
              .enabled(!this.testing && !this.pairing)
              .onClick((): void => {
                this.runHealthTest();
              })

            Button(this.pairing ? '配对中' : '配对连接')
              .fontSize(12)
              .fontColor('#061214')
              .fontWeight(FontWeight.Medium)
              .backgroundColor('#1CC9A0')
              .height(34)
              .layoutWeight(1)
              .enabled(!this.testing && !this.pairing)
              .onClick((): void => {
                this.runPair();
              })
          }
          .width('100%')
          .margin({ top: 4 })

          Text('设备名称默认 WATCH 6 · 仅支持 HTTPS')
            .fontSize(10)
            .fontColor('#64748B')
            .textAlign(TextAlign.Center)
            .width('100%')
            .margin({ top: 2 })
        }
        .width('84%')
        .padding({ top: 34, bottom: 52 })
      }
      .width('100%')
      .height('100%')
      .scrollBar(BarState.Off)
    }
    .width('100%')
    .height('100%')
    .backgroundColor('#000000')
    .focusable(true)
    .defaultFocus(true)
    .onDigitalCrown((event: CrownEvent): void => {
      if (event.action !== CrownAction.UPDATE) {
        return;
      }
      this.crownAccum += event.degree;
      while (this.crownAccum >= 20) {
        this.crownAccum -= 20;
        this.scroller.scrollBy(0, 28);
      }
      while (this.crownAccum <= -20) {
        this.crownAccum += 20;
        this.scroller.scrollBy(0, -28);
      }
    })
  }
}
