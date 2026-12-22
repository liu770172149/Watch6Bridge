import { hilog } from '@kit.PerformanceAnalysisKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { http } from '@kit.NetworkKit';
import { NetBinder } from '../../common/NetBinder';
import { AuthResult, SystemInfo, LibraryView, MediaItem } from '../../common/JellyfinClient';
import { normalizeSynologyServer } from './SynologyApiDiscovery';
import { StreamRequest } from '../MusicSourceProvider';
import { apiUrl, discoveryUrl, readApi, DiscoveryResponse, DiscoveredApi } from './SynologyApiDiscovery';
import { sessionHeaders, versionFor, encodeParams, requestParams, expiredCode, errorText,
  CatalogPage, pageTarget, nextPageId, mediaRequest, SynoData, SynoResponse,
  catalogRequest, mapCatalog, PLAYLIST_API, ALBUM_API, ARTIST_API, SONG_API, FOLDER_API } from './SynologyProtocol';

const AUTH: string = 'SYNO.API.Auth';
const INFO: string = 'SYNO.AudioStation.Info';
const STREAM: string = 'SYNO.AudioStation.Stream';
const COVER: string = 'SYNO.AudioStation.Cover';
const LYRICS: string = 'SYNO.AudioStation.Lyrics';
const PAGE_SIZE: number = 100;

class SynologySession {
  server: string;
  sid: string;
  synoToken: string;
  discovery: DiscoveryResponse;
  mp3: boolean = false;
  constructor(server: string, sid: string, synoToken: string, discovery: DiscoveryResponse) {
    this.server = server;
    this.sid = sid;
    this.synoToken = synoToken;
    this.discovery = discovery;
  }
}

export class SynologyClient {
  private static session: SynologySession | null = null;
  private serverUrl: string;
  private token: string = '';
  constructor(server: string) { this.serverUrl = normalizeSynologyServer(server); }
  getServerUrl(): string { return this.serverUrl; }
  setToken(token: string): void { this.token = token; }

  private async send(url: string, method: http.RequestMethod, body?: string, session?: SynologySession): Promise<string> {
    const headers: Record<string, string> = session ? sessionHeaders(session.sid, session.synoToken) : {};
    headers['Content-Type'] = 'application/x-www-form-urlencoded';
    const req = http.createHttp();
    let status: number = 0;
    try {
      const res = await req.request(url, {
        method: method, maxRedirects: 0, usingProxy: !url.startsWith('http://'),
        header: headers,
        extraData: body,
        expectDataType: http.HttpDataType.STRING,
        connectTimeout: 8000, readTimeout: 20000, usingCache: false
      });
      status = res.responseCode;
      if (status < 200 || status >= 300) { throw new Error('DSM 连接失败，请检查网络'); }
      return res.result as string;
    } catch (error) {
      hilog.warn(0x0001, 'Watch6Bridge', 'DSM request failed http=%{public}d code=%{public}d',
        status, (error as BusinessError).code ?? 0);
      throw new Error('DSM 连接失败，请检查网络');
    }
    finally { req.destroy(); }
  }
  private async discover(): Promise<DiscoveryResponse> {
    await NetBinder.bindBest(this.serverUrl);
    const raw = JSON.parse(await this.send(discoveryUrl(this.serverUrl), http.RequestMethod.GET)) as DiscoveryResponse;
    // Optional catalog and metadata APIs are checked only when used.
    for (const name of [AUTH, INFO, FOLDER_API, STREAM]) {
      const api = readApi(raw, name);
      apiUrl(this.serverUrl, api, versionFor(api, name === AUTH ? 6 : 2));
    }
    return raw;
  }
  private requireSession(): SynologySession {
    const session = SynologyClient.session;
    if (session === null || session.server !== this.serverUrl || session.sid !== this.token || this.token.length === 0) {
      throw new Error('请重新登录 Audio Station');
    }
    return session;
  }
  private static signalExpired(session: SynologySession): void {
    if (SynologyClient.session === session) {
      SynologyClient.session = null;
      AppStorage.setOrCreate('synologyMp3', false);
      if (AppStorage.get<string>('musicSource') === 'audio_station' &&
        AppStorage.get<string>('serverUrl') === session.server &&
        AppStorage.get<string>('accessToken') === session.sid) {
        AppStorage.setOrCreate('authExpired', (AppStorage.get<number>('authExpired') ?? 0) + 1);
      }
    }
  }
  private async call(discovery: DiscoveryResponse, name: string, wanted: number,
    method: string, extra: Record<string, string>, session?: SynologySession): Promise<SynoResponse> {
    const api: DiscoveredApi = readApi(discovery, name);
    const version: number = versionFor(api, wanted);
    const body: string = encodeParams(requestParams(name, api, version, method, extra));
    const raw = await this.send(apiUrl(this.serverUrl, api, version), http.RequestMethod.POST, body, session);
    return JSON.parse(raw) as SynoResponse;
  }
  private async authed(name: string, version: number, method: string, extra: Record<string, string>): Promise<SynoData> {
    const session = this.requireSession();
    const r = await this.call(session.discovery, name, version, method, extra, session);
    if (r.success !== true) {
      const code: number = r.error?.code ?? 0;
      if (name === INFO && code === 105) { throw new Error('已登录，Audio Station 拒绝访问（105）'); }
      if (expiredCode(code)) { SynologyClient.signalExpired(session); }
      throw new Error(errorText(code));
    }
    if (SynologyClient.session !== session) { throw new Error('会话已更换'); }
    return r.data ?? {};
  }
  async getSystemInfo(): Promise<SystemInfo> {
    await this.discover();
    return { serverName: 'Audio Station', version: '' };
  }
  async authenticateByName(username: string, password: string, otp: string = ''): Promise<AuthResult> {
    const d = await this.discover();
    const params: Record<string, string> = {};
    params['account'] = username;
    params['passwd'] = password;
    params['session'] = 'AudioStation';
    params['format'] = 'sid';
    params['enable_syno_token'] = 'yes';
    if (otp.length > 0) { params['otp_code'] = otp; }
    const r = await this.call(d, AUTH, 6, 'login', params);
    const sid: string = r.data?.sid ?? '';
    if (r.success !== true || typeof sid !== 'string' || sid.length === 0) { throw new Error(errorText(r.error?.code ?? 0)); }
    const session = new SynologySession(this.serverUrl, sid, r.data?.synotoken ?? '', d);
    SynologyClient.session = session;
    this.token = sid;
    try {
      this.setCapabilities(session, await this.authed(INFO, 6, 'getinfo', {}));
    } catch (error) {
      await this.logout();
      if (error instanceof Error && error.message === '已登录，Audio Station 拒绝访问（105）') { throw error; }
      throw new Error('已登录，读取 Audio Station 信息失败');
    }
    return { accessToken: sid, userId: username, userName: username };
  }
  private setCapabilities(session: SynologySession, info: SynoData): void {
    session.mp3 = Array.isArray(info.transcode_capability) && info.transcode_capability.indexOf('mp3') >= 0;
    AppStorage.setOrCreate('synologyMp3', session.mp3);
    if (!session.mp3 && AppStorage.get<string>('audioCodec') === 'mp3') { AppStorage.setOrCreate('audioCodec', 'raw'); }
  }

