import { AppConfig } from '../common/AppConfig';
import { SecureLoginStore } from '../common/SecureLoginStore';
import { SavedLoginData } from '../common/SavedLoginPolicy';
import { NetBinder } from '../common/NetBinder';
import { CtxHolder } from '../common/CtxHolder';
import { AuthResult } from '../common/JellyfinClient';
import { MusicClient, activeSource } from '../common/MusicClient';
import { ServerConfigView } from '../views/ServerConfigView';
import { LoginView } from '../views/LoginView';
import { LibraryBrowserView } from '../views/LibraryBrowserView';
import { playerModel } from '../common/PlayerModel';

@Entry
@Component
struct Index {
  @State stage: string = 'source';
  @State pageStack: NavPathStack = new NavPathStack();
  @StorageProp('logoutRequest') @Watch('onLogoutReq') logoutReq: number = 0;
  @StorageProp('changeServerRequest') @Watch('onChangeServerReq') changeServerReq: number = 0;
  @StorageProp('authExpired') @Watch('onAuthExpired') authExpired: number = 0;
  @State source: string = 'jellyfin';
  @State serverUrl: string = '';
  @State accessToken: string = '';
  @State userId: string = '';
  @State userName: string = '';
  @State authNotice: string = '';

  private async selectSource(source: string): Promise<void> {
    if (this.stage !== 'source') { return; }
    this.stage = 'loading';
    this.source = source;
    this.authNotice = '';
    AppStorage.setOrCreate('musicSource', source);
    this.serverUrl = '';
    this.clearCredentials();
    try {
      const ctx = CtxHolder.ctx;
      if (ctx === null) { throw new Error('Context unavailable'); }
      const cfg = await AppConfig.load(ctx);
      this.serverUrl = cfg['server_url'] ?? '';
      const codec = await AppConfig.loadCodec(ctx);
      AppStorage.setOrCreate('audioCodec', source === 'audio_station' && codec === 'aac' ? 'raw' : codec);
      AppStorage.setOrCreate('maxBitrate', await AppConfig.loadBitrate(ctx));
      const sort = await AppConfig.loadSort(ctx);
      AppStorage.setOrCreate('sortKey', sort['sort_key'] || 'SortName');
      AppStorage.setOrCreate('sortAsc', (sort['sort_asc'] ?? '1') === '1');
    } catch (error) {
      AppStorage.setOrCreate('audioCodec', source === 'audio_station' ? 'raw' : 'mp3');
      AppStorage.setOrCreate('maxBitrate', 128000);
    }
    AppStorage.setOrCreate('serverUrl', this.serverUrl);
    if (!this.serverUrl.startsWith('https://')) { this.stage = 'server'; return; }
    const ctx = CtxHolder.ctx;
    if (ctx !== null) {
      try {
        if (await AppConfig.remembered(ctx)) {
          const saved = await SecureLoginStore.load(source, this.serverUrl);
          if (saved !== null) {
            await NetBinder.bindBest(this.serverUrl);
            const client = new MusicClient(this.serverUrl, source);
            if (await client.restoreSession(saved)) {
              this.enterLibrary({ accessToken: saved.accessToken, userId: saved.userId, userName: saved.userName }, true);
              return;
            }
            this.authNotice = '会话已失效，请重新登录';
          }
          await this.forgetSaved();
        }
      } catch (error) {
        // A temporary network / lock / unsupported-kit error must not erase a saved session.
        this.authNotice = '暂时无法恢复登录，可返回重试或手动登录';
      }
    }
    this.stage = 'login';
  }

  private clearCredentials(): void {
    this.accessToken = '';
    this.userId = '';
    this.userName = '';
    AppStorage.setOrCreate('savedLogin', false);
    AppStorage.setOrCreate('accessToken', '');
    AppStorage.setOrCreate('userId', '');
  }

  private async onServerDone(url: string): Promise<void> {
    if (this.stage !== 'server') { return; }
    this.stage = 'loading';
    if (url !== this.serverUrl) { await this.forgetSaved(); }
    this.serverUrl = url;
    const ctx = CtxHolder.ctx;
    if (ctx !== null) { await AppConfig.saveServer(ctx, url).catch((): void => {}); }
    AppStorage.setOrCreate('serverUrl', url);
    this.stage = 'login';
  }

  private async forgetSaved(): Promise<void> {
    const ctx = CtxHolder.ctx;
    if (ctx !== null) {
      try { await AppConfig.setRemembered(ctx, false); } catch (error) {}
    }
    try { await SecureLoginStore.clear(this.source); } catch (error) {}
  }

