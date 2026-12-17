const assert = require('node:assert/strict');
const { readFileSync } = require('node:fs');
const { join } = require('node:path');
const { stripTypeScriptTypes } = require('node:module');

const sets = new Map(), state = new Map();
const preferences = { getPreferences: async (_, store) => {
  assert.equal(store, 'watch6bridge_favorites');
  return {
    get: async (k, fallback) => sets.get(k) ?? fallback,
    put: async (k, v) => { sets.set(k, v); },
    flush: async () => {}
  };
} };
const code = readFileSync(join(__dirname, '../entry/src/main/ets/common/FavoritesStore.ets'), 'utf8')
  .replace(/^import .*;$/gm, '').replace(/^export /gm, '');
const Store = new Function('preferences', 'CtxHolder', 'AppStorage', stripTypeScriptTypes(code) + '\nreturn FavoritesStore;')(
  preferences, { ctx: {} }, { get: k => state.get(k), setOrCreate: (k, v) => state.set(k, v) });

(async () => {
  const srv = 'https://music.example.test';
  const song = { id: 'music_1', name: 'Track', artist: 'Artist', durationMs: 180000,
    url: 'https://music.example.test/stream?token=DUMMY', token: 'DUMMY' };
  assert.equal(await Store.toggle('audio_station', srv, 'user-a', song), true);
  assert.equal(await Store.isFavorite('audio_station', srv, 'user-a', song.id), true);
  assert.equal(await Store.isFavorite('audio_station', srv, 'user-b', song.id), false);
  assert.equal(await Store.isFavorite('jellyfin', srv, 'user-a', song.id), false);
  assert.equal(await Store.isFavorite('audio_station', srv + '/other', 'user-a', song.id), false);
  assert.deepEqual(Object.keys(JSON.parse([...sets.values()][0])[0]).sort(), ['artist', 'durationMs', 'id', 'name']);
  assert.doesNotMatch([...sets.values()][0], /DUMMY/);
  await assert.rejects(Store.toggle('audio_station', srv, 'user-a', { ...song, id: 'https://test.invalid?token=abc' }));
  assert.equal(await Store.toggle('audio_station', srv, 'user-a', song), false);
  assert.deepEqual(await Store.list('audio_station', srv, 'user-a'), []);
  assert.deepEqual(await Promise.all([
    Store.toggle('audio_station', srv, 'user-a', song),
    Store.toggle('audio_station', srv, 'user-a', song)
  ]), [true, false]);
  assert.equal(state.get('favoritesVersion'), 4);
  console.log('Favorites isolation, sanitization, persistence and concurrent toggle regressions passed');
})().catch(e => { console.error(e); process.exitCode = 1; });
