/** Encrypted record payload: never put any of these values in Asset aliases or preferences. */
export interface SavedLoginData {
  source: string;
  server: string;
  accessToken: string;
  userId: string;
  userName: string;
  extra: string;
}
export function decodeSavedLogin(raw: string, source: string, server: string): SavedLoginData | null {
  if (!server.startsWith('https://') || (source !== 'jellyfin' && source !== 'audio_station')) { return null; }
  try {
    const value = JSON.parse(raw) as SavedLoginData;
    if (value.source !== source || value.server !== server ||
      typeof value.accessToken !== 'string' || value.accessToken.length === 0 ||
      !/^[A-Za-z0-9._~+%=\/-]+$/.test(value.accessToken) ||
      typeof value.userId !== 'string' || value.userId.length === 0 ||
      typeof value.userName !== 'string' ||
      typeof value.extra !== 'string' || !/^[A-Za-z0-9._~+%=\/-]*$/.test(value.extra)) { return null; }
    if (source === 'jellyfin' && value.extra.length > 0) { return null; }
    return value;
  } catch (error) { return null; }
}
