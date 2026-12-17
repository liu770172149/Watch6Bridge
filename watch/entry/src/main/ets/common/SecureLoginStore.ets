import { asset } from '@kit.AssetStoreKit';
import { util } from '@kit.ArkTS';
import { BusinessError } from '@kit.BasicServicesKit';
import { SavedLoginData, decodeSavedLogin } from './SavedLoginPolicy';

/** OS-encrypted per-source slots. The alias contains no identifier or secret. */
export class SecureLoginStore {
  private static encode(value: string): Uint8Array {
    return new util.TextEncoder().encodeInto(value);
  }

  private static alias(source: string): asset.AssetMap {
    if (source !== 'jellyfin' && source !== 'audio_station') { throw new Error('Unrecognized source'); }
    const attrs: asset.AssetMap = new Map();
    attrs.set(asset.Tag.ALIAS, SecureLoginStore.encode('watch6bridge-session-v1-' + source));
    return attrs;
  }

  static async clear(source: string): Promise<void> {
    try { await asset.remove(SecureLoginStore.alias(source)); }
    catch (error) {
      const code: number = (error as BusinessError).code ?? 0;
      if (code !== 24000002) { throw new Error('Secure storage clear failed'); }
    }
  }

  static async save(record: SavedLoginData): Promise<void> {
    const raw: string = JSON.stringify(record);
    const bytes: Uint8Array = SecureLoginStore.encode(raw);
    if (bytes.length > 1024 || decodeSavedLogin(raw, record.source, record.server) === null) {
      throw new Error('Unsupported saved session');
    }
    try {
      await SecureLoginStore.clear(record.source);
      const attrs: asset.AssetMap = SecureLoginStore.alias(record.source);
      attrs.set(asset.Tag.SECRET, bytes);
      attrs.set(asset.Tag.ACCESSIBILITY, asset.Accessibility.DEVICE_FIRST_UNLOCKED);
      await asset.add(attrs);
    } finally { bytes.fill(0); }
  }

  static async load(source: string, server: string): Promise<SavedLoginData | null> {
    if (!server.startsWith('https://')) { return null; }
    const attrs: asset.AssetMap = SecureLoginStore.alias(source);
    attrs.set(asset.Tag.RETURN_TYPE, asset.ReturnType.ALL);
    try {
      const rows = await asset.query(attrs);
      if (rows.length !== 1) { return null; }
      const secret = rows[0].get(asset.Tag.SECRET);
      if (!(secret instanceof Uint8Array)) { return null; }
      try {
        const raw: string = new util.TextDecoder().decodeWithStream(secret, { stream: false });
        return decodeSavedLogin(raw, source, server);
      } finally { secret.fill(0); }
    } catch (error) {
      if ((error as BusinessError).code === 24000002) { return null; }
      throw new Error('Secure storage read failed');
    }
  }
}
