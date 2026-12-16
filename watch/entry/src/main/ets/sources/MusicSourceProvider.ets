export enum MusicSourceType {
  JELLYFIN = 'jellyfin',
  AUDIO_STATION = 'audio_station',
  NAVIDROME = 'navidrome'
}
export interface StreamOptions {
  serverUrl: string;
  trackId: string;
  bitrate: number;
  codec: string;
  resumeMs: number;
  serverOffset: boolean;
}
export interface StreamRequest {
  url: string;
  headers: Record<string, string>;
  offsetMs: number;
}
export interface MusicSourceProvider {
  readonly type: MusicSourceType;
  stream(options: StreamOptions, authHeader: string): StreamRequest;
}
/** HTTPS only; reject userinfo, query, fragments and dot path segments. */
export function normalizeServer(input: string): string {
  const value: string = input.trim().replace(/\/+$/, '');
  if (!/^https:\/\/(?:\[[0-9A-Fa-f:]+\]|[A-Za-z0-9.-]+)(?::[0-9]{1,5})?(?:\/[A-Za-z0-9._~-]+)*$/.test(value)) {
    throw new Error('HTTPS server address required');
  }
  if (value.split('/').some((part: string): boolean => part === '.' || part === '..')) {
    throw new Error('Invalid server path');
  }
  return value;
}
