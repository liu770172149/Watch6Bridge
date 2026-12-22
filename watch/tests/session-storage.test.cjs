// Node 24+. Load real ArkTS control flow without depending on a device or a NAS.
const assert = require('node:assert/strict');
const { readFileSync } = require('node:fs');
const { stripTypeScriptTypes } = require('node:module');
const { join } = require('node:path');
function load(name, symbols, bindings = {}) {
  const s = readFileSync(join(__dirname, '../entry/src/main/ets/common', name + '.ets'), 'utf8')
    .replace(/^import .*;$/gm, '').replace(/^export /gm, '');
  return new Function(...Object.keys(bindings), stripTypeScriptTypes(s) + '\nreturn {' + symbols + '};')(...Object.values(bindings));
}
const hilog = { warn() {} };
const drain = () => new Promise(r => setImmediate(r));
async function test() {
  const events = [], handlers = {};
  const session = {
    on: (event, handler) => { handlers[event] = handler; },
    activate: async () => {},
    setAVPlaybackState: async state => events.push(state.state),
    destroy: async () => events.push('destroy')
  };
  const { SessionService } = load('SessionService', 'SessionService', {
    hilog,
    avSession: { createAVSession: async () => { events.push('create'); return session; },
      PlaybackState: { PLAYBACK_STATE_PAUSE: 'pause' } },
    wantAgent: { getWantAgent: async () => ({}), OperationType: {}, WantAgentFlags: {} },
    backgroundTaskManager: { BackgroundMode: {}, startBackgroundRunning: async () => events.push('bg+'),
      stopBackgroundRunning: async () => events.push('bg-') }
  });
  const ctx = { applicationInfo: {name: 'test'} };
  const noop = () => {};
  const play = () => events.push('earbud');
  await SessionService.init(ctx, play, noop, noop, noop);
  SessionService.suspend();
  await drain();
  assert(!events.includes('destroy'));
  assert.equal(events.filter(v => v === 'bg-').length, 1);
  handlers.play();
  assert(events.includes('earbud'));
  await SessionService.init(ctx, play, noop, noop, noop);
  assert.equal(events.filter(v => v === 'create').length, 1);
  assert.equal(events.filter(v => v === 'bg+').length, 2);
  SessionService.stop(); await drain();
  assert.equal(events.filter(v => v === 'destroy').length, 1);
  const before = events.length;
  handlers.play();
  assert.equal(events.length, before, 'a retired session cannot start playback');

  const assets = new Map();
  const tags = { ALIAS: 1, SECRET: 2, ACCESSIBILITY: 3, RETURN_TYPE: 4 };
  const alias = a => Buffer.from(a.get(tags.ALIAS)).toString();
  let storageWorks = true;
  const { SecureLoginStore } = load('SecureLoginStore', 'SecureLoginStore', {
    ...load('SavedLoginPolicy', 'decodeSavedLogin'),
    asset: {
      Tag: tags, Accessibility: { DEVICE_FIRST_UNLOCKED: 1 }, ReturnType: { ALL: 1 },
      remove: async a => { if (!assets.delete(alias(a))) throw {code: 24000002}; },
      add: async a => {
        if (!storageWorks) throw {code: 801};
        const copy = new Map(a); copy.set(tags.SECRET, new Uint8Array(a.get(tags.SECRET)));
        assets.set(alias(a), copy);
      },
      query: async a => {
        const v = assets.get(alias(a));
        if (!v) throw {code: 24000002};
        const copy = new Map(v); copy.set(tags.SECRET, new Uint8Array(v.get(tags.SECRET)));
        return [copy];
      }
    },
    util: { TextEncoder: class { encodeInto(s) { return Buffer.from(s); } },
      TextDecoder: class { decodeWithStream(a) { return Buffer.from(a).toString(); } } }
  });
  const record = {source:'audio_station',server:'https://music.example.test',accessToken:'sid-fixture',
    userId:'test',userName:'test',extra:'syno-fixture'};
  await SecureLoginStore.save(record);
  assert.deepEqual(await SecureLoginStore.load(record.source, record.server),record);
  assert.equal(await SecureLoginStore.load(record.source, record.server + '/other'),null);
  assert.equal(await SecureLoginStore.load('jellyfin', record.server),null);
  assert.equal([...assets.keys()].some(x=>x.includes('music.example')),false);
  await SecureLoginStore.clear(record.source);
  assert.equal(await SecureLoginStore.load(record.source, record.server),null);
  await assert.rejects(SecureLoginStore.save({...record,server:'http://192.168.1.40'}));
  storageWorks = false;
  await assert.rejects(SecureLoginStore.save(record));
  assert.equal(assets.size,0);
  console.log('Session lifecycle and secure storage mock regressions passed');
}
test().catch(e => { console.error(e); process.exitCode=1; });
