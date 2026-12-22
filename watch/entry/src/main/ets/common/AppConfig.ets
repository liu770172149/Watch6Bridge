/**
 * 本地持久化（preferences）：服务器地址与非机密设置；会话只在系统资产库、
 * 排序方式、播放状态（队列+下标+浏览路径，用于重启恢复续播与层级定位）。
 */

import { preferences } from '@kit.ArkData';
import { common } from '@kit.AbilityKit';
import { deviceInfo } from '@kit.BasicServicesKit';
import { sanitizeQueue, wrapQueue, unwrapQueue } from './QueueState';

function storeName(): string {
  return AppStorage.get<string>('musicSource') === 'audio_station' ? 'watch6bridge_synology_config' : 'watch6bridge_jellyfin_config';
}
const KEY_SERVER_URL: string = 'server_url';
const KEY_ACCESS_TOKEN: string = 'access_token';
const KEY_USER_ID: string = 'user_id';
const KEY_USER_NAME: string = 'user_name';
const KEY_SORT_KEY: string = 'sort_key';
const KEY_SORT_ASC: string = 'sort_asc';
const KEY_BITRATE: string = 'max_bitrate';
const KEY_CODEC: string = 'audio_codec';
const KEY_DEVICE_ID: string = 'device_id';
const KEY_REMEMBER_SESSION: string = 'remember_session_enabled';
const KEY_PLAY_STATE: string = 'play_state';

export class AppConfig {
  private static queueWrites: Promise<void> = Promise.resolve();
  private static memoryQueue: string = '';
  private static memorySession: string = '';
/** 读取全部配置项（服务器/令牌/用户） */
  static async load(ctx: common.Context): Promise<Record<string, string>> {
    const prefs = await preferences.getPreferences(ctx, storeName());
    const out: Record<string, string> = {};
    out[KEY_SERVER_URL] = await prefs.get(KEY_SERVER_URL, '') as string;
    out[KEY_ACCESS_TOKEN] = '';
    out[KEY_USER_ID] = '';
    out[KEY_USER_NAME] = '';
    await prefs.delete(KEY_ACCESS_TOKEN);
    await prefs.delete(KEY_USER_ID);
    await prefs.delete(KEY_USER_NAME);
    await prefs.flush();
    return out;
  }

/** 保存服务器地址（配置成功时） */
  static async saveServer(ctx: common.Context, serverUrl: string): Promise<void> {
    const prefs = await preferences.getPreferences(ctx, storeName());
    await prefs.put(KEY_SERVER_URL, serverUrl);
    await prefs.flush();
  }

  static async remembered(ctx: common.Context): Promise<boolean> {
    const prefs = await preferences.getPreferences(ctx, storeName());
    return (await prefs.get(KEY_REMEMBER_SESSION, false)) === true;
  }

  static async setRemembered(ctx: common.Context, enabled: boolean): Promise<void> {
    const prefs = await preferences.getPreferences(ctx, storeName());
    await prefs.put(KEY_REMEMBER_SESSION, enabled);
    await prefs.flush();
  }

/** 持久化排序方式（重启保留） */
  static async saveSort(ctx: common.Context, sortKey: string, sortAsc: boolean): Promise<void> {
    const prefs = await preferences.getPreferences(ctx, storeName());
    await prefs.put(KEY_SORT_KEY, sortKey);
    await prefs.put(KEY_SORT_ASC, sortAsc ? '1' : '0');
    await prefs.flush();
  }

  static async loadSort(ctx: common.Context): Promise<Record<string, string>> {
    const prefs = await preferences.getPreferences(ctx, storeName());
    const out: Record<string, string> = {};
    out[KEY_SORT_KEY] = await prefs.get(KEY_SORT_KEY, '') as string;
    out[KEY_SORT_ASC] = await prefs.get(KEY_SORT_ASC, '1') as string;
    return out;
  }

/** 持久化播放码率（服务器转码上限，弱网/蜂窝环境可手动调低省流量省电） */
  static async saveBitrate(ctx: common.Context, maxBitrate: number): Promise<void> {
    const prefs = await preferences.getPreferences(ctx, storeName());
    await prefs.put(KEY_BITRATE, `${maxBitrate}`);
    await prefs.flush();
  }

  static async loadBitrate(ctx: common.Context): Promise<number> {
    const prefs = await preferences.getPreferences(ctx, storeName());
    const raw: string = await prefs.get(KEY_BITRATE, '128000') as string;
    const n: number = Number(raw);
    return Number.isFinite(n) && n >= 32000 && n <= 320000 ? n : 128000;
  }

  /** 持久化转码格式（mp3 / aac） */
  static async saveCodec(ctx: common.Context, codec: string): Promise<void> {
    const prefs = await preferences.getPreferences(ctx, storeName());
    await prefs.put(KEY_CODEC, codec);
    await prefs.flush();
  }

