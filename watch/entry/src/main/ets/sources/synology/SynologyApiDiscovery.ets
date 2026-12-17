import { normalizeServer } from '../MusicSourceProvider';

/** Plain HTTP is opt-in for literal, canonical RFC 1918 IPv4 addresses only. */
export function normalizeSynologyServer(input: string): string {
  const value: string = input.trim();
  if (!value.startsWith('http://')) { return normalizeServer(value); }
  const match: RegExpMatchArray | null = value.match(/^http:\/\/([0-9]{1,3}(?:\.[0-9]{1,3}){3})(?::([1-9][0-9]{0,4}))?\/?$/);
  if (match === null || Number(match[2] || '80') > 65535) { throw new Error('Invalid LAN address'); }
  const parts: string[] = match[1].split('.');
  for (const part of parts) {
    if (Number(part) > 255 || String(Number(part)) !== part) { throw new Error('Invalid IPv4'); }
  }
  const second: number = Number(parts[1]);
  if (parts[0] !== '10' && !(parts[0] === '192' && second === 168) &&
    !(parts[0] === '172' && second >= 16 && second <= 31)) {
    throw new Error('Private IPv4 required');
  }
  return value.replace(/\/$/, '');
}

/** DSM API discovery is public metadata; no account or session data is included. */
export const AUDIO_STATION_APIS: string[] = [
  'SYNO.API.Auth', 'SYNO.AudioStation.Info', 'SYNO.AudioStation.Folder',
  'SYNO.AudioStation.Song', 'SYNO.AudioStation.Stream', 'SYNO.AudioStation.Cover',
  'SYNO.AudioStation.Lyrics', 'SYNO.AudioStation.Playlist', 'SYNO.AudioStation.Album', 'SYNO.AudioStation.Artist'
];

export interface DiscoveredApi {
  path: string;
  minVersion: number;
  maxVersion: number;
  requestFormat?: string;
}
export interface DiscoveryResponse {
  success: boolean;
  data?: Record<string, DiscoveredApi>;
}
export function discoveryUrl(server: string): string {
  return normalizeSynologyServer(server) + '/webapi/entry.cgi?api=SYNO.API.Info&version=1&method=query&query=' +
    encodeURIComponent(AUDIO_STATION_APIS.join(','));
}
/** Restrict discovered paths to relative CGI paths on the configured NAS. */
export function apiUrl(server: string, api: DiscoveredApi, version: number): string {
  if (!/^(?:[A-Za-z0-9_-]+\/)*[A-Za-z0-9_.-]+\.cgi$/.test(api.path) || api.path.split('/').some((segment: string): boolean => segment === '.' || segment === '..') ||
    !Number.isInteger(version) || version < 1 ||
    !Number.isInteger(api.minVersion) || !Number.isInteger(api.maxVersion) ||
    version < api.minVersion || version > api.maxVersion) {
    throw new Error('Unsupported API path or version');
  }
  return normalizeSynologyServer(server) + '/webapi/' + api.path;
}
export function readApi(response: DiscoveryResponse, name: string): DiscoveredApi {
  if (AUDIO_STATION_APIS.indexOf(name) < 0 || response.success !== true || response.data === undefined ||
    response.data[name] === undefined) {
    throw new Error('Required DSM API unavailable');
  }
  return response.data[name];
}
