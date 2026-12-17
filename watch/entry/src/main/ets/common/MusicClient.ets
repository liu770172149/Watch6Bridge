import { FAVORITES_ID, FavoriteTrack, FavoritesStore } from './FavoritesStore';
import { SavedLoginData } from './SavedLoginPolicy';
import { JellyfinClient, AuthResult, SystemInfo, LibraryView, MediaItem, buildAuthHeader } from './JellyfinClient';
import { SynologyClient } from '../sources/synology/SynologyClient';
import { StreamRequest, StreamOptions } from '../sources/MusicSourceProvider';
import { JellyfinStreamProvider } from '../sources/jellyfin/JellyfinStreamProvider';

export function activeSource(): string {
  return AppStorage.get<string>('musicSource') === 'audio_station' ? 'audio_station' : 'jellyfin';
}
export function sourceLabel(): string {
  return activeSource() === 'audio_station' ? 'Audio Station' : 'Jellyfin';
}

/** A source is captured when the client is created; never switch a live request to another NAS. */
export class MusicClient {
  private jellyfinClient: JellyfinClient | null = null;
  private get jellyfin(): JellyfinClient {
    if (this.jellyfinClient === null) { throw new Error('Wrong music source'); }
    return this.jellyfinClient;
  }
  private synology: SynologyClient;
  private source: string;
  private token: string = '';
  constructor(server: string, source: string = activeSource()) {
    this.source = source;
    if (source !== 'audio_station') { this.jellyfinClient = new JellyfinClient(server); }
    this.synology = new SynologyClient(server);
  }
  setToken(token: string): void {
    this.token = token;
    if (this.source === 'audio_station') { this.synology.setToken(token); }
    else { this.jellyfin.setToken(token); }
  }
  getServerUrl(): string { return this.source === 'audio_station' ? this.synology.getServerUrl() : this.jellyfin.getServerUrl(); }
  async getSystemInfo(): Promise<SystemInfo> {
    if (this.source === 'audio_station') { return this.synology.getSystemInfo(); }
    return this.jellyfin.getSystemInfo();
  }
  async authenticateByName(username: string, password: string, otp: string = ''): Promise<AuthResult> {
    if (this.source === 'audio_station') { return this.synology.authenticateByName(username, password, otp); }
    return this.jellyfin.authenticateByName(username, password);
  }
  rememberExtra(): string {
    return this.source === 'audio_station' ? this.synology.rememberExtra() : '';
  }
  async restoreSession(saved: SavedLoginData): Promise<boolean> {
    if (saved.source !== this.source || saved.server !== this.getServerUrl()) { return false; }
    this.setToken(saved.accessToken);
    return this.source === 'audio_station' ?
      this.synology.restoreSecureSession(saved.accessToken, saved.extra) : this.jellyfin.verifyToken(saved.userId);
  }
  async logout(): Promise<void> {
    if (this.source === 'audio_station') { await this.synology.logout(); }
    else { await this.jellyfin.logout(); }
    this.token = '';
  }
  async verifyToken(userId: string): Promise<boolean> {
    if (this.source === 'audio_station') { return this.synology.verifyToken(userId); }
    return this.jellyfin.verifyToken(userId);
  }
  async getUserViews(userId: string): Promise<LibraryView[]> {
    const views = this.source === 'audio_station' ? await this.synology.getUserViews(userId) :
      await this.jellyfin.getUserViews(userId);
    if (this.token.length > 0 && userId.length > 0) {
      views.unshift({ id: FAVORITES_ID, name: '我的收藏', collectionType: 'music' });
    }
    return views;
  }
  async getItems(userId: string, parentId: string, sortBy: string, sortAsc: boolean): Promise<MediaItem[]> {
    if (parentId === FAVORITES_ID) {
      if (this.token.length === 0) { return []; }
      const tracks = await FavoritesStore.list(this.source, this.getServerUrl(), userId);
      return tracks.map((track: FavoriteTrack): MediaItem => ({
        id: track.id, name: track.name, type: 'Audio', artistNames: track.artist,
        runTimeTicks: track.durationMs * 10000
      }));
    }
    if (this.source === 'audio_station') { return this.synology.getItems(userId, parentId, sortBy, sortAsc); }
    return this.jellyfin.getItems(userId, parentId, sortBy, sortAsc);
  }
  async getLyrics(id: string): Promise<string> {
    if (this.source === 'audio_station') { return this.synology.getLyrics(id); }
    return this.jellyfin.getLyrics(id);
  }
  stream(options: StreamOptions): StreamRequest {
    if (this.token.length === 0 || options.serverUrl !== this.getServerUrl()) { throw new Error('Missing playback session'); }
    if (this.source === 'audio_station') { return this.synology.stream(options.trackId, options.codec); }
    return new JellyfinStreamProvider().stream(options, buildAuthHeader(this.token));
  }
  cover(id: string): StreamRequest {
    if (this.source === 'audio_station') { return this.synology.cover(id); }
    return { url: this.getServerUrl() + '/Items/' + encodeURIComponent(id) + '/Images/Primary?maxWidth=300&quality=90',
      headers: { 'Authorization': buildAuthHeader(this.token) }, offsetMs: 0 };
  }
}
