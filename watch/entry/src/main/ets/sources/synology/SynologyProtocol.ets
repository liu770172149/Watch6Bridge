import { apiUrl, DiscoveredApi } from './SynologyApiDiscovery';
import { StreamRequest } from '../MusicSourceProvider';

export interface SynoTag { artist?: string; album_artist?: string; }
export interface SynoAudio { duration?: number; }
export interface SynoAdditional { song_tag?: SynoTag; song_audio?: SynoAudio; song_id?: string; }
export const PLAYLIST_API: string = 'SYNO.AudioStation.Playlist';
export const ALBUM_API: string = 'SYNO.AudioStation.Album';
export const ARTIST_API: string = 'SYNO.AudioStation.Artist';
export const SONG_API: string = 'SYNO.AudioStation.Song';
export const FOLDER_API: string = 'SYNO.AudioStation.Folder';

export interface SynoPlaylist {
  id?: string;
  name?: string;
  songs?: SynoItem[];
  songs_offset?: number;
  songs_total?: number;
  song_count?: number;
  additional?: SynoPlaylistSongs;
}
export interface SynoPlaylistSongs {
  songs?: SynoItem[];
}
export interface SynoAlbum { name?: string; album_artist?: string; display_artist?: string; }
export interface SynoArtist { name?: string; }
export interface SynoItem {
  id?: string;
  title?: string;
  type?: string;
  additional?: SynoAdditional;
}
export interface CatalogItem {
  id: string;
  occurrence?: string;
  name: string;
  type: string;
  artistNames: string;
  runTimeTicks: number;
}
export interface CatalogPage {
  parent: string;
  offset: number;
}
export interface SynoError { code?: number; }
export interface SynoData {
  sid?: string;
  synotoken?: string;
  version_string?: string;
  transcode_capability?: string[];
  items?: SynoItem[];
  songs?: SynoItem[];
  playlists?: SynoPlaylist[];
  albums?: SynoAlbum[];
  artists?: SynoArtist[];
  songs_offset?: number;
  songs_total?: number;
  total?: number;
  offset?: number;
  lyrics?: string;
}
export interface SynoResponse {
  success: boolean;
  data?: SynoData;
  error?: SynoError;
}

export function versionFor(api: DiscoveredApi, wanted: number): number {
  if (!Number.isInteger(api.minVersion) || !Number.isInteger(api.maxVersion) ||
      api.minVersion < 1 || api.maxVersion < api.minVersion || wanted < api.minVersion) {
    throw new Error('DSM API version unsupported');
  }
  return Math.min(wanted, api.maxVersion);
}
export function encodeParams(params: Record<string, string>): string {
  const out: string[] = [];
  for (const key of Object.keys(params)) {
    out.push(encodeURIComponent(key) + '=' + encodeURIComponent(params[key]));
  }
  return out.join('&');
}
export function requestParams(name: string, api: DiscoveredApi, version: number, method: string,
  extra: Record<string, string>): Record<string, string> {
  const out: Record<string, string> = {};
  out['api'] = name;
  out['version'] = String(version);
  out['method'] = method;
  for (const key of Object.keys(extra)) {
    if (key === 'api' || key === 'version' || key === 'method') { throw new Error('Reserved DSM parameter'); }
    out[key] = api.requestFormat === 'JSON' && key !== '_sid' && key !== 'SynoToken' ?
      JSON.stringify(extra[key]) : extra[key];
  }
  return out;
}
export function expiredCode(code: number): boolean {
  return code === 106 || code === 107 || code === 119;
}
export function errorText(code: number): string {
  if (code === 403) { return 'DSM 需要二次验证，请输入验证码'; }
  if (code === 404) { return 'DSM 验证码错误'; }
  if (code === 400) { return 'DSM 用户名或密码错误'; }
  if (code === 401 || code === 402 || code === 105) { return 'DSM 账号或应用权限不足'; }
  if (expiredCode(code)) { return 'DSM 会话失效，请重新登录'; }
  return 'DSM 请求失败（' + code + '）';
}
export function mapItem(item: SynoItem, songList: boolean = false): CatalogItem | null {
  if (item === null || typeof item !== 'object') { return null; }
  const folder: boolean = !songList && item.type === 'folder';
  const song: boolean = item.type === 'file' || (songList && item.type === undefined);
  const id: string = folder ? (item.id ?? '') : (item.additional?.song_id ?? item.id ?? '');
  if (typeof id !== 'string' || id.length === 0 || id.startsWith('as:') || (!folder && !song)) {
    return null;
  }
  const seconds: number = item.additional?.song_audio?.duration ?? 0;
  return { id: id, name: typeof item.title === 'string' ? item.title : id, type: folder ? 'Folder' : 'Audio',
    artistNames: item.additional?.song_tag?.artist ?? item.additional?.song_tag?.album_artist ?? '',
    runTimeTicks: Number.isFinite(seconds) && seconds > 0 ? Math.round(seconds * 10000000) : 0 };
}
export function catalogRows(data: SynoData, songs: boolean): SynoItem[] {
  const rows: SynoItem[] | undefined = songs ? (data.songs ?? data.items) : data.items;
  if (!Array.isArray(rows)) { throw new Error('DSM catalog response invalid'); }
  return rows;
}
export function catalogNext(data: SynoData, requested: number, count: number, limit: number): number {
  if (data.offset !== undefined && data.offset !== requested) { throw new Error('DSM pagination offset mismatch'); }
  if (count < 0 || count > limit) { throw new Error('DSM pagination size invalid'); }
  const next: number = requested + count;
  if (count === 0) { return -1; }
  if (typeof data.total === 'number' && Number.isFinite(data.total)) { return next < data.total ? next : -1; }
  return count === limit ? next : -1;
}
export interface CatalogRequest {
  api: string;
  version: number;
  method: string;
  params: Record<string, string>;
  songs: boolean;
}

