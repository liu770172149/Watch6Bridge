import { normalizeServer } from './sources/MusicSourceProvider';
import { JellyfinStreamProvider } from './sources/jellyfin/JellyfinStreamProvider';
import { apiUrl, discoveryUrl, readApi, DiscoveredApi } from './sources/synology/SynologyApiDiscovery';

import { PlaybackIntent } from './common/PlaybackIntent';

let passed = 0;
function equal(actual: unknown, expected: unknown): void {
  if (actual !== expected) throw new Error('Assertion failed');
  passed++;
}
function rejects(f: () => unknown): void {
  try { f(); } catch (_) { passed++; return; }
  throw new Error('Expected rejection');
}
const base = 'https://music.example.test';
equal(normalizeServer(base + '/jellyfin/'), base + '/jellyfin');
rejects(() => normalizeServer('http://music.example.test'));
rejects(() => normalizeServer('https://example.test/?x=1'));
rejects(() => normalizeServer('https://example.test/../api'));
rejects(() => normalizeServer('https://example.test/#fragment'));
const provider = new JellyfinStreamProvider();
const options = { serverUrl: base, trackId: 'id/one', bitrate: 128000, codec: 'mp3', resumeMs: 5000, serverOffset: false };
const mp3 = provider.stream(options, 'fixture-header');
equal(mp3.url, base + '/Audio/id%2Fone/universal?container=mp3&audioCodec=mp3&maxStreamingBitrate=128000');
equal(mp3.headers.Authorization, 'fixture-header');
equal(mp3.offsetMs, 0);
equal(mp3.url.includes('fixture-header'), false);
equal(provider.stream({...options, codec: 'aac'}, 'fixture-header').url.includes('transcodingContainer=aac'), true);
equal(provider.stream({...options, codec: 'raw'}, 'fixture-header').url.includes('audioCodec='), false);
const resumed = provider.stream({...options, serverOffset: true}, 'fixture-header');
equal(resumed.url.endsWith('StartTimeTicks=50000000'), true);
equal(resumed.offsetMs, 5000);
rejects(() => provider.stream(options, ''));
const api: DiscoveredApi = { path: 'entry.cgi', minVersion: 1, maxVersion: 7 };
equal(apiUrl(base, api, 6), base + '/webapi/entry.cgi');
equal(discoveryUrl(base).includes('SYNO.AudioStation.Stream'), true);
equal(readApi({ success: true, data: { 'SYNO.API.Auth': api } }, 'SYNO.API.Auth').path, 'entry.cgi');
rejects(() => apiUrl(base, {...api, path: 'https://elsewhere.example.test/entry.cgi'}, 6));
rejects(() => apiUrl(base, {...api, path: '../entry.cgi'}, 6));
rejects(() => apiUrl(base, api, 8));
rejects(() => readApi({ success: false }, 'SYNO.API.Auth'));
const intent = new PlaybackIntent();
const first = intent.begin();
equal(intent.mayPlay(first), true);
equal(intent.lost(first), true);
equal(intent.mayPlay(first), false);
equal(intent.available(first), true);
equal(intent.available(first), false);
intent.pause();
equal(intent.mayPlay(first), false);
equal(intent.lost(first), false);
equal(intent.available(first), false);
intent.resume();
equal(intent.mayPlay(first), true);
const second = intent.begin();
equal(intent.current(first), false);
equal(intent.mayPlay(first), false);
equal(intent.available(first), false);
equal(intent.mayPlay(second), true);
intent.stop();
equal(intent.current(second), false);
equal(intent.mayPlay(second), false);
equal(intent.wantsPlayback(), false);
console.log('Passed ' + passed + ' protocol/lifecycle assertions');