  private async onLoginDone(auth: AuthResult, remember: boolean): Promise<void> {
    if (this.stage !== 'login') { return; }
    this.stage = 'loading';
    const ctx = CtxHolder.ctx;
    let saved: boolean = false;
    await this.forgetSaved();
    if (remember && ctx !== null && this.serverUrl.startsWith('https://')) {
      try {
        const client = new MusicClient(this.serverUrl, this.source);
        client.setToken(auth.accessToken);
        const record: SavedLoginData = {
          source: this.source, server: this.serverUrl, accessToken: auth.accessToken,
          userId: auth.userId, userName: auth.userName, extra: client.rememberExtra()
        };
        await SecureLoginStore.save(record);
        await AppConfig.setRemembered(ctx, true);
        saved = true;
      } catch (error) {
        await this.forgetSaved();
      }
    }
    this.enterLibrary(auth, saved);
    if (remember && !saved) {
      this.getUIContext().getPromptAction().showToast({ message: '本机未能保存会话，本次仍可使用' });
    }
  }

  private enterLibrary(auth: AuthResult, saved: boolean): void {
    this.accessToken = auth.accessToken;
    this.userId = auth.userId;
    this.userName = auth.userName;
    AppStorage.setOrCreate('accessToken', auth.accessToken);
    AppStorage.setOrCreate('userId', auth.userId);
    AppStorage.setOrCreate('savedLogin', saved);
    this.stage = 'library';
  }

  /** Stop playback before changing source. Credentials never survive a source switch. */
  private async endSession(switchSource: boolean): Promise<void> {
    if (this.stage !== 'library') { return; }
    const token: string = this.accessToken;
    const server: string = this.serverUrl;
    const source: string = this.source;
    this.stage = 'loading';
    this.clearCredentials();
    this.pageStack.clear();
    AppStorage.setOrCreate('overlayOpen', false);
    try {
      await playerModel.stop();
      const ctx = CtxHolder.ctx;
      if (ctx !== null) { await AppConfig.clearAuth(ctx); }
    } catch (error) {}
    await this.forgetSaved();
    this.authNotice = '';
    if (token.length > 0 && server.length > 0) {
      try {
        const client = new MusicClient(server, source);
        client.setToken(token);
        await client.logout();
      } catch (error) {}
    }
    if (switchSource) {
      this.serverUrl = '';
      AppStorage.setOrCreate('serverUrl', '');
      this.stage = 'source';
    } else {
      this.stage = 'login';
    }
  }

  private chooseAgain(): void {
    if (this.stage === 'server' || this.stage === 'login') {
      this.clearCredentials();
      this.serverUrl = '';
      AppStorage.setOrCreate('serverUrl', '');
      this.stage = 'source';
    }
  }

  private onLogoutReq(): void {
    if (this.logoutReq > 0) { this.endSession(false); }
  }
  private onChangeServerReq(): void {
    if (this.changeServerReq > 0) { this.endSession(true); }
  }
  private onAuthExpired(): void {
    if (this.authExpired > 0) { this.endSession(false); }
  }
  onBackPress(): boolean {
    if (AppStorage.get<boolean>('overlayOpen') === true) {
      AppStorage.setOrCreate('overlayOpen', false);
      return true;
    }
    return false;
  }

  build() {
    Navigation(this.pageStack) {
      Column() {
        if (this.stage === 'loading') {
          Text('加载中…').fontSize(18)
        } else if (this.stage === 'source') {
          Column({ space: 12 }) {
            Text('选择音乐源').fontSize(18).fontWeight(FontWeight.Bold)
            Button('Jellyfin').width('80%').onClick(() => { this.selectSource('jellyfin'); })
            Button('Audio Station').width('80%').onClick(() => { this.selectSource('audio_station'); })
            Text('WATCH 6 Music').fontSize(11).opacity(0.6)
          }.width('100%')
        } else if (this.stage === 'server') {
          ServerConfigView({
            source: this.source,
            initialUrl: this.serverUrl,
            onDone: (url: string): void => { this.onServerDone(url); },
            onBack: (): void => { this.chooseAgain(); }
          })
        } else if (this.stage === 'login') {
          LoginView({
            source: this.source,
            serverUrl: this.serverUrl,
            notice: this.authNotice,
            onDone: (auth: AuthResult, remember: boolean): void => { this.onLoginDone(auth, remember); },
            onBack: (): void => { this.chooseAgain(); },
            onEdit: (): void => { this.stage = 'server'; }
          })
        } else {
          LibraryBrowserView({
            serverUrl: this.serverUrl, accessToken: this.accessToken, userId: this.userId,
            userName: this.userName, stack: this.pageStack
          })
        }
      }.width('100%').height('100%').justifyContent(FlexAlign.Center)
    }.hideTitleBar(true).hideToolBar(true)
  }
}