export function catalogRequest(page: CatalogPage, limit: number, sortBy: string, ascending: boolean): CatalogRequest {
  const parent = page.parent;
  const params: Record<string, string> = {};
  params['library'] = 'all';
  params['offset'] = String(page.offset);
  params['limit'] = String(limit);
  params['sort_direction'] = ascending ? 'ASC' : 'DESC';
  if (parent === 'as:playlists') {
    return { api: PLAYLIST_API, version: 2, method: 'list', params: params, songs: false };
  }
  if (parent === 'as:albums' || parent === 'as:artists') {
    params['sort_by'] = parent === 'as:albums' && sortBy === 'AlbumArtist' ? 'display_artist' : 'name';
    return { api: parent === 'as:albums' ? ALBUM_API : ARTIST_API, version: parent === 'as:albums' ? 3 : 4,
      method: 'list', params: params, songs: false };
  }
  if (parent.startsWith('as:playlist:')) {
    const id = decodeURIComponent(parent.slice('as:playlist:'.length));
    if (id.length === 0) { throw new Error('Invalid playlist'); }
    params['id'] = id;
    params['additional'] = 'songs_song_tag,songs_song_audio';
    params['sort_direction'] = 'ASC';
    return { api: PLAYLIST_API, version: 2, method: 'getinfo', params: params, songs: true };
  }
  const album = parent.startsWith('as:album:');
  const artist = parent.startsWith('as:artist:');
  const songs = parent === 'as:songs' || album || artist;
  if (album) {
    const pair = parent.slice('as:album:'.length).split('|');
    if (pair.length !== 2 || pair[0].length === 0) { throw new Error('Invalid album'); }
    params['album'] = decodeURIComponent(pair[0]);
    params['album_artist'] = decodeURIComponent(pair[1]);
  } else if (artist) {
    const name = decodeURIComponent(parent.slice('as:artist:'.length));
    if (name.length === 0) { throw new Error('Invalid artist'); }
    params['artist'] = name;
  } else if (parent !== 'as:folders' && !songs) {
    if (parent.startsWith('as:')) { throw new Error('Unknown catalog folder'); }
    params['id'] = parent;
  }
  params['additional'] = 'song_tag,song_audio';
  params['sort_by'] = songs && sortBy === 'AlbumArtist' ? 'artist' : 'title';
  return { api: songs ? SONG_API : FOLDER_API, version: songs ? 3 : 2, method: 'list', params: params, songs: songs };
}

function catalogFolder(id: string, name: string, artist: string = ''): CatalogItem {
  return { id: id, name: name, type: 'Folder', artistNames: artist, runTimeTicks: 0 };
}

export interface MappedCatalog {
  items: CatalogItem[];
  next: number;
}

