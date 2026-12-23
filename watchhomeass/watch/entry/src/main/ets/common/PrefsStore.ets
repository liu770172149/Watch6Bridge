import { preferences } from '@kit.ArkData';
import { common } from '@kit.AbilityKit';
import { PendingOperation } from '../protocol/Models';
import { decodePendingOperation } from '../protocol/Parser';
import { isUuidV4 } from '../protocol/Uuid';
import { generateUuidV4 } from './CryptoRandom';

const PREFS_NAME: string = 'watchhomeass_prefs_v1';
const KEY_LAST_SERVER: string = 'last_server_url';
const KEY_CLIENT_ID: string = 'client_device_id';
const KEY_CLEAR_CREDENTIAL: string = 'credential_clear_pending';
const KEY_PENDING_OP: string = 'pending_operation';

export class PrefsStore {
  private static async open(ctx: common.Context): Promise<preferences.Preferences> {
    return await preferences.getPreferences(ctx, PREFS_NAME);
  }

  static async loadLastServerUrl(ctx: common.Context): Promise<string> {
    const prefs = await PrefsStore.open(ctx);
    const val = await prefs.get(KEY_LAST_SERVER, '') as string;
    return typeof val === 'string' ? val : '';
  }

  static async saveLastServerUrl(ctx: common.Context, serverUrl: string): Promise<void> {
    const prefs = await PrefsStore.open(ctx);
    await prefs.put(KEY_LAST_SERVER, serverUrl);
    await prefs.flush();
  }

  static async loadOrCreateClientDeviceId(ctx: common.Context): Promise<string> {
    const prefs = await PrefsStore.open(ctx);
    const existing = await prefs.get(KEY_CLIENT_ID, '') as string;
    if (typeof existing === 'string' && isUuidV4(existing)) {
      return existing;
    }
    const created: string = generateUuidV4();
    await prefs.put(KEY_CLIENT_ID, created);
    await prefs.flush();
    return created;
  }

  static async loadPendingOperation(ctx: common.Context): Promise<PendingOperation | null> {
    const prefs = await PrefsStore.open(ctx);
    const raw = await prefs.get(KEY_PENDING_OP, '') as string;
    if (typeof raw !== 'string') {
      throw new Error('未决记录类型无效');
    }
    if (raw.length === 0) {
      return null;
    }
    const decoded: PendingOperation | null = decodePendingOperation(raw);
    if (decoded === null) {
      throw new Error('未决记录损坏，需要人工核对');
    }
    return decoded;
  }

  static async savePendingOperation(ctx: common.Context, op: PendingOperation): Promise<void> {
    const prefs = await PrefsStore.open(ctx);
    await prefs.put(KEY_PENDING_OP, JSON.stringify(op));
    await prefs.flush();
  }

  static async loadCredentialClearPending(ctx: common.Context): Promise<boolean> {
    const prefs = await PrefsStore.open(ctx);
    return (await prefs.get(KEY_CLEAR_CREDENTIAL, false)) === true;
  }

  static async saveCredentialClearPending(ctx: common.Context, pending: boolean): Promise<void> {
    const prefs = await PrefsStore.open(ctx);
    await prefs.put(KEY_CLEAR_CREDENTIAL, pending);
    await prefs.flush();
  }

  static async clearPendingOperation(ctx: common.Context): Promise<void> {
    const prefs = await PrefsStore.open(ctx);
    await prefs.delete(KEY_PENDING_OP);
    await prefs.flush();
  }
}
