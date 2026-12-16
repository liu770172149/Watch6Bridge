/** Persist metadata only, bound to a server and authenticated Jellyfin user. */
interface StoredTrack {
  id: string;
  name: string;
  artist: string;
  url?: string;
  durationMs: number;
}
interface QueueData {
  path: string[];
  queue: StoredTrack[];
  index: number;
}
interface OwnedQueue {
  server: string;
  user: string;
  payload: string;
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
      tracks.push({ id: t.id, name: t.name, artist: t.artist, url: '',
        durationMs: Number.isFinite(t.durationMs) && t.durationMs > 0 ? t.durationMs : 0 });
    }
    if (tracks.length === 0 || q.index < 0 || q.index >= tracks.length) { return ''; }
    const path: string[] = [];
    for (const id of q.path) { if (typeof id !== 'string') { return ''; } path.push(id); }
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
