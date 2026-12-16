/** 服务器配置页：地址输入 + 连通性测试（System/Info/Public）后保存。 */
import { MusicClient } from '../common/MusicClient';

@Component
export struct ServerConfigView {
  source: string = 'jellyfin';
  initialUrl: string = '';
  onBack: () => void = () => {};
  private visible: boolean = false;
  aboutToAppear(): void { this.visible = true; this.serverUrl = this.initialUrl; }
  aboutToDisappear(): void { this.visible = false; }
  @State serverUrl: string = '';
  @State testing: boolean = false;
  @State errorMsg: string = '';
  onDone: (url: string) => void = () => {
  };

/** 测试并保存：地址非空校验 -> 请求 System/Info/Public 验证连通性 -> 成功回调上层进入登录页 */
  private async testAndSave(): Promise<void> {
    if (!this.visible || this.testing) { return; }
    const trimmed: string = this.serverUrl.trim();
    if (trimmed.length === 0) {
      this.errorMsg = '请输入服务器地址';
      return;
    }
    this.testing = true;
    this.errorMsg = '';
    try {
      const client = new MusicClient(trimmed, this.source);
      await client.getSystemInfo();
      this.testing = false;
      if (this.visible) { this.onDone(client.getServerUrl()); }
    } catch (error) {
      this.testing = false;
      this.errorMsg = '连接失败，请检查 HTTPS 地址、证书和网络';
    }
  }

  build() {
    Column({ space: 10 }) {
      Text(this.source === 'audio_station' ? '连接 Audio Station' : '连接 Jellyfin')
        .fontSize(16)
        .fontWeight(FontWeight.Bold)
      TextInput({ placeholder: this.source === 'audio_station' ? 'https://nas.example.com:5001' : 'https://music.example.com', text: this.serverUrl })
        .onChange((value: string) => {
          this.serverUrl = value;
        })
        .fontSize(14)
      if (this.testing) {
        Text('连接中…')
          .fontSize(12)
          .opacity(0.6)
      }
      if (this.errorMsg.length > 0) {
        Text(this.errorMsg)
          .fontSize(12)
          .fontColor(Color.Red)
      }
      Button('测试并保存')
        .onClick(() => {
          this.testAndSave();
        })
        .enabled(!this.testing)
        .width('80%')
      Button('返回音源').fontSize(12).enabled(!this.testing).onClick(() => { this.onBack(); })
    }
    .justifyContent(FlexAlign.Center)
    .padding(12)
    .width('100%')
    .height('100%')
  }
}
