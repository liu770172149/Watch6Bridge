import { normalizeSynologyServer } from '../sources/synology/SynologyApiDiscovery';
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

  @State pending: string = '';
  private async testAndSave(confirmed: boolean = false): Promise<void> {
    if (!this.visible || this.testing) { return; }
    const trimmed: string = this.serverUrl.trim();
    if (trimmed.length === 0) {
      this.errorMsg = '请输入服务器地址';
      return;
    }
    const plain = this.source === 'audio_station' && trimmed.startsWith('http://');
    if (plain) {
      try {
        normalizeSynologyServer(trimmed);
      } catch (_) {
        this.errorMsg = 'HTTP 仅支持局域网 IPv4 地址和可选端口';
        return;
      }
      if (!confirmed || this.pending !== trimmed) {
        this.pending = trimmed;
        this.errorMsg = '';
        return;
      }
    }
    this.pending = '';
    this.testing = true;
    this.errorMsg = '';
    try {
      const client = new MusicClient(trimmed, this.source);
      await client.getSystemInfo();
      this.testing = false;
      if (this.visible) { this.onDone(client.getServerUrl()); }
    } catch (error) {
      this.testing = false;
      this.errorMsg = plain ? '请检查局域网、HTTP 端口和 DSM 服务，默认端口 5000' : '连接失败，请检查 HTTPS 地址、证书和网络';
    }
  }

  build() {
    Scroll() {
      Column({ space: 8 }) {
        if (this.pending.length > 0) {
          Text('局域网 HTTP').fontSize(16).fontColor('#FFBE69')
          Text(this.pending).fontSize(13).textAlign(TextAlign.Center)
          Text('密码和会话将明文传输，仅限可信网络。').fontSize(14).textAlign(TextAlign.Center)
          Button('确认连接').onClick(() => { this.testAndSave(true); })
          Button('取消').onClick(() => { this.pending = ''; })
        } else {
          Text(this.source === 'audio_station' ? '连接 Audio Station' : '连接 Jellyfin')
            .fontSize(16)
            .fontWeight(FontWeight.Bold)
          TextInput({ placeholder: this.source === 'audio_station' ? 'https://nas.example.com:5001' : 'https://music.example.com', text: this.serverUrl })
            .onChange((value: string) => {
              this.errorMsg = '';
              this.serverUrl = value;
            })
            .fontSize(14).enabled(!this.testing)
          if (this.source === 'audio_station') {
            Button(this.serverUrl.startsWith('http://') ? '切换 HTTPS' : '局域网 HTTP')
              .fontSize(13).height(32).enabled(!this.testing)
              .onClick(() => {
                this.serverUrl = this.serverUrl.startsWith('http://') ? 'https://' : 'http://';
                this.errorMsg = '';
              })
          }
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
      }.width('80%').padding({ top: 34, bottom: 40 })
    }.width('100%').height('100%')
  }
}