  rememberExtra(): string { return this.requireSession().synoToken; }

  async restoreSecureSession(sid: string, synoToken: string): Promise<boolean> {
    const candidate = new SynologySession(this.serverUrl, sid, synoToken, await this.discover());
    const result = await this.call(candidate.discovery, INFO, 6, 'getinfo', {}, candidate);
    if (result.success !== true) {
      const code: number = result.error?.code ?? 0;
      if (expiredCode(code) || code === 105) { return false; }
      throw new Error('DSM session check failed');
    }
    this.setCapabilities(candidate, result.data ?? {});
    SynologyClient.session = candidate;
    this.token = sid;
    return true;
  }

  async logout(): Promise<void> {
    const session = SynologyClient.session;
    if (session === null || session.server !== this.serverUrl || session.sid !== this.token) { return; }
    SynologyClient.session = null;
    AppStorage.setOrCreate('synologyMp3', false);
    this.token = '';
    const params: Record<string, string> = {};
    params['session'] = 'AudioStation';
    params['_sid'] = session.sid;
    if (session.synoToken.length > 0) { params['SynoToken'] = session.synoToken; }
    try { await this.call(session.discovery, AUTH, 6, 'logout', params); } catch (error) {}
  }
  async verifyToken(_userId: string): Promise<boolean> {
    await this.authed(INFO, 6, 'getinfo', {});
    return true;
  }
  async getUserViews(_userId: string): Promise<LibraryView[]> {
    const session = this.requireSession();
    const out: LibraryView[] = [];
    if (this.hasCatalog(session, PLAYLIST_API, 2)) {
      out.push({ id: 'as:playlists', name: '歌单', collectionType: 'music' });
    }
    out.push({ id: 'as:folders', name: '文件夹', collectionType: 'music' });
    if (this.hasCatalog(session, SONG_API, 3)) {
      if (this.hasCatalog(session, ALBUM_API, 3)) {
        out.push({ id: 'as:albums', name: '专辑', collectionType: 'music' });
      }
      if (this.hasCatalog(session, ARTIST_API, 4)) {
        out.push({ id: 'as:artists', name: '歌手', collectionType: 'music' });
      }
      out.push({ id: 'as:songs', name: '全部歌曲', collectionType: 'music' });
    }
    return out;
  }

  private hasCatalog(session: SynologySession, name: string, wanted: number): boolean {
    try {
      const api = readApi(session.discovery, name);
      apiUrl(session.server, api, versionFor(api, wanted));
      return true;
    } catch (error) { return false; }
  }

  async getItems(_userId: string, parentId: string, sortBy: string, ascending: boolean): Promise<MediaItem[]> {
    const page: CatalogPage = pageTarget(parentId);
    const request = catalogRequest(page, PAGE_SIZE, sortBy, ascending);
    const data = await this.authed(request.api, request.version, request.method, request.params);
    const result = mapCatalog(data, request, page, PAGE_SIZE);
    const out: MediaItem[] = [];
    for (const item of result.items) {
      out.push({ id: item.id, occurrence: item.occurrence, name: item.name, type: item.type, artistNames: item.artistNames,
        runTimeTicks: item.runTimeTicks });
    }
    if (result.next >= 0) {
      out.push({ id: nextPageId(page.parent, result.next), name: '下一页', type: 'Folder',
        artistNames: '', runTimeTicks: 0 });
    }
    return out;
  }
  stream(id: string, codec: string): StreamRequest {
    const s = this.requireSession();
    const mp3: boolean = codec === 'mp3';
    if (mp3 && !s.mp3) { throw new Error('服务器未报告 MP3 转码能力，请选择原始音频'); }
    return mediaRequest(s.server, readApi(s.discovery, STREAM), id, s.sid, s.synoToken, mp3, false);
  }
  cover(id: string): StreamRequest {
    const s = this.requireSession();
    return mediaRequest(s.server, readApi(s.discovery, COVER), id, s.sid, s.synoToken, false, true);
  }
  async getLyrics(id: string): Promise<string> {
    const extra: Record<string, string> = {};
    extra['id'] = id;
    try { return (await this.authed(LYRICS, 2, 'getlyrics', extra)).lyrics ?? ''; }
    catch (error) { return ''; }
  }
}