export function mapCatalog(data: SynoData, request: CatalogRequest, page: CatalogPage, limit: number): MappedCatalog {
  const out: CatalogItem[] = [];
  const seen: Set<string> = new Set<string>();
  let count: number = 0;
  let bounds: SynoData = data;
  const ordered: boolean = request.api === PLAYLIST_API && request.songs;
  if (request.api === PLAYLIST_API && !request.songs) {
    const rows = data.playlists;
    if (!Array.isArray(rows)) { throw new Error('DSM playlists response invalid'); }
    count = rows.length;
    for (const row of rows) {
      if (row && typeof row.id === 'string' && row.id.length > 0) {
        out.push(catalogFolder('as:playlist:' + encodeURIComponent(row.id), row.name || row.id));
      }
    }
  } else if (request.api === ALBUM_API) {
    const rows = data.albums;
    if (!Array.isArray(rows)) { throw new Error('DSM albums response invalid'); }
    count = rows.length;
    for (const row of rows) {
      if (row && typeof row.name === 'string' && row.name.length > 0) {
        const artist = row.album_artist ?? '';
        out.push(catalogFolder('as:album:' + encodeURIComponent(row.name) + '|' + encodeURIComponent(artist),
          row.name, row.display_artist || artist));
      }
    }
  } else if (request.api === ARTIST_API) {
    const rows = data.artists;
    if (!Array.isArray(rows)) { throw new Error('DSM artists response invalid'); }
    count = rows.length;
    for (const row of rows) {
      if (row && typeof row.name === 'string' && row.name.length > 0) {
        out.push(catalogFolder('as:artist:' + encodeURIComponent(row.name), row.name));
      }
    }
  } else {
    let rows: SynoItem[];
    if (request.api === PLAYLIST_API && request.songs) {
      const playlist = data.playlists?.find((entry: SynoPlaylist): boolean => entry?.id === request.params['id']) ??
        (data.playlists?.length === 1 && !data.playlists[0].id ? data.playlists[0] : undefined);
      const nested = playlist?.songs ?? playlist?.additional?.songs;
      if (Array.isArray(nested)) {
        rows = nested;
        bounds = { offset: playlist?.songs_offset ?? data.songs_offset,
          total: playlist?.songs_total ?? playlist?.song_count ?? data.songs_total };
      } else {
        rows = catalogRows(data, true);
        bounds = { offset: data.songs_offset ?? data.offset, total: data.songs_total ?? data.total };
      }
    } else {
      rows = catalogRows(data, request.songs);
    }
    count = rows.length;
    for (let i: number = 0; i < rows.length; i++) {
      const item = mapItem(rows[i], request.songs);
      if (item !== null) {
        if (ordered) { item.occurrence = 'as:occ:' + (page.offset + i) + ':' + encodeURIComponent(request.params['id']); }
        out.push(item);
      }
    }
  }
  if (ordered) { return { items: out, next: catalogNext(bounds, page.offset, count, limit) }; }
  const unique: CatalogItem[] = [];
  for (const item of out) {
    if (!seen.has(item.id)) {
      seen.add(item.id);
      unique.push(item);
    }
  }
  return { items: unique, next: catalogNext(bounds, page.offset, count, limit) };
}

export function pageTarget(id: string): CatalogPage {
  if (!id.startsWith('as:page:')) { return { parent: id, offset: 0 }; }
  const start: number = 'as:page:'.length;
  const sep: number = id.indexOf(':', start);
  if (sep < 0) { throw new Error('Invalid catalog page'); }
  const offset: number = Number(id.slice(start, sep));
  if (!Number.isSafeInteger(offset) || offset < 1) { throw new Error('Invalid catalog offset'); }
  return { parent: decodeURIComponent(id.slice(sep + 1)), offset: offset };
}
export function nextPageId(parent: string, offset: number): string {
  return 'as:page:' + offset + ':' + encodeURIComponent(parent);
}
export function sessionHeaders(sid: string, token: string): Record<string, string> {
  if (!/^[A-Za-z0-9._~+%=\/-]+$/.test(sid) || !/^[A-Za-z0-9._~+%=\/-]*$/.test(token)) {
    throw new Error('Invalid session header');
  }
  const headers: Record<string, string> = {};
  headers['Cookie'] = 'id=' + sid;
  if (token.length > 0) { headers['X-SYNO-TOKEN'] = token; }
  return headers;
}

export function loginMessage(message: string): string {
  const safe: string[] = [errorText(400), errorText(401), errorText(403), errorText(404),
    'DSM 连接失败，请检查网络', '已登录，Audio Station 拒绝访问（105）',
    '已登录，读取 Audio Station 信息失败'];
  return safe.includes(message) ? message : 'DSM 登录未完成，请检查连接及账号';
}

export function mediaRequest(server: string, api: DiscoveredApi, id: string, sid: string,
  synoToken: string, mp3: boolean, cover: boolean): StreamRequest {
  if (id.length === 0 || sid.length === 0) { throw new Error('Missing Audio Station session'); }
  const version: number = versionFor(api, cover ? 1 : 2);
  const name: string = cover ? 'SYNO.AudioStation.Cover' : 'SYNO.AudioStation.Stream';
  const method: string = cover ? 'getsongcover' : (mp3 ? 'transcode' : 'stream');
  const extra: Record<string, string> = {};
  extra['id'] = id;
  if (cover) { extra['library'] = 'all'; }
  if (mp3 && !cover) { extra['format'] = 'mp3'; }
  let url: string = apiUrl(server, api, version);
  if (mp3 && !cover) { url += '/0.mp3'; }
  return { url: url + '?' + encodeParams(requestParams(name, api, version, method, extra)),
    headers: sessionHeaders(sid, synoToken), offsetMs: 0 };
}
