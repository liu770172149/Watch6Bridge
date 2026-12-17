import { loginMessage } from '../sources/synology/SynologyProtocol';
/** 账密登录页：Jellyfin AuthenticateByName，认证凭证仅内存保存。 */
import { AuthResult } from '../common/JellyfinClient';
import { MusicClient } from '../common/MusicClient';

@Component
export struct LoginView {
  serverUrl: string = '';
  source: string = 'jellyfin';
  onBack: () => void = () => {};
  onEdit: () => void = () => {};
  private visible: boolean = false;
  aboutToAppear(): void { this.visible = true; }
  aboutToDisappear(): void { this.visible = false; this.password = ''; this.otp = ''; }
  @State otp: string = '';
  @State username: string = '';
  @State password: string = '';
  @State remember: boolean = false;
  notice: string = '';
  @State loggingIn: boolean = false;
  @State errorMsg: string = '';
  onDone: (auth: AuthResult, remember: boolean) => void = () => {
  };

/** 账密登录：Jellyfin AuthenticateByName 换 access token，成功回调上层保存并进入曲库 */
  private async doLogin(): Promise<void> {
    if (this.loggingIn || !this.visible) { return; }
    if (this.username.trim().length === 0) {
      this.errorMsg = '请输入用户名';
      return;
    }
    this.loggingIn = true;
    this.errorMsg = '';
    try {
      const client = new MusicClient(this.serverUrl, this.source);
      const auth: AuthResult = await client.authenticateByName(this.username.trim(), this.password, this.otp.trim());
      this.password = '';
      this.otp = '';
      this.loggingIn = false;
      if (!this.visible) { client.setToken(auth.accessToken); await client.logout(); return; }
      this.onDone(auth, this.remember && this.serverUrl.startsWith('https://'));
    } catch (error) {
      this.password = '';
      this.otp = '';
      this.loggingIn = false;
      this.errorMsg = '登录失败，请检查账号、密码及应用权限';
      if (this.source === 'audio_station' && error instanceof Error) {
        this.errorMsg = loginMessage(error.message);
      }
    }
  }

  build() {
    Scroll() {
    Column({ space: 6 }) {
      Text(this.source === 'audio_station' ? '登录 Audio Station' : '登录 Jellyfin')
        .fontSize(16)
        .fontWeight(FontWeight.Bold)
      Text(this.serverUrl)
        .fontSize(11)
        .opacity(0.5)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
      TextInput({ placeholder: '用户名', text: this.username })
        .onChange((value: string) => {
          this.username = value;
        })
        .fontSize(14)
      TextInput({ placeholder: '密码', text: this.password })
        .type(InputType.Password)
        .onChange((value: string) => {
          this.password = value;
        })
        .fontSize(14)
      if (this.source === 'audio_station') {
        TextInput({ placeholder: 'OTP（如启用）', text: this.otp }).type(InputType.Number)
          .fontSize(12).onChange((value: string) => { this.otp = value; })
      }
      if (this.loggingIn) {
        Text('登录中…')
          .fontSize(12)
          .opacity(0.6)
      }
      if (this.errorMsg.length > 0) {
        Text(this.errorMsg)
          .fontSize(12)
          .fontColor(Color.Red)
      }
      if (this.notice.length > 0) { Text(this.notice).fontSize(11).textAlign(TextAlign.Center) }
      if (this.serverUrl.startsWith('https://')) {
        Button(this.remember ? '记住登录：开' : '记住登录：关').fontSize(12).enabled(!this.loggingIn)
          .onClick(() => { this.remember = !this.remember; })
      }
      Button('登录')
        .onClick(() => {
          this.doLogin();
        })
        .enabled(!this.loggingIn)
        .width('80%')
      Button('修改地址').fontSize(12).enabled(!this.loggingIn).onClick(() => { this.onEdit(); })
      Button('返回音源').fontSize(12).enabled(!this.loggingIn).onClick(() => { this.onBack(); })
    }
    .justifyContent(FlexAlign.Center)
    .padding(12)
    .width('100%')
    }
    .height('100%').width('100%')
  }
}
