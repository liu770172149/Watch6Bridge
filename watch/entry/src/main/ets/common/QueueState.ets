import { QueuePageCursor } from './QueuePage';

/** Persist metadata only, bound to a server and authenticated Jellyfin user. */
interface StoredTrack {
  id: string;
  occurrence?: string;
  name: string;
  artist: string;
  url?: string;
  durationMs: number;
}
interface QueueData {
  path: string[];
  queue: StoredTrack[];
  index: number;
  positionMs?: number;
  nextPage?: QueuePageCursor;
}
interface OwnedQueue {
  server: string;
  user: string;
  payload: string;
}
export function boundedPosition(position: number, duration: number): number {
  if (!Number.isFinite(position) || position < 0) { return 0; }
  const ms: number = Math.floor(position);
  return duration > 0 ? Math.min(ms, duration) : Math.min(ms, 86400000);
}
export function sanitizeQueue(raw: string): string {
  try {
    const q = JSON.parse(raw) as QueueData;
    if (!Array.isArray(q.path) || !Array.isArray(q.queue) || !Number.isInteger(q.index)) { return ''; }
    const tracks: StoredTrack[] = [];
    for (const t of q.queue) {
      if (typeof t.id !== 'string' || t.id.length === 0 || typeof t.name !== 'string' || typeof t.artist !== 'string') {
        return '';
      }
      const track: StoredTrack = { id: t.id, name: t.name, artist: t.artist, url: '',
        durationMs: Number.isFinite(t.durationMs) && t.durationMs > 0 ? t.durationMs : 0 };
      if (typeof t.occurrence === 'string' && t.occurrence.length <= 1024 &&
        /^as:occ:(?:0|[1-9][0-9]*):(?:[A-Za-z0-9_.!~*'()-]|%[0-9A-F]{2})+$/.test(t.occurrence)) {
        track.occurrence = t.occurrence;
      }
      tracks.push(track);
    }
    if (tracks.length === 0 || q.index < 0 || q.index >= tracks.length) { return ''; }
    const path: string[] = [];
    for (const id of q.path) { if (typeof id !== 'string') { return ''; } path.push(id); }
    const position: number = boundedPosition(q.positionMs ?? 0, tracks[q.index].durationMs);
    const page = q.nextPage;
    if (page !== undefined && page !== null && typeof page.id === 'string' &&
      page.id.startsWith('as:page:') && page.id.length <= 1024 &&
      typeof page.sortKey === 'string' && page.sortKey.length <= 48 && typeof page.ascending === 'boolean') {
      const cursor: QueuePageCursor = { id: page.id, sortKey: page.sortKey, ascending: page.ascending };
      return JSON.stringify({ path: path, queue: tracks, index: q.index, positionMs: position, nextPage: cursor });
    }
    if (position > 0) { return JSON.stringify({ path: path, queue: tracks, index: q.index, positionMs: position }); }
    return JSON.stringify({ path: path, queue: tracks, index: q.index });
  } catch (error) { return ''; }
}
export function wrapQueue(server: string, user: string, raw: string): string {
  if (server.length === 0 || user.length === 0) { return ''; }
  const payload: string = sanitizeQueue(raw);
  if (payload.length === 0) { return ''; }
  const result: OwnedQueue = { server: server, user: user, payload: payload };
  return JSON.stringify(result);
}
export function unwrapQueue(server: string, user: string, raw: string): string {
  if (server.length === 0 || user.length === 0 || raw.length === 0) { return ''; }
  try {
    const value = JSON.parse(raw) as OwnedQueue;
    if (value.server !== server || value.user !== user || typeof value.payload !== 'string') { return ''; }
    return sanitizeQueue(value.payload);
  } catch (error) { return ''; }
}
