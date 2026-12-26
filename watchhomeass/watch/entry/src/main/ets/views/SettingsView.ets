import { appController, UnpairOutcome } from '../common/AppController';

@Component
export struct SettingsView {
  @StorageProp('bannerText') bannerText: string = '';
  @StorageProp('maskedServer') maskedServer: string = '未配置';
  @StorageProp('gatewayShortId') gatewayShortId: string = '--';
  @StorageProp('revision') revision: number = 0;
  @StorageProp('lastSyncText') lastSyncText: string = '--:--:--';
  @StorageProp('lastLatencyMs') lastLatencyMs: number = 0;
  @StorageProp('networkOnline') networkOnline: boolean = true;
  @StorageProp('credentialBlocked') credentialBlocked: boolean = false;

  @State confirmUnpair: boolean = false;
  @State working: boolean = false;
  @State errorMsg: string = '';
  @State showForceClear: boolean = false;

  private scroller: Scroller = new Scroller();
  private crownAccum: number = 0;

  private async doUnpair(): Promise<void> {
    if (this.working) {
      return;
    }
    this.working = true;
    this.errorMsg = '';
    try {
      const res: UnpairOutcome = await appController.unpair();
      if (!res.ok) {
        this.errorMsg = res.message;
        this.showForceClear = res.remoteUnreachable;
      }
    } catch (_) {
      this.errorMsg = '解绑失败，请重试';
    } finally {
      this.working = false;
    }
  }

  private async doForceClear(): Promise<void> {
    if (this.working) {
      return;
    }
    this.working = true;
    try {
      if (!await appController.forceClearLocalCredential()) {
        this.errorMsg = '本机凭据清理未完成，请重试';
      }
    } catch (_) {
      this.errorMsg = '本机凭据清理未完成，请重试';
    } finally {
      this.working = false;
    }
  }

  build() {
    Column() {
      Scroll(this.scroller) {
        Column({ space: 8 }) {
          Text('网关设置')
            .fontSize(15)
            .fontWeight(FontWeight.Bold)
            .fontColor('#F8FAFC')

          Column({ space: 5 }) {
            Row() {
              Text('网关').fontSize(11).fontColor('#94A3B8')
              Blank()
              Text(this.maskedServer)
                .fontSize(11)
                .fontColor('#E2E8F0')
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
                .constraintSize({ maxWidth: '72%' })
            }.width('100%')

            Row() {
              Text('网关 ID').fontSize(11).fontColor('#94A3B8')
              Blank()
              Text(this.gatewayShortId).fontSize(11).fontColor('#E2E8F0')
            }.width('100%')

            Row() {
              Text('配置版本').fontSize(11).fontColor('#94A3B8')
              Blank()
              Text(`rev ${this.revision}`).fontSize(11).fontColor('#E2E8F0')
            }.width('100%')

            Row() {
              Text('最近同步').fontSize(11).fontColor('#94A3B8')
              Blank()
              Text(this.lastLatencyMs > 0 ? `${this.lastSyncText} (${this.lastLatencyMs}ms)` : this.lastSyncText)
                .fontSize(11)
                .fontColor('#E2E8F0')
            }.width('100%')

            Row() {
              Text('网络状态').fontSize(11).fontColor('#94A3B8')
              Blank()
              Text(this.networkOnline ? '在线' : '离线')
                .fontSize(11)
                .fontColor(this.networkOnline ? '#1CC9A0' : '#F87171')
            }.width('100%')
          }
          .width('100%')
          .padding(10)
          .backgroundColor('#161A20')
          .borderRadius(16)

          if (this.bannerText.length > 0) {
            Text(this.bannerText).fontSize(11).fontColor('#FBBF24').textAlign(TextAlign.Center)
          }
          if (this.errorMsg.length > 0) {
            Text(this.errorMsg)
              .fontSize(11)
              .fontColor('#F87171')
              .textAlign(TextAlign.Center)
              .width('100%')
          }

          if (this.credentialBlocked) {
            Column({ space: 6 }) {
              Text('本机安全凭据读取或清理未完成，需先清除本机记录')
                .fontSize(11)
                .fontColor('#FCD34D')
                .textAlign(TextAlign.Center)
                .width('100%')

              Button(this.working ? '清理中' : '重试清除本机凭据')
                .fontSize(12)
                .fontColor('#FCD34D')
                .backgroundColor('#3B2F18')
                .width('100%')
                .height(36)
                .enabled(!this.working)
                .onClick((): void => {
                  this.doForceClear();
                })
            }
            .width('100%')
            .padding(8)
            .backgroundColor('#1E1719')
            .borderRadius(14)
          } else if (!this.confirmUnpair) {
            Button('解除配对')
              .fontSize(13)
              .fontColor('#FCA5A5')
              .backgroundColor('#3A1E24')
              .width('100%')
              .height(36)
              .onClick((): void => {
                this.confirmUnpair = true;
                this.errorMsg = '';
                this.showForceClear = false;
              })
          } else {
            Column({ space: 6 }) {
              Text('将通知飞牛网关吊销本手表授权')
                .fontSize(11)
                .fontColor('#FCD34D')
                .textAlign(TextAlign.Center)
                .width('100%')

              Row({ space: 8 }) {
                Button('取消')
                  .fontSize(12)
                  .fontColor('#E2E8F0')
                  .backgroundColor('#272C35')
                  .height(34)
                  .layoutWeight(1)
                  .enabled(!this.working)
                  .onClick((): void => {
                    this.confirmUnpair = false;
                    this.errorMsg = '';
                    this.showForceClear = false;
                  })

                Button(this.working ? '解绑中' : '确认解绑')
                  .fontSize(12)
                  .fontColor('#FFFFFF')
                  .backgroundColor('#B91C1C')
                  .height(34)
                  .layoutWeight(1)
                  .enabled(!this.working)
                  .onClick((): void => {
                    this.doUnpair();
                  })
              }
              .width('100%')

              if (this.showForceClear) {
                Button('仅清除本机凭据')
                  .fontSize(12)
                  .fontColor('#FCD34D')
                  .backgroundColor('#3B2F18')
                  .width('100%')
                  .height(34)
                  .enabled(!this.working)
                  .onClick((): void => {
                    this.doForceClear();
                  })
              }
            }
            .width('100%')
            .padding(8)
            .backgroundColor('#1E1719')
            .borderRadius(14)
          }

          if (!this.credentialBlocked) {
            Button('返回仪表盘')
              .fontSize(12)
              .fontColor('#E2E8F0')
              .backgroundColor('#232933')
              .width('100%')
              .height(34)
              .enabled(!this.working)
              .onClick((): void => {
                appController.backToDashboard();
              })
          }

          Text('腕上智控 0.1.4-dev')
            .fontSize(10)
            .fontColor('#64748B')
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
