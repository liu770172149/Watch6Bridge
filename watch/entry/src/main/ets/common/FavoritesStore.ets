import { preferences } from '@kit.ArkData';
import { CtxHolder } from './CtxHolder';

export const FAVORITES_ID: string = 'local:favorites';
const STORE: string = 'watch6bridge_favorites';
const LIMIT: number = 500;

export interface FavoriteTrack {
  id: string;
  name: string;
  artist: string;
  durationMs: number;
}

function clean(track: FavoriteTrack): FavoriteTrack | null {
  if (!track || typeof track.id !== 'string' || track.id.length === 0 || track.id.length > 512 ||
      /^(?:https?:|local:|as:)/i.test(track.id) || /[?&#=\s]/.test(track.id)) { return null; }
  return {
    id: track.id, name: typeof track.name === 'string' ? track.name.slice(0, 256) : '',
    artist: typeof track.artist === 'string' ? track.artist.slice(0, 256) : '',
    durationMs: Number.isFinite(track.durationMs) && track.durationMs > 0 ? Math.round(track.durationMs) : 0
  };
}

export class FavoritesStore {
  private static chain: Promise<void> = Promise.resolve();

  private static key(source: string, server: string, user: string): string {
    if ((source !== 'jellyfin' && source !== 'audio_station') || server.length === 0 || user.length === 0 ||
        /[?#]/.test(server) || /^https?:\/\/[^/]*@/i.test(server)) { throw new Error('收藏需要有效登录'); }
    return JSON.stringify([source, server, user]);
  }

  private static async entries(prefs: preferences.Preferences, key: string): Promise<FavoriteTrack[]> {
    const raw = await prefs.get(key, '') as string;
    if (raw.length === 0) { return []; }
    const decoded = JSON.parse(raw) as FavoriteTrack[];
    if (!Array.isArray(decoded)) { throw new Error('收藏记录无效'); }
    const out: FavoriteTrack[] = [];
    for (const row of decoded.slice(0, LIMIT)) {
      const track = clean(row);
      if (track !== null) { out.push(track); }
    }
    return out;
  }

  static async list(source: string, server: string, user: string): Promise<FavoriteTrack[]> {
    const ctx = CtxHolder.ctx;
    if (ctx === null || user.length === 0) { return []; }
    const key = FavoritesStore.key(source, server, user);
    await FavoritesStore.chain;
    const prefs = await preferences.getPreferences(ctx, STORE);
    return FavoritesStore.entries(prefs, key);
  }

  static async isFavorite(source: string, server: string, user: string, id: string): Promise<boolean> {
    const rows = await FavoritesStore.list(source, server, user);
    return rows.some((row: FavoriteTrack): boolean => row.id === id);
  }

  static async toggle(source: string, server: string, user: string, raw: FavoriteTrack): Promise<boolean> {
    const ctx = CtxHolder.ctx;
    const track = clean(raw);
    if (ctx === null || track === null) { throw new Error('无法收藏此歌曲'); }
    const key = FavoritesStore.key(source, server, user);
    let added: boolean = false;
    const write = FavoritesStore.chain.then(async (): Promise<void> => {
      const prefs = await preferences.getPreferences(ctx, STORE);
      const rows = await FavoritesStore.entries(prefs, key);
      const index = rows.findIndex((row: FavoriteTrack): boolean => row.id === track.id);
      if (index >= 0) { rows.splice(index, 1); }
      else {
        if (rows.length >= LIMIT) { throw new Error('收藏已满（500 首）'); }
        rows.unshift(track);
        added = true;
      }
      await prefs.put(key, JSON.stringify(rows));
      await prefs.flush();
    });
    FavoritesStore.chain = write.catch((): void => {});
    await write;
    const version: number = AppStorage.get<number>('favoritesVersion') ?? 0;
    AppStorage.setOrCreate('favoritesVersion', version + 1);
    return added;
  }
}