  static async loadCodec(ctx: common.Context): Promise<string> {
    const prefs = await preferences.getPreferences(ctx, storeName());
    const raw: string = await prefs.get(KEY_CODEC, AppStorage.get<string>('musicSource') === 'audio_station' ? 'raw' : 'mp3') as string;
    if (raw === 'aac' || raw === 'raw') {
      return raw;
    }
    return 'mp3';
  }

  /** 读取或生成本机 DeviceId：Jellyfin 对新登录会吊销同 DeviceId 旧会话的 token，必须每台设备唯一。
   * 优先使用系统 ODID（开放设备标识符）：同一应用在同一设备上卸载重装保持不变，
   * 避免重装后在 Jellyfin 里变成新设备；取不到时退化为随机持久化 */
  static async loadDeviceId(ctx: common.Context): Promise<string> {
    const prefs = await preferences.getPreferences(ctx, storeName());
    const odid: string = deviceInfo.ODID;
    if (odid.length > 0) {
      const id: string = `wrist-${odid}`;
      await prefs.put(KEY_DEVICE_ID, id);
      await prefs.flush();
      return id;
    }
    const raw: string = await prefs.get(KEY_DEVICE_ID, '') as string;
    if (raw.length > 0) {
      return raw;
    }
    const rand: number = Math.floor(Math.random() * 0xFFFFFFFF);
    const id: string = `wrist-${Date.now().toString(16)}-${rand.toString(16)}`;
    await prefs.put(KEY_DEVICE_ID, id);
    await prefs.flush();
    return id;
  }

/** 持久化播放状态：JSON 字符串含 浏览路径 path / 播放队列 queue / 下标 index，用于重启恢复续播与层级定位 */
  static async savePlayState(ctx: common.Context, json: string, strict: boolean = false): Promise<void> {
    const name: string = storeName();
    const token: string = AppStorage.get<string>('accessToken') ?? '';
    const server: string = AppStorage.get<string>('serverUrl') ?? '';
    const user: string = AppStorage.get<string>('userId') ?? '';
    if (token.length === 0) { return; }
    const payload: string = sanitizeQueue(json);
    if (name === 'watch6bridge_synology_config') {
      AppConfig.memorySession = token;
      AppConfig.memoryQueue = payload;
      if (AppStorage.get<boolean>('savedLogin') !== true || !server.startsWith('https://')) { return; }
    }
    const wrapped: string = wrapQueue(server, user, payload);
    const write = AppConfig.queueWrites.then(async (): Promise<void> => {
      if (token !== AppStorage.get<string>('accessToken') || name !== storeName()) { return; }
      const prefs = await preferences.getPreferences(ctx, name);
      if (token !== AppStorage.get<string>('accessToken') || name !== storeName()) { return; }
      await prefs.put(KEY_PLAY_STATE, wrapped);
      await prefs.flush();
    });
    AppConfig.queueWrites = write.catch((): void => {});
    await (strict ? write : AppConfig.queueWrites);
  }

  static async loadPlayState(ctx: common.Context): Promise<string> {
    const name: string = storeName();
    const token: string = AppStorage.get<string>('accessToken') ?? '';
    const server: string = AppStorage.get<string>('serverUrl') ?? '';
    const user: string = AppStorage.get<string>('userId') ?? '';
    if (token.length === 0) { return ''; }
    if (name === 'watch6bridge_synology_config') {
      if (AppConfig.memorySession === token) { return AppConfig.memoryQueue; }
      if (AppStorage.get<boolean>('savedLogin') !== true || !server.startsWith('https://')) { return ''; }
    }
    await AppConfig.queueWrites;
    const prefs = await preferences.getPreferences(ctx, name);
    const raw: string = await prefs.get(KEY_PLAY_STATE, '') as string;
    if (token !== AppStorage.get<string>('accessToken') || name !== storeName()) { return ''; }
    return unwrapQueue(server, user, raw);
  }

/** 退出登录：清凭证但保留服务器地址 */
  static async clearAuth(ctx: common.Context): Promise<void> {
    const name: string = storeName();
    AppConfig.memorySession = '';
    AppConfig.memoryQueue = '';
    await AppConfig.queueWrites;
    const prefs = await preferences.getPreferences(ctx, name);
    await prefs.delete(KEY_PLAY_STATE);
    await prefs.delete(KEY_REMEMBER_SESSION);
    await prefs.delete(KEY_ACCESS_TOKEN);
    await prefs.delete(KEY_USER_ID);
    await prefs.delete(KEY_USER_NAME);
    await prefs.flush();
  }

/** 更换服务器：全部配置清空（含播放状态） */
  static async clearAll(ctx: common.Context): Promise<void> {
    const prefs = await preferences.getPreferences(ctx, storeName());
    await prefs.clear();
    await prefs.flush();
  }
}
