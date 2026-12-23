import { asset } from '@kit.AssetStoreKit';
import { util } from '@kit.ArkTS';
import { BusinessError } from '@kit.BasicServicesKit';
import { StoredCredential } from '../protocol/Models';
import { decodeStoredCredential } from '../protocol/Parser';
import { normalizeServerUrl } from '../protocol/ServerUrl';

const CREDENTIAL_ALIAS: string = 'watchhomeass-cred-v1';
const ASSET_NOT_FOUND: number = 24000002;

export class CredentialStore {
  private static encode(value: string): Uint8Array {
    return new util.TextEncoder().encodeInto(value);
  }

  private static baseQuery(): asset.AssetMap {
    const attrs: asset.AssetMap = new Map();
    attrs.set(asset.Tag.ALIAS, CredentialStore.encode(CREDENTIAL_ALIAS));
    return attrs;
  }

  static async clear(): Promise<void> {
    try {
      await asset.remove(CredentialStore.baseQuery());
    } catch (error) {
      const code: number = (error as BusinessError).code ?? 0;
      if (code !== ASSET_NOT_FOUND) {
        throw new Error('清除安全凭据失败');
      }
    }
  }

  static async save(record: StoredCredential): Promise<void> {
    const normalized: StoredCredential = {
      serverUrl: normalizeServerUrl(record.serverUrl),
      gatewayId: record.gatewayId,
      deviceId: record.deviceId,
      deviceToken: record.deviceToken,
      expiresAt: record.expiresAt
    };
    const raw: string = JSON.stringify(normalized);
    if (decodeStoredCredential(raw, normalized.serverUrl) === null) {
      throw new Error('待保存凭据格式无效');
    }
    const bytes: Uint8Array = CredentialStore.encode(raw);
    if (bytes.length > 1024) {
      bytes.fill(0);
      throw new Error('凭据超出安全存储上限');
    }
    try {
      await CredentialStore.clear();
      const attrs: asset.AssetMap = CredentialStore.baseQuery();
      attrs.set(asset.Tag.SECRET, bytes);
      attrs.set(asset.Tag.ACCESSIBILITY, asset.Accessibility.DEVICE_FIRST_UNLOCKED);
      await asset.add(attrs);
    } finally {
      bytes.fill(0);
    }
  }

  static async load(expectedServerUrl?: string): Promise<StoredCredential | null> {
    const attrs: asset.AssetMap = CredentialStore.baseQuery();
    attrs.set(asset.Tag.RETURN_TYPE, asset.ReturnType.ALL);
    try {
      const rows = await asset.query(attrs);
      if (rows.length !== 1) {
        return null;
      }
      const secret = rows[0].get(asset.Tag.SECRET);
      if (!(secret instanceof Uint8Array)) {
        return null;
      }
      try {
        const raw: string = new util.TextDecoder().decodeWithStream(secret, { stream: false });
        return decodeStoredCredential(raw, expectedServerUrl);
      } finally {
        secret.fill(0);
      }
    } catch (error) {
      const code: number = (error as BusinessError).code ?? 0;
      if (code === ASSET_NOT_FOUND) {
        return null;
      }
      throw new Error('读取安全凭据失败');
    }
  }
}
