import { normalizeServer } from '../MusicSourceProvider';

/** DSM API discovery is public metadata; no account or session data is included. */
export const AUDIO_STATION_APIS: string[] = [
  'SYNO.API.Auth', 'SYNO.AudioStation.Info', 'SYNO.AudioStation.Folder',
  'SYNO.AudioStation.Song', 'SYNO.AudioStation.Stream', 'SYNO.AudioStation.Cover',
  'SYNO.AudioStation.Lyrics'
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
  return normalizeServer(server) + '/webapi/entry.cgi?api=SYNO.API.Info&version=1&method=query&query=' +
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
  return normalizeServer(server) + '/webapi/' + api.path;
}
export function readApi(response: DiscoveryResponse, name: string): DiscoveredApi {
  if (AUDIO_STATION_APIS.indexOf(name) < 0 || response.success !== true || response.data === undefined ||
    response.data[name] === undefined) {
    throw new Error('Required DSM API unavailable');
  }
  return response.data[name];
}
